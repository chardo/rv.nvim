-- Export: build the markdown blob for the clipboard. Works from a live
-- session (buffer contents, unsaved edits included) or a bare draft
-- (reads files from disk).
local comments = require("rv.comments")
local hunks_mod = require("rv.hunks")
local git = require("rv.git")

local M = {}

M.opts = { context = 2, max_snippet_lines = 80 }

-- vim.filetype.match names that read poorly as fence info strings
local FENCE_OVERRIDES = {
	javascriptreact = "jsx",
	typescriptreact = "tsx",
	sh = "bash",
}

local function fence_lang(path)
	local ok, ft = pcall(vim.filetype.match, { filename = path })
	if not ok or not ft then
		return ""
	end
	return FENCE_OVERRIDES[ft] or ft
end

---Current lines, base lines and hunks for a file: from its attached
---buffer when there is one, else from disk + git.
---@param S RvSession
---@param path string
---@return string[]|nil cur, string[] base, RvLiveHunk[] hunks
local function file_state(S, path)
	for _, B in pairs(S.bufs or {}) do
		if B.path == path and vim.api.nvim_buf_is_valid(B.buf) then
			local cur = vim.api.nvim_buf_get_lines(B.buf, 0, -1, false)
			return cur, B.base_lines, hunks_mod.compute(B.base_lines, cur)
		end
	end
	local cur = git.read_worktree_file(S.root, path)
	if not cur then
		return nil, {}, {}
	end
	local base = git.show(S.root, S.sha, path) or {}
	return cur, base, hunks_mod.compute(base, cur)
end

---Build the export markdown. nil, err when there are no comments.
---Re-anchors comments on files that aren't open, so statuses are current.
---@param S RvSession
---@return string|nil, string|nil
function M.build(S)
	local list = comments.sorted(S.comments)
	if #list == 0 then
		return nil, "no comments to export"
	end

	local states = {}
	local out = {}
	table.insert(out, ("## Code review — %s (%s) — %s"):format(
		S.branch,
		git.short_sha(S.root),
		os.date("%Y-%m-%d %H:%M")
	))
	table.insert(out, ("Base: `%s` (%s) · %d comment%s"):format(
		S.base.label,
		S.sha:sub(1, 7),
		#list, #list == 1 and "" or "s"
	))
	table.insert(out, "")

	for i, c in ipairs(list) do
		local st = states[c.file]
		if not st then
			local cur, base, hunks = file_state(S, c.file)
			st = { cur = cur, base = base, hunks = hunks, attached = false }
			for _, B in pairs(S.bufs or {}) do
				if B.path == c.file then
					st.attached = true
				end
			end
			states[c.file] = st
		end
		if st.cur and not st.attached then
			comments.reanchor(c, st.cur)
		end

		local snippet, has_changes = nil, false
		if c.status == "orphaned" or not st.cur then
			snippet = c.original
		else
			snippet, has_changes = hunks_mod.snippet(
				st.base, st.cur, st.hunks, c.line_start, c.line_end,
				M.opts.context, M.opts.max_snippet_lines
			)
		end

		local loc = c.line_start == c.line_end and tostring(c.line_start)
			or ("%d-%d"):format(c.line_start, c.line_end)
		local header = ("### %d. %s:%s"):format(i, c.file, loc)
		if c.status == "orphaned" or not st.cur then
			header = header .. " *(line may have moved — original code below)*"
		elseif not has_changes then
			header = header .. " *(unchanged code)*"
		end
		table.insert(out, header)
		for _, bl in ipairs(vim.split(c.body, "\n", { plain = true })) do
			table.insert(out, "> " .. bl)
		end
		if snippet and #snippet > 0 then
			table.insert(out, "")
			table.insert(out, "```" .. fence_lang(c.file))
			vim.list_extend(out, snippet)
			table.insert(out, "```")
		end
		table.insert(out, "")
	end

	return table.concat(out, "\n")
end

return M
