-- Live hunks: diff a buffer's current lines against its base-commit lines
-- with Neovim's built-in xdiff. Pure functions, so everything runs headless.
local M = {}

---@class RvLiveHunk
---@field kind "add"|"change"|"delete"
---@field old_start integer first base line; for adds, the base line the insert follows
---@field old_count integer
---@field new_start integer first current line; for deletes, the current line the gap follows
---@field new_count integer
---@field attach integer current line the deleted base lines sit above (line_count+1 at EOF)

local text_diff = (vim.text and vim.text.diff) or vim.diff

local function join(lines)
	if #lines == 0 then
		return ""
	end
	return table.concat(lines, "\n") .. "\n"
end

---@param base string[]
---@param cur string[]
---@return RvLiveHunk[]
function M.compute(base, cur)
	local idx = text_diff(join(base), join(cur), { result_type = "indices", algorithm = "histogram" })
	local out = {}
	for _, h in ipairs(idx) do
		local os_, oc, ns, nc = h[1], h[2], h[3], h[4]
		table.insert(out, {
			kind = oc == 0 and "add" or (nc == 0 and "delete" or "change"),
			old_start = os_,
			old_count = oc,
			new_start = ns,
			new_count = nc,
			attach = nc > 0 and ns or ns + 1,
		})
	end
	return out
end

---Stable key for a hunk across buffer edits (base side doesn't move).
---@param h RvLiveHunk
---@return string
function M.key(h)
	return h.old_start .. ":" .. h.old_count
end

---Current line a hunk "lives" on: its first line, or for a pure deletion
---the line its marker sits above (clamped to the buffer).
---@param h RvLiveHunk
---@param line_count integer
---@return integer
function M.anchor_line(h, line_count)
	if h.new_count > 0 then
		return h.new_start
	end
	return math.max(1, math.min(h.attach, line_count))
end

---Hunk under a cursor line: one whose new range contains it, else a pure
---deletion whose marker sits at it.
---@param hunks RvLiveHunk[]
---@param lnum integer
---@param line_count integer
---@return RvLiveHunk|nil
function M.at_line(hunks, lnum, line_count)
	for _, h in ipairs(hunks) do
		if h.new_count > 0 and lnum >= h.new_start and lnum < h.new_start + h.new_count then
			return h
		end
	end
	for _, h in ipairs(hunks) do
		if h.new_count == 0 and M.anchor_line(h, line_count) == lnum then
			return h
		end
	end
	return nil
end

---Export snippet for current lines [ls, le] padded by `pad` context lines,
---with deleted base lines interleaved where they were removed. When the
---window touches no change, lines come back unprefixed and `has_changes`
---is false; otherwise every line carries a "+", "-" or " " marker.
---@param base string[]
---@param cur string[]
---@param hunks RvLiveHunk[]
---@param ls integer
---@param le integer
---@param pad integer
---@param max_lines integer|nil
---@return string[] lines, boolean has_changes
function M.snippet(base, cur, hunks, ls, le, pad, max_lines)
	local ws = math.max(1, ls - pad)
	local we = math.min(#cur, le + pad)
	local dels, added = {}, {}
	for _, h in ipairs(hunks) do
		if h.old_count > 0 then
			local t = dels[h.attach] or {}
			for i = h.old_start, h.old_start + h.old_count - 1 do
				table.insert(t, base[i] or "")
			end
			dels[h.attach] = t
		end
		for i = h.new_start, h.new_start + h.new_count - 1 do
			added[i] = true
		end
	end

	local rows, has_changes = {}, false
	local function emit_dels(at)
		for _, text in ipairs(dels[at] or {}) do
			table.insert(rows, { "-", text })
			has_changes = true
		end
	end
	for l = ws, we do
		emit_dels(l)
		if added[l] then
			has_changes = true
		end
		table.insert(rows, { added[l] and "+" or " ", cur[l] })
	end
	if we >= #cur then
		emit_dels(#cur + 1) -- deletion at end of file
	end

	local out = {}
	for _, r in ipairs(rows) do
		table.insert(out, has_changes and (r[1] .. r[2]) or r[2])
	end
	if max_lines and #out > max_lines then
		local extra = #out - max_lines
		out = vim.list_slice(out, 1, max_lines)
		table.insert(out, ("… (%d more line%s)"):format(extra, extra == 1 and "" or "s"))
	end
	return out, has_changes
end

return M
