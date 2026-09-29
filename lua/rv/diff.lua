-- Pure unified-diff parsing and row flattening. No vim UI dependencies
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

---@class RvRow
---@field kind "file-header"|"hunk-header"|"note"|"context"|"add"|"del"
---@field file_idx integer
---@field hunk_idx integer|nil
---@field old_lineno integer|nil
---@field new_lineno integer|nil
---@field marker " "|"+"|"-"|""
---@field text string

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

local function file_header_text(file)
	local stats = ("+%d −%d"):format(file.additions, file.deletions)
	local name
	if file.status == "renamed" and file.old_path ~= file.new_path then
		name = ("%s → %s"):format(file.old_path, file.new_path)
	else
		name = M.display_path(file)
	end
	return ("── %s  (%s, %s) ──"):format(name, file.status, stats)
end

---Flatten files into render rows; rows[i] corresponds to buffer line i.
---@param files RvFile[]
---@return RvRow[]
function M.flatten(files)
	local rows = {}
	for fi, file in ipairs(files) do
		table.insert(rows, {
			kind = "file-header",
			file_idx = fi,
			marker = "",
			text = file_header_text(file),
		})
		if file.status == "binary" then
			table.insert(rows, { kind = "note", file_idx = fi, marker = "", text = "  (binary file)" })
		elseif file.status == "mode" then
			table.insert(rows, { kind = "note", file_idx = fi, marker = "", text = "  (mode change only)" })
		elseif #file.hunks == 0 and file.status == "added" then
			table.insert(rows, { kind = "note", file_idx = fi, marker = "", text = "  (empty file)" })
		end
		for hi, hunk in ipairs(file.hunks) do
			local header = ("@@ -%d,%d +%d,%d @@"):format(
				hunk.old_start, hunk.old_count, hunk.new_start, hunk.new_count
			)
			if hunk.section ~= "" then
				header = header .. " " .. hunk.section
			end
			table.insert(rows, {
				kind = "hunk-header",
				file_idx = fi,
				hunk_idx = hi,
				marker = "",
				text = header,
			})
			for _, dl in ipairs(hunk.lines) do
				table.insert(rows, {
					kind = dl.kind,
					file_idx = fi,
					hunk_idx = hi,
					old_lineno = dl.old_lineno,
					new_lineno = dl.new_lineno,
					marker = dl.kind == "add" and "+" or dl.kind == "del" and "-" or " ",
					text = dl.text,
				})
			end
		end
		if fi < #files then
			table.insert(rows, { kind = "note", file_idx = fi, marker = "", text = "" })
		end
	end
	return rows
end

---Buffer line string for a row.
---@param row RvRow
---@return string
function M.render_line(row)
	if row.kind == "context" or row.kind == "add" or row.kind == "del" then
		return row.marker .. " " .. row.text
	end
	return row.text
end

local COMMENTABLE = { context = true, add = true, del = true }

---@param row RvRow
---@return boolean
function M.is_commentable(row)
	return COMMENTABLE[row.kind] == true
end

---Which side a code row belongs to.
---@param row RvRow
---@return "new"|"old"|"both"|nil
function M.side_of(row)
	if row.kind == "context" then
		return "both"
	elseif row.kind == "add" then
		return "new"
	elseif row.kind == "del" then
		return "old"
	end
	return nil
end

---@class RvAnchor
---@field file_idx integer
---@field side "new"|"old"
---@field line_start integer
---@field line_end integer
---@field row_start integer buffer rows the anchor resolved to
---@field row_end integer
---@field clamped boolean selection was truncated at a file boundary

---Resolve a buffer-row span [rs, re] into a comment anchor.
---@param rows RvRow[]
---@param rs integer
---@param re integer
---@return RvAnchor|nil, string|nil
function M.resolve_span(rows, rs, re)
	if rs > re then
		rs, re = re, rs
	end
	rs = math.max(1, rs)
	re = math.min(#rows, re)

	-- trim non-commentable edges
	while rs <= re and not M.is_commentable(rows[rs]) do
		rs = rs + 1
	end
	while re >= rs and not M.is_commentable(rows[re]) do
		re = re - 1
	end
	if rs > re then
		return nil, "no commentable diff lines in selection"
	end

	-- clamp at file boundaries: keep only rows of the first file in the span
	local file_idx = rows[rs].file_idx
	local clamped = false
	local last = rs
	for r = rs, re do
		local row = rows[r]
		if row.file_idx ~= file_idx then
			clamped = true
			break
		end
		if M.is_commentable(row) then
			last = r
		end
	end
	re = last

	-- side = majority among exclusive-side rows; tie -> new
	local adds, dels = 0, 0
	for r = rs, re do
		local k = rows[r].kind
		if k == "add" then
			adds = adds + 1
		elseif k == "del" then
			dels = dels + 1
		end
	end
	local side = (dels > adds) and "old" or "new"

	-- line range on the chosen side (context rows carry both linenos)
	local lo, hi
	for r = rs, re do
		local row = rows[r]
		local ln = (side == "new") and row.new_lineno or row.old_lineno
		if ln then
			lo = math.min(lo or ln, ln)
			hi = math.max(hi or ln, ln)
		end
	end
	if not lo then
		return nil, "selection has no lines on the " .. side .. " side"
	end

	return {
		file_idx = file_idx,
		side = side,
		line_start = lo,
		line_end = hi,
		row_start = rs,
		row_end = re,
		clamped = clamped,
	}
end

---Marker-prefixed snippet lines for export: the rows anchored by
---[row_start,row_end] padded with `pad` commentable rows on each side
---(same file only).
---@param rows RvRow[]
---@param row_start integer
---@param row_end integer
---@param pad integer
---@param max_lines integer|nil
---@return string[]
function M.slice_snippet(rows, row_start, row_end, pad, max_lines)
	local file_idx = rows[row_start] and rows[row_start].file_idx
	if not file_idx then
		return {}
	end
	local s, e = row_start, row_end
	local added = 0
	local r = row_start - 1
	while r >= 1 and added < pad and rows[r].file_idx == file_idx do
		if M.is_commentable(rows[r]) then
			s = r
			added = added + 1
		elseif rows[r].kind == "file-header" then
			break
		end
		r = r - 1
	end
	added = 0
	r = row_end + 1
	while r <= #rows and added < pad and rows[r].file_idx == file_idx do
		if M.is_commentable(rows[r]) then
			e = r
			added = added + 1
		elseif rows[r].kind == "file-header" then
			break
		end
		r = r + 1
	end

	local out = {}
	for i = s, e do
		local row = rows[i]
		if M.is_commentable(row) then
			table.insert(out, row.marker .. " " .. row.text)
		end
	end
	max_lines = max_lines or 40
	if #out > max_lines then
		local head = math.ceil(max_lines / 2)
		local tail = max_lines - head - 1
		local trimmed = {}
		for i = 1, head do
			trimmed[i] = out[i]
		end
		table.insert(trimmed, "  …")
		for i = #out - tail + 1, #out do
			table.insert(trimmed, out[i])
		end
		out = trimmed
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
