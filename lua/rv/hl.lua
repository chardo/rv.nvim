-- Treesitter highlighting for base-commit text shown as virtual lines.
--
-- The whole base file is parsed once with a string parser and captures are
-- collected per line, so deleted lines get the same tokens they had in the
-- original file. Missing parser/query -> plain text, silently.
local M = {}

M.opts = { max_lines = 20000 }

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

function M.clear_cache()
	group_cache = {}
end

---Treesitter language for a filetype, or nil.
---@param ft string
---@return string|nil
function M.lang_for_ft(ft)
	if not ft or ft == "" then
		return nil
	end
	return vim.treesitter.language.get_lang(ft) or ft
end

---Per-line highlight runs for `lines` parsed as `lang`: runs[i] is a list
---of { scol, ecol, group } (0-based byte columns, non-overlapping, sorted).
---nil when the language can't be parsed.
---@param lines string[]
---@param lang string|nil
---@return table<integer, { [1]: integer, [2]: integer, [3]: string }[]>|nil
function M.line_runs(lines, lang)
	if not lang or #lines == 0 or #lines > M.opts.max_lines then
		return nil
	end
	local text = table.concat(lines, "\n")
	local ok, parser = pcall(vim.treesitter.get_string_parser, text, lang)
	if not ok or not parser then
		return nil
	end
	local qok, query = pcall(vim.treesitter.query.get, lang, "highlights")
	if not qok or not query then
		return nil
	end
	local tree = parser:parse()[1]
	if not tree then
		return nil
	end

	-- per line: byte -> group; later (inner) captures overwrite outer ones
	local by_line = {}
	for id, node in query:iter_captures(tree:root(), text, 0, -1) do
		local name = query.captures[id]
		if name and not name:match("^_") and name ~= "spell" and name ~= "nospell" then
			local group = resolve_group(name, lang)
			if group then
				local sr, sc, er, ec = node:range()
				for r = sr, er do
					local line = lines[r + 1]
					if line then
						local s = (r == sr) and sc or 0
						local e = (r == er) and ec or #line
						local cols = by_line[r + 1]
						if not cols then
							cols = {}
							by_line[r + 1] = cols
						end
						for c = s, e - 1 do
							cols[c] = group
						end
					end
				end
			end
		end
	end

	local runs = {}
	for lnum, cols in pairs(by_line) do
		local out, cur, start = {}, nil, 0
		for c = 0, #lines[lnum] do
			local g = cols[c]
			if g ~= cur then
				if cur then
					table.insert(out, { start, c, cur })
				end
				cur, start = g, c
			end
		end
		runs[lnum] = out
	end
	return runs
end

---Virtual-line chunks for one line of text: token highlights layered over
---`base_group`, tabs expanded, padded with `base_group` to `width` cells.
---@param text string
---@param runs { [1]: integer, [2]: integer, [3]: string }[]|nil
---@param base_group string
---@param tabstop integer
---@param width integer
---@return table[] chunks
function M.virt_chunks(text, runs, base_group, tabstop, width)
	local chunks, col = {}, 0
	local function push(s, group)
		if s == "" then
			return
		end
		-- expand tabs against the running display column
		local parts = {}
		for piece, tab in s:gmatch("([^\t]*)(\t?)") do
			if piece ~= "" then
				table.insert(parts, piece)
				col = col + vim.fn.strdisplaywidth(piece)
			end
			if tab ~= "" then
				local n = tabstop - (col % tabstop)
				table.insert(parts, (" "):rep(n))
				col = col + n
			end
		end
		table.insert(chunks, { table.concat(parts), group and { base_group, group } or base_group })
	end

	local pos = 0
	for _, r in ipairs(runs or {}) do
		if r[1] > pos then
			push(text:sub(pos + 1, r[1]))
		end
		push(text:sub(r[1] + 1, r[2]), r[3])
		pos = r[2]
	end
	if pos < #text then
		push(text:sub(pos + 1))
	end
	if col < width then
		table.insert(chunks, { (" "):rep(width - col), base_group })
	end
	return chunks
end

return M
