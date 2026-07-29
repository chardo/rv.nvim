-- Export: build the markdown blob for the clipboard.
local comments = require("rv.comments")

local M = {}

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

---Build the export markdown. nil, err when there are no comments.
---@param session RvSession
---@return string|nil, string|nil
function M.build(session)
	local ids = comments.sorted_ids(session)
	if #ids == 0 then
		return nil, "no comments to export"
	end

	local git = require("rv.git")
	local stats = require("rv.diff").file_stats(session.files)
	local out = {}
	table.insert(out, ("## Code review — %s (%s) — %s"):format(
		session.branch,
		git.short_sha(session.root),
		os.date("%Y-%m-%d %H:%M")
	))
	table.insert(out, ("Diff: `%s` · %d file%s changed · %d comment%s"):format(
		session.refspec.label,
		stats.files, stats.files == 1 and "" or "s",
		#ids, #ids == 1 and "" or "s"
	))
	table.insert(out, "")

	for i, id in ipairs(ids) do
		local c = session.comments[id]
		local loc = c.line_start == c.line_end
			and tostring(c.line_start)
			or ("%d-%d"):format(c.line_start, c.line_end)
		local header = ("### %d. %s:%s (%s side)"):format(i, c.file, loc, c.side)
		if c.status == "orphaned" then
			header = header .. " *(line may have moved)*"
		end
		table.insert(out, header)
		for _, bl in ipairs(vim.split(c.body, "\n", { plain = true })) do
			table.insert(out, "> " .. bl)
		end
		if c.snippet and #c.snippet > 0 then
			table.insert(out, "")
			table.insert(out, "```" .. fence_lang(c.file))
			vim.list_extend(out, c.snippet)
			table.insert(out, "```")
		end
		table.insert(out, "")
	end

	return table.concat(out, "\n")
end

return M
