-- Pure unified-diff parsing (changed-file list, seen hashes). No vim UI dependencies
-- beyond vim.split/vim.list_extend, so everything here runs headless.
local M = {}

---@class RvDiffLine
---@field kind "context"|"add"|"del"
---@field old_lineno integer|nil
---@field new_lineno integer|nil
---@field text string code text without the diff marker
---@field noeol boolean|nil "\ No newline at end of file" followed this line

---@class RvHunk
---@field old_start integer
---@field old_count integer
---@field new_start integer
---@field new_count integer
---@field section string function context from the @@ header
---@field lines RvDiffLine[]

---@class RvFile
---@field old_path string|nil
---@field new_path string|nil
---@field status "added"|"deleted"|"modified"|"renamed"|"binary"|"mode"
---@field additions integer
---@field deletions integer
---@field hunks RvHunk[]


local function strip_cr(s)
	return (s:gsub("\r$", ""))
end

-- Unquote a git-quoted path ("a/path with \"quotes\"") and strip the
-- 2-char a/ or b/ prefix. Returns nil for /dev/null.
local function parse_diff_path(raw)
	raw = raw:gsub("%s+$", "")
	if raw == "/dev/null" then
		return nil
	end
	if raw:sub(1, 1) == '"' and raw:sub(-1) == '"' then
		raw = raw:sub(2, -2):gsub("\\(.)", "%1")
	end
	-- strip exactly one "a/" or "b/" prefix (we force --src-prefix/--dst-prefix)
	local stripped = raw:match("^[ab]/(.*)$")
	return stripped or raw
end

---Parse `git diff` output into files.
---@param text string
---@return RvFile[]
function M.parse(text)
	local files = {}
	if text == nil or text == "" then
		return files
	end
	local lines = vim.split(text, "\n", { plain = true })
	local i = 1
	local n = #lines

	local function new_file()
		local f = {
			old_path = nil,
			new_path = nil,
			status = "modified",
			additions = 0,
			deletions = 0,
			hunks = {},
		}
		table.insert(files, f)
		return f
	end

	local cur -- current RvFile
	while i <= n do
		local line = strip_cr(lines[i])

		if line:match("^diff %-%-git ") then
			cur = new_file()
			-- Best-effort paths from the diff --git line; --- / +++ lines
			-- override these when present (they're absent for renames with
			-- 100% similarity, binary files, and mode-only changes).
			local a, b = line:match("^diff %-%-git a/(.-) b/(.*)$")
			if a and b then
				cur.old_path, cur.new_path = a, b
			end
			i = i + 1
		elseif cur and line:match("^new file mode") then
			cur.status = "added"
			i = i + 1
		elseif cur and line:match("^deleted file mode") then
			cur.status = "deleted"
			i = i + 1
		elseif cur and (line:match("^old mode") or line:match("^new mode")) then
			if #cur.hunks == 0 and cur.status == "modified" then
				cur.status = "mode"
			end
			i = i + 1
		elseif cur and line:match("^rename from ") then
			cur.status = "renamed"
			cur.old_path = line:match("^rename from (.*)$")
			i = i + 1
		elseif cur and line:match("^rename to ") then
			cur.status = "renamed"
			cur.new_path = line:match("^rename to (.*)$")
			i = i + 1
		elseif cur and (line:match("^Binary files ") or line:match("^GIT binary patch")) then
			cur.status = "binary"
			i = i + 1
		elseif cur and line:match("^%-%-%- ") then
			cur.old_path = parse_diff_path(line:sub(5))
			i = i + 1
		elseif cur and line:match("^%+%+%+ ") then
			cur.new_path = parse_diff_path(line:sub(5))
			i = i + 1
		elseif cur and line:match("^@@ ") then
			local os_, oc, ns_, nc, section =
				line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@ ?(.*)$")
			if not os_ then
				i = i + 1
			else
				local hunk = {
					old_start = tonumber(os_),
					old_count = oc ~= "" and tonumber(oc) or 1,
					new_start = tonumber(ns_),
					new_count = nc ~= "" and tonumber(nc) or 1,
					section = section or "",
					lines = {},
				}
				table.insert(cur.hunks, hunk)
				-- promote mode->modified if hunks show up after mode headers
				if cur.status == "mode" then
					cur.status = "modified"
				end
				i = i + 1
				local old_no = hunk.old_start
				local new_no = hunk.new_start
				while i <= n do
					local l = lines[i]
					local first = l:sub(1, 1)
					if first == "+" then
						table.insert(hunk.lines, {
							kind = "add",
							new_lineno = new_no,
							text = strip_cr(l:sub(2)),
						})
						new_no = new_no + 1
						cur.additions = cur.additions + 1
					elseif first == "-" then
						table.insert(hunk.lines, {
							kind = "del",
							old_lineno = old_no,
							text = strip_cr(l:sub(2)),
						})
						old_no = old_no + 1
						cur.deletions = cur.deletions + 1
					elseif first == " " then
						table.insert(hunk.lines, {
							kind = "context",
							old_lineno = old_no,
							new_lineno = new_no,
							text = strip_cr(l:sub(2)),
						})
						old_no = old_no + 1
						new_no = new_no + 1
					elseif first == "\\" then
						-- "\ No newline at end of file"
						local prev = hunk.lines[#hunk.lines]
						if prev then
							prev.noeol = true
						end
					else
						break
					end
					i = i + 1
				end
			end
		else
			i = i + 1
		end
	end

	-- Fix statuses derivable from /dev/null paths
	for _, f in ipairs(files) do
		if f.old_path == nil and f.new_path ~= nil and f.status == "modified" then
			f.status = "added"
		elseif f.new_path == nil and f.old_path ~= nil and f.status == "modified" then
			f.status = "deleted"
		end
	end
	return files
end

---Build a synthetic "added" RvFile from raw content lines (e.g. an
---untracked file). One hunk covers the whole file; every line is an
---add line numbered from 1.
---@param path string repo-relative path
---@param lines string[] content lines (no trailing newline markers)
---@param noeol boolean true if the file has no final newline
---@return RvFile
function M.synthetic_added(path, lines, noeol)
	local diff_lines = {}
	for i, line in ipairs(lines) do
		local dl = { kind = "add", new_lineno = i, text = line }
		if i == #lines and noeol then
			dl.noeol = true
		end
		table.insert(diff_lines, dl)
	end
	local hunks = {}
	if #lines > 0 then
		hunks[1] = {
			old_start = 0,
			old_count = 0,
			new_start = 1,
			new_count = #lines,
			section = "",
			lines = diff_lines,
		}
	end
	return {
		old_path = nil,
		new_path = path,
		status = "added",
		additions = #lines,
		deletions = 0,
		hunks = hunks,
	}
end

---Display path for a file (new side preferred).
---@param file RvFile
---@return string
function M.display_path(file)
	return file.new_path or file.old_path or "?"
end

---Hash of a file's change content (not its line numbers), so edits
---elsewhere in the repo don't disturb it but any change to this file's
---diff does. Used to reset "seen" marks.
---@param file RvFile
---@return string
function M.content_hash(file)
	local parts = { file.status, file.old_path or "", file.new_path or "" }
	for _, hunk in ipairs(file.hunks) do
		for _, dl in ipairs(hunk.lines) do
			if dl.kind ~= "context" then
				table.insert(parts, (dl.kind == "add" and "+" or "-") .. dl.text)
			end
		end
	end
	return vim.fn.sha256(table.concat(parts, "\n"))
end

---Unified diff text for one file (for previews).
---@param file RvFile
---@return string[]
function M.unified_lines(file)
	local out = {}
	if file.status == "renamed" and file.old_path ~= file.new_path then
		table.insert(out, ("renamed: %s → %s"):format(file.old_path, file.new_path))
	end
	if file.status == "binary" then
		table.insert(out, "(binary file)")
	elseif #file.hunks == 0 then
		table.insert(out, file.status == "added" and "(empty file)" or "(no content changes)")
	end
	for _, h in ipairs(file.hunks) do
		table.insert(out, ("@@ -%d,%d +%d,%d @@%s"):format(
			h.old_start, h.old_count, h.new_start, h.new_count,
			(h.section or "") ~= "" and (" " .. h.section) or ""
		))
		for _, dl in ipairs(h.lines) do
			local m = dl.kind == "add" and "+" or (dl.kind == "del" and "-" or " ")
			table.insert(out, m .. dl.text)
		end
	end
	return out
end

---@param files RvFile[]
---@return { files: integer, additions: integer, deletions: integer }
function M.file_stats(files)
	local add, del = 0, 0
	for _, f in ipairs(files) do
		add = add + f.additions
		del = del + f.deletions
	end
	return { files = #files, additions = add, deletions = del }
end

return M
