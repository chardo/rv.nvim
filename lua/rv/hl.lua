-- Treesitter token highlighting for code rows in the diff buffer.
--
-- Strategy: per hunk, load the hunk's context+add lines into a hidden
-- scratch buffer with the file's language, read captures column-by-column,
-- and copy them onto the diff buffer as extmarks. Deleted lines keep only
-- the diff background (v1 limitation). Missing parser -> silently skip.
local diff = require("rv.diff")

local M = {}

M.ns = vim.api.nvim_create_namespace("rv_ts")

M.opts = { max_hunk_lines = 4000 }

-- (capture, lang) -> highlight group name or false
local group_cache = {}

---Resolve a treesitter capture like "keyword.return" to an existing
---highlight group, trying lang-qualified then bare, walking dotted
---prefixes: @keyword.return.lua -> @keyword.return -> @keyword.lua -> @keyword
local function resolve_group(capture, lang)
	local key = capture .. "\0" .. lang
	local cached = group_cache[key]
	if cached ~= nil then
		return cached or nil
	end
	local prefix = capture
	while prefix ~= "" do
		for _, cand in ipairs({ "@" .. prefix .. "." .. lang, "@" .. prefix }) do
			if vim.fn.hlexists(cand) == 1 then
				group_cache[key] = cand
				return cand
			end
		end
		prefix = prefix:match("^(.*)%.[^.]+$") or ""
	end
	group_cache[key] = false
	return nil
end

---Language for a repo-relative path, or nil.
local function lang_for(path)
	if not path then
		return nil
	end
	local ok, ft = pcall(vim.filetype.match, { filename = path })
	if not ok or not ft then
		return nil
	end
	return vim.treesitter.language.get_lang(ft) or ft
end

---Per-line capture spans from a hidden buffer holding `lines` in `lang`.
---Returns list-of-lists: spans[i] = { {scol, ecol, group}, ... } (0-based cols)
local function capture_spans(lines, lang)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	local ok = pcall(vim.treesitter.start, buf, lang)
	if not ok then
		vim.api.nvim_buf_delete(buf, { force = true })
		return nil
	end

	local spans = {}
	for row = 0, #lines - 1 do
		local line_spans = {}
		local width = #lines[row + 1]
		local cur = nil -- { scol, group }
		for col = 0, width - 1 do
			local caps = vim.treesitter.get_captures_at_pos(buf, row, col)
			local group = nil
			-- innermost capture wins (last in the list)
			for i = #caps, 1, -1 do
				local name = caps[i].capture
				if name and not name:match("^_") and name ~= "spell" and name ~= "nospell" then
					group = resolve_group(name, lang)
					if group then
						break
					end
				end
			end
			if cur and cur.group ~= group then
				if cur.group then
					table.insert(line_spans, { cur.scol, col, cur.group })
				end
				cur = group and { scol = col, group = group } or nil
			elseif not cur and group then
				cur = { scol = col, group = group }
			end
		end
		if cur and cur.group then
			table.insert(line_spans, { cur.scol, width, cur.group })
		end
		spans[row + 1] = line_spans
	end

	vim.api.nvim_buf_delete(buf, { force = true })
	return spans
end

---Apply treesitter token extmarks onto the diff buffer for all files.
---@param bufnr integer diff buffer
---@param session RvSession
function M.apply(bufnr, session)
	vim.api.nvim_buf_clear_namespace(bufnr, M.ns, 0, -1)

	-- group buffer rows by (file_idx, hunk_idx) for context+add rows
	---@type table<string, { lang: string, rows: integer[], texts: string[] }>
	local jobs = {}
	local job_order = {}
	local lang_by_file = {}

	for r, row in ipairs(session.rows) do
		if row.kind == "context" or row.kind == "add" then
			local fi = row.file_idx
			if lang_by_file[fi] == nil then
				lang_by_file[fi] = lang_for(diff.display_path(session.files[fi])) or false
			end
			local lang = lang_by_file[fi]
			if lang then
				local key = fi .. ":" .. (row.hunk_idx or 0)
				local job = jobs[key]
				if not job then
					job = { lang = lang, rows = {}, texts = {} }
					jobs[key] = job
					table.insert(job_order, key)
				end
				table.insert(job.rows, r)
				table.insert(job.texts, row.text)
			end
		end
	end

	for _, key in ipairs(job_order) do
		local job = jobs[key]
		if #job.texts <= M.opts.max_hunk_lines then
			local spans = capture_spans(job.texts, job.lang)
			if spans then
				for i, bufrow in ipairs(job.rows) do
					for _, span in ipairs(spans[i] or {}) do
						-- +2: skip the "X " marker prefix in the rendered line
						pcall(vim.api.nvim_buf_set_extmark, bufnr, M.ns, bufrow - 1, span[1] + 2, {
							end_col = span[2] + 2,
							hl_group = span[3],
							priority = 100,
						})
					end
				end
			end
		end
	end
end

return M
