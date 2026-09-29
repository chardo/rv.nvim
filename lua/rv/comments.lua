-- Comment records and re-anchoring against a file's current lines.
-- Pure (no buffers or extmarks), so everything here runs headless.
local M = {}

M.opts = { min_ratio = 0.6 }

---@class RvComment
---@field id string
---@field file string repo-relative path
---@field line_start integer
---@field line_end integer
---@field fingerprint string[] trimmed text of the anchored lines (last known)
---@field original string[] raw anchored lines when the comment was made
---@field body string
---@field created_at integer
---@field updated_at integer
---@field status "ok"|"moved"|"orphaned"

local counter = 0
function M.new_id()
	counter = counter + 1
	return ("%x%04x"):format(vim.loop.hrtime() % 0xFFFFFF, counter)
end

---@param raw string[]
---@return string[]
function M.fingerprint(raw)
	local fp = {}
	for i, l in ipairs(raw) do
		fp[i] = vim.trim(l)
	end
	return fp
end

---@param file string
---@param ls integer
---@param le integer
---@param lines string[] the file's current lines
---@param body string
---@return RvComment
function M.new(file, ls, le, lines, body)
	local raw = vim.list_slice(lines, ls, le)
	local now = os.time()
	return {
		id = M.new_id(),
		file = file,
		line_start = ls,
		line_end = le,
		fingerprint = M.fingerprint(raw),
		original = raw,
		body = body,
		created_at = now,
		updated_at = now,
		status = "ok",
	}
end

---Best greedy ordered-subsequence match of `fp` in `t` (trimmed lines)
---that starts and ends on the fingerprint's endpoints.
local function subsequence_match(t, fp, near)
	local n = #fp
	local best
	for start = 1, #t do
		if t[start] == fp[1] then
			local fi, last = 2, start
			local limit = math.min(#t, start + 3 * n + 10)
			for ti = start + 1, limit do
				if fi > n then
					break
				end
				if t[ti] == fp[fi] then
					last, fi = ti, fi + 1
				end
			end
			local ratio = (fi - 1) / n
			if ratio >= M.opts.min_ratio and t[last] == fp[n] then
				local dist = math.abs(start - near)
				if not best or ratio > best.ratio or (ratio == best.ratio and dist < best.dist) then
					best = { s = start, e = last, ratio = ratio, dist = dist }
				end
			end
		end
	end
	return best
end

---Re-anchor a comment against a file's current lines, updating its range
---and status in place:
---  exact text at the stored position, or nearest exact elsewhere -> ok
---  >= min_ratio ordered subsequence (endpoints intact)             -> moved
---  otherwise clamped to the old position                           -> orphaned
---@param c RvComment
---@param lines string[]
function M.reanchor(c, lines)
	local fp = c.fingerprint
	local n = #fp
	local t = {}
	for i, l in ipairs(lines) do
		t[i] = vim.trim(l)
	end
	local function exact_at(s)
		for i = 1, n do
			if t[s + i - 1] ~= fp[i] then
				return false
			end
		end
		return true
	end
	local function place(s, e, status)
		c.line_start, c.line_end, c.status = s, e, status
	end

	if n == 0 or #t == 0 then
		local s = math.max(1, math.min(c.line_start, #t))
		return place(s, s, "orphaned")
	end
	if exact_at(c.line_start) then
		return place(c.line_start, c.line_start + n - 1, "ok")
	end
	local best
	for s = 1, #t - n + 1 do
		if t[s] == fp[1] and exact_at(s) then
			if not best or math.abs(s - c.line_start) < math.abs(best - c.line_start) then
				best = s
			end
		end
	end
	if best then
		return place(best, best + n - 1, "ok")
	end
	local m = subsequence_match(t, fp, c.line_start)
	if m then
		return place(m.s, m.e, "moved")
	end
	local s = math.max(1, math.min(c.line_start, #t))
	local e = math.max(s, math.min(c.line_end, #t))
	place(s, e, "orphaned")
end

---Comments sorted by file, then position, then creation time.
---@param store table<string, RvComment>
---@return RvComment[]
function M.sorted(store)
	local list = vim.tbl_values(store)
	table.sort(list, function(a, b)
		if a.file ~= b.file then
			return a.file < b.file
		end
		if a.line_start ~= b.line_start then
			return a.line_start < b.line_start
		end
		return a.created_at < b.created_at
	end)
	return list
end

---Comments on `file`, sorted by position.
---@param store table<string, RvComment>
---@param file string
---@return RvComment[]
function M.for_file(store, file)
	local out = {}
	for _, c in ipairs(M.sorted(store)) do
		if c.file == file then
			table.insert(out, c)
		end
	end
	return out
end

---Comments on `file` covering `lnum`, innermost (smallest range) first.
---@param store table<string, RvComment>
---@param file string
---@param lnum integer
---@return RvComment[]
function M.at_line(store, file, lnum)
	local hits = {}
	for _, c in pairs(store) do
		if c.file == file and lnum >= c.line_start and lnum <= c.line_end then
			table.insert(hits, c)
		end
	end
	table.sort(hits, function(a, b)
		return (a.line_end - a.line_start) < (b.line_end - b.line_start)
	end)
	return hits
end

return M
