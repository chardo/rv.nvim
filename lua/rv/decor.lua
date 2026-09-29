-- Extmark rendering into real file buffers: hunk markers, inline expansion
-- of deleted base lines, comment anchors/signs/hints/bodies.
--
-- Three namespaces keep concerns apart:
--   anchor  invisible range marks that track each comment through edits
--   hunks   number-column marks, deletion markers, expanded old lines
--   notes   comment signs, end-of-line hints, bodies (redrawn freely)
local hunks_mod = require("rv.hunks")
local hl = require("rv.hl")

local M = {}

M.ns = {
	anchor = vim.api.nvim_create_namespace("rv_anchor"),
	hunks = vim.api.nvim_create_namespace("rv_hunks"),
	notes = vim.api.nvim_create_namespace("rv_notes"),
}

M.opts = {
	sign = "✎", -- first line of a comment
	sign_cont = "┆", -- rest of a multi-line range
	sign_priority = 20,
	hint_width = 60,
	-- "auto": end of line when it fits in the window, else pinned to the
	-- right edge (drawn over the code) so it's never scrolled off-screen
	-- with 'nowrap'. Or force "eol" / "right_align".
	hint_pos = "auto",
	body_width = 80,
}

---@param buf integer
function M.clear(buf)
	for _, ns in pairs(M.ns) do
		pcall(vim.api.nvim_buf_clear_namespace, buf, ns, 0, -1)
	end
end

-- ---------------------------------------------------------------------------
-- Comment anchors
-- ---------------------------------------------------------------------------

---Place (or replace) the anchor mark for a comment at its recorded range.
---@param buf integer
---@param c RvComment
---@param old_id integer|nil
---@return integer extmark id
function M.set_anchor(buf, c, old_id)
	if old_id then
		pcall(vim.api.nvim_buf_del_extmark, buf, M.ns.anchor, old_id)
	end
	local lc = vim.api.nvim_buf_line_count(buf)
	local ls = math.max(1, math.min(c.line_start, lc))
	local le = math.max(ls, math.min(c.line_end, lc))
	local last = vim.api.nvim_buf_get_lines(buf, le - 1, le, false)[1] or ""
	return vim.api.nvim_buf_set_extmark(buf, M.ns.anchor, ls - 1, 0, {
		end_row = le - 1,
		end_col = #last,
		invalidate = true,
	})
end

---Current range of an anchor mark: ls, le, valid.
---@param buf integer
---@param id integer
---@return integer|nil, integer|nil, boolean
function M.get_anchor(buf, id)
	local ok, m = pcall(vim.api.nvim_buf_get_extmark_by_id, buf, M.ns.anchor, id, { details = true })
	if not ok or not m or not m[1] then
		return nil, nil, false
	end
	local d = m[3] or {}
	if d.invalid then
		return nil, nil, false
	end
	local ls = m[1] + 1
	local er = d.end_row or m[1]
	-- The end is laid at the end of the last line, so an end at col 0 of a
	-- non-blank line means the last line was deleted and the end slid onto
	-- the next one. (A blank last line legitimately ends at col 0.)
	if (d.end_col or 0) == 0 and er > m[1] then
		local line = vim.api.nvim_buf_get_lines(buf, er, er + 1, false)[1]
		if line and line ~= "" then
			er = er - 1
		end
	end
	return ls, math.max(ls, er + 1), true
end

-- ---------------------------------------------------------------------------
-- Hunks
-- ---------------------------------------------------------------------------

local function marker_line(n, width)
	local label = (" %d line%s deleted "):format(n, n == 1 and "" or "s")
	local rule = ("─"):rep(math.max(4, math.min(width, 60) - vim.fn.strdisplaywidth(label) - 2))
	return { { "╶─" .. label .. rule, "RvDeleteMarker" } }
end

---Virtual lines + placement for a hunk's deleted base lines.
local function place_virt_lines(buf, h, lc, virt_lines)
	if lc == 0 then
		return
	end
	local above = h.attach <= lc
	local row = above and (h.attach - 1) or (lc - 1)
	vim.api.nvim_buf_set_extmark(buf, M.ns.hunks, row, 0, {
		virt_lines = virt_lines,
		virt_lines_above = above,
	})
end

---Redraw hunk decorations for an attached buffer.
---@param B RvBuf
function M.draw_hunks(B)
	local buf = B.buf
	vim.api.nvim_buf_clear_namespace(buf, M.ns.hunks, 0, -1)
	local lc = vim.api.nvim_buf_line_count(buf)
	local width = vim.o.columns
	local tabstop = vim.bo[buf].tabstop

	for _, h in ipairs(B.hunks) do
		local expanded = B.expand_all or B.expanded[hunks_mod.key(h)] == true
		for l = h.new_start, h.new_start + h.new_count - 1 do
			if l >= 1 and l <= lc then
				vim.api.nvim_buf_set_extmark(buf, M.ns.hunks, l - 1, 0, {
					number_hl_group = h.kind == "add" and "RvAddNr" or "RvChangeNr",
					line_hl_group = expanded and "RvAddedLine" or nil,
					priority = 10,
				})
			end
		end
		if h.old_count > 0 then
			if expanded then
				if B.runs == nil then
					B.runs = hl.line_runs(B.base_lines, hl.lang_for_ft(vim.bo[buf].filetype)) or false
				end
				local vl = {}
				for i = h.old_start, h.old_start + h.old_count - 1 do
					local runs = B.runs and B.runs[i] or nil
					table.insert(vl, hl.virt_chunks(B.base_lines[i] or "", runs, "RvDeletedLine", tabstop, width))
				end
				place_virt_lines(buf, h, lc, vl)
			elseif h.kind == "delete" then
				place_virt_lines(buf, h, lc, { marker_line(h.old_count, width) })
			end
		end
	end
end

-- ---------------------------------------------------------------------------
-- Comment notes
-- ---------------------------------------------------------------------------

local function truncate(s, n)
	if vim.fn.strdisplaywidth(s) <= n then
		return s
	end
	return vim.fn.strcharpart(s, 0, n - 1) .. "…"
end

local function wrap(text, width)
	local out = {}
	for _, para in ipairs(vim.split(text, "\n", { plain = true })) do
		local line = ""
		for word in para:gmatch("%S+") do
			if line == "" then
				line = word
			elseif vim.fn.strdisplaywidth(line .. " " .. word) <= width then
				line = line .. " " .. word
			else
				table.insert(out, line)
				line = word
			end
		end
		table.insert(out, line)
	end
	return out
end

---Where to put a comment's hint on line `lnum` (see opts.hint_pos).
local function hint_pos(buf, lnum, text)
	if M.opts.hint_pos ~= "auto" then
		return M.opts.hint_pos
	end
	local win = vim.fn.bufwinid(buf)
	if win == -1 or vim.wo[win].wrap then
		return "eol"
	end
	local info = vim.fn.getwininfo(win)[1]
	local avail = info.width - info.textoff
	local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
	local used = vim.fn.strdisplaywidth(line) + 1 + vim.fn.strdisplaywidth(text)
	return used <= avail and "eol" or "right_align"
end

---Redraw comment signs, hints and (optionally) bodies for a buffer.
---@param B RvBuf
---@param list RvComment[] comments on this buffer's file
---@param show_bodies boolean
function M.draw_notes(B, list, show_bodies)
	local buf = B.buf
	vim.api.nvim_buf_clear_namespace(buf, M.ns.notes, 0, -1)
	local lc = vim.api.nvim_buf_line_count(buf)
	for _, c in ipairs(list) do
		local ls = math.max(1, math.min(c.line_start, lc))
		local le = math.max(ls, math.min(c.line_end, lc))
		local sign_hl = c.status == "ok" and "RvCommentSign" or "RvCommentSignMoved"
		for l = ls, le do
			vim.api.nvim_buf_set_extmark(buf, M.ns.notes, l - 1, 0, {
				sign_text = l == ls and M.opts.sign or M.opts.sign_cont,
				sign_hl_group = sign_hl,
				priority = M.opts.sign_priority,
			})
		end
		local first = vim.split(c.body, "\n", { plain = true })[1] or ""
		local flag = c.status == "orphaned" and " (lost its line)" or (c.status == "moved" and " (moved)" or "")
		local text = " ✎ " .. truncate(first, M.opts.hint_width) .. flag .. " "
		local opts = {
			virt_text = { { text, "RvCommentHint" } },
			virt_text_pos = hint_pos(buf, ls, text),
		}
		if show_bodies then
			local vl = {}
			for _, line in ipairs(wrap(c.body, M.opts.body_width)) do
				table.insert(vl, { { "  │ " .. line, "RvCommentBody" } })
			end
			vim.api.nvim_buf_set_extmark(buf, M.ns.notes, le - 1, 0, { virt_lines = vl })
		end
		vim.api.nvim_buf_set_extmark(buf, M.ns.notes, ls - 1, 0, opts)
	end
end

return M
