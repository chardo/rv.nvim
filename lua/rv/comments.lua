-- Comment store: CRUD, anchoring/remap across diff refreshes, persistence.
local diff = require("rv.diff")

local M = {}

M.opts = { min_ratio = 0.6 }

---@class RvComment
---@field id string
---@field file string repo-relative path (new_path; old_path only for deleted files)
---@field side "new"|"old"
---@field line_start integer
---@field line_end integer
---@field fingerprint { kind: string, text: string }[] trimmed chosen-side line texts
---@field snippet string[] marker-prefixed export snippet (refreshed on remap)
---@field body string
---@field created_at integer
---@field updated_at integer
---@field status "ok"|"moved"|"orphaned"

local counter = 0
function M.new_id()
	counter = counter + 1
	return ("%x%04x"):format(vim.loop.hrtime() % 0xFFFFFF, counter)
end

---Trimmed text fingerprint of the chosen-side rows in [rs, re].
---@param rows RvRow[]
---@param rs integer
---@param re integer
---@param side "new"|"old"
---@return { kind: string, text: string }[]
function M.build_fingerprint(rows, rs, re, side)
	local fp = {}
	for r = rs, re do
		local row = rows[r]
		local row_side = diff.side_of(row)
		if row_side == "both" or row_side == side then
			table.insert(fp, { kind = row.kind, text = vim.trim(row.text) })
		end
	end
	return fp
end

---Add a comment from a resolved anchor.
---@param session RvSession
---@param anchor RvAnchor
---@param body string
---@return RvComment
function M.add(session, anchor, body)
	local file = session.files[anchor.file_idx]
	local now = os.time()
	local c = {
		id = M.new_id(),
		file = diff.display_path(file),
		side = anchor.side,
		line_start = anchor.line_start,
		line_end = anchor.line_end,
		fingerprint = M.build_fingerprint(session.rows, anchor.row_start, anchor.row_end, anchor.side),
		snippet = diff.slice_snippet(session.rows, anchor.row_start, anchor.row_end, M.opts.export_context or 2),
		body = body,
		created_at = now,
		updated_at = now,
		status = "ok",
	}
	session.comments[c.id] = c
	M.save(session)
	return c
end

---@param session RvSession
---@param id string
---@param body string
function M.update(session, id, body)
	local c = session.comments[id]
	if c then
		c.body = body
		c.updated_at = os.time()
		M.save(session)
	end
end

---@param session RvSession
---@param id string
function M.delete(session, id)
	session.comments[id] = nil
	M.save(session)
end

---@param session RvSession
---@return integer
function M.count(session)
	return vim.tbl_count(session.comments)
end

-- ---------------------------------------------------------------------------
-- Row lookup helpers
-- ---------------------------------------------------------------------------

---Buffer row range a comment currently displays at, or nil (orphaned / file
---not in diff). Derived from rows each call — rows are the source of truth.
---@param session RvSession
---@param c RvComment
---@return integer|nil, integer|nil
function M.row_range(session, c)
	if c.status == "orphaned" and not M.find_file_idx(session, c) then
		return nil, nil
	end
	local file_idx = M.find_file_idx(session, c)
	if not file_idx then
		return nil, nil
	end
	local rs, re
	for r, row in ipairs(session.rows) do
		if row.file_idx == file_idx and diff.is_commentable(row) then
			local side = diff.side_of(row)
			if side == "both" or side == c.side then
				local ln = (c.side == "new") and row.new_lineno or row.old_lineno
				if ln and ln >= c.line_start and ln <= c.line_end then
					rs = rs or r
					re = r
				end
			end
		end
	end
	return rs, re
end

---@param session RvSession
---@param c RvComment
---@return integer|nil
function M.find_file_idx(session, c)
	for fi, f in ipairs(session.files) do
		if f.new_path == c.file or f.old_path == c.file then
			return fi
		end
	end
	return nil
end

---Comments covering a buffer row, sorted innermost-first.
---@param session RvSession
---@param row integer
---@return RvComment[]
function M.at_row(session, row)
	local hits = {}
	for _, c in pairs(session.comments) do
		local rs, re = M.row_range(session, c)
		if rs and row >= rs and row <= re then
			table.insert(hits, { c = c, span = re - rs })
		end
	end
	table.sort(hits, function(a, b)
		return a.span < b.span
	end)
	local out = {}
	for _, h in ipairs(hits) do
		table.insert(out, h.c)
	end
	return out
end

---Comment ids sorted by display position (file order, then row).
---@param session RvSession
---@return string[] ids, table<string, integer> id -> start row (displayable only)
function M.sorted_ids(session)
	local entries = {}
	for id, c in pairs(session.comments) do
		local rs = M.row_range(session, c)
		table.insert(entries, { id = id, row = rs or math.huge, created = c.created_at })
	end
	table.sort(entries, function(a, b)
		if a.row ~= b.row then
			return a.row < b.row
		end
		return a.created < b.created
	end)
	local ids, rows = {}, {}
	for _, e in ipairs(entries) do
		table.insert(ids, e.id)
		if e.row ~= math.huge then
			rows[e.id] = e.row
		end
	end
	return ids, rows
end

-- ---------------------------------------------------------------------------
-- Remapping
-- ---------------------------------------------------------------------------

---Ordered (lineno, kind, trimmed text) entries for one side of a file.
local function side_lines(file, side)
	local out = {}
	for _, hunk in ipairs(file.hunks) do
		for _, dl in ipairs(hunk.lines) do
			local s = (dl.kind == "context") and "both" or (dl.kind == "add" and "new" or "old")
			if s == "both" or s == side then
				table.insert(out, {
					lineno = (side == "new") and dl.new_lineno or dl.old_lineno,
					kind = dl.kind,
					text = vim.trim(dl.text),
				})
			end
		end
	end
	return out
end

---Exact match: every fingerprint entry found at its expected lineno.
local function exact_match(entries, c)
	local by_lineno = {}
	for _, e in ipairs(entries) do
		by_lineno[e.lineno] = e
	end
	local want = c.line_end - c.line_start + 1
	if #c.fingerprint ~= want then
		-- fingerprint length can legitimately differ from the lineno span
		-- (e.g. old-side comment whose range skips add lines); fall through
		-- to positional check on first/last only.
		local first = by_lineno[c.line_start]
		local last = by_lineno[c.line_end]
		return first ~= nil and last ~= nil
			and first.text == c.fingerprint[1].text
			and last.text == c.fingerprint[#c.fingerprint].text
	end
	for i, fp in ipairs(c.fingerprint) do
		local e = by_lineno[c.line_start + i - 1]
		if not e or e.text ~= fp.text then
			return false
		end
	end
	return true
end

---Best ordered-subsequence match of the fingerprint over the entries.
---Returns start_lineno, end_lineno, ratio or nil.
local function subsequence_match(entries, c)
	local fp = c.fingerprint
	if #fp == 0 or #entries == 0 then
		return nil
	end
	local best = nil
	for start = 1, #entries do
		if entries[start].text == fp[1].text then
			local fi = 2
			local last_idx = start
			for ei = start + 1, #entries do
				if fi > #fp then
					break
				end
				if entries[ei].text == fp[fi].text then
					last_idx = ei
					fi = fi + 1
				end
			end
			local matched = fi - 1
			local ratio = matched / #fp
			local last_ok = entries[last_idx].text == fp[#fp].text
			if ratio >= M.opts.min_ratio and last_ok then
				local dist = math.abs(entries[start].lineno - c.line_start)
				if not best or ratio > best.ratio or (ratio == best.ratio and dist < best.dist) then
					best = {
						start_lineno = entries[start].lineno,
						end_lineno = entries[last_idx].lineno,
						ratio = ratio,
						dist = dist,
					}
				end
			end
		end
	end
	return best
end

---Nearest changed (add/del) line to the anchor midpoint.
local function nearest_changed(file, side, target)
	local best, best_dist
	for _, hunk in ipairs(file.hunks) do
		for _, dl in ipairs(hunk.lines) do
			if dl.kind ~= "context" then
				local ln = (side == "new") and dl.new_lineno or dl.old_lineno
				if ln then
					local d = math.abs(ln - target)
					if not best_dist or d < best_dist then
						best, best_dist = ln, d
					end
				end
			end
		end
	end
	return best
end

---Refresh a comment's snippet from its current row range.
local function refresh_snippet(session, c)
	local rs, re = M.row_range(session, c)
	if rs and re then
		c.snippet = diff.slice_snippet(session.rows, rs, re, 2)
	end
end

---Re-anchor every comment against freshly parsed files/rows.
---@param session RvSession
function M.remap_all(session)
	for _, c in pairs(session.comments) do
		local fi = M.find_file_idx(session, c)
		if not fi then
			c.status = "orphaned"
		else
			local entries = side_lines(session.files[fi], c.side)
			if exact_match(entries, c) then
				c.status = "ok"
				refresh_snippet(session, c)
			else
				local m = subsequence_match(entries, c)
				if m then
					c.line_start = m.start_lineno
					c.line_end = m.end_lineno
					c.status = "moved"
					refresh_snippet(session, c)
				else
					local mid = math.floor((c.line_start + c.line_end) / 2)
					local ln = nearest_changed(session.files[fi], c.side, mid)
					if ln then
						c.line_start, c.line_end = ln, ln
					end
					c.status = "orphaned"
					-- keep the stale snippet: it shows what the comment was about
				end
			end
		end
	end
end

-- ---------------------------------------------------------------------------
-- Persistence
-- ---------------------------------------------------------------------------

local function sanitize(s)
	return (s:gsub("^/", ""):gsub("[/:\\]", "%%"))
end

---@param root string
---@param branch string
---@return string
function M.draft_path(root, branch)
	return table.concat({
		vim.fn.stdpath("state"),
		"rv",
		sanitize(root),
		sanitize(branch) .. ".json",
	}, "/")
end

---@param session RvSession
function M.save(session)
	local path = M.draft_path(session.root, session.branch)
	vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
	local payload = {
		version = 1,
		root = session.root,
		branch = session.branch,
		refspec_label = session.refspec.label,
		refspec_revs = session.refspec.revs,
		refspec_touches_worktree = session.refspec.touches_worktree,
		saved_at = os.time(),
		comments = vim.tbl_values(session.comments),
	}
	local tmp = path .. ".tmp"
	local fd = io.open(tmp, "w")
	if not fd then
		vim.notify("rv: cannot write draft file " .. path, vim.log.levels.ERROR)
		return
	end
	fd:write(vim.json.encode(payload))
	fd:close()
	vim.loop.fs_rename(tmp, path)
end

---Load a draft for root+branch. nil when absent/unreadable.
---@param root string
---@param branch string
---@return { refspec: RvRefspec, comments: RvComment[] }|nil
function M.load(root, branch)
	local path = M.draft_path(root, branch)
	local fd = io.open(path, "r")
	if not fd then
		return nil
	end
	local raw = fd:read("*a")
	fd:close()
	local ok, data = pcall(vim.json.decode, raw)
	if not ok or type(data) ~= "table" or data.version ~= 1 then
		return nil
	end
	return {
		refspec = {
			revs = data.refspec_revs or {},
			label = data.refspec_label or "worktree vs index",
			touches_worktree = data.refspec_touches_worktree == true,
		},
		comments = data.comments or {},
	}
end

---Delete the draft file (all comments exported / review finished).
---@param root string
---@param branch string
function M.delete_draft(root, branch)
	vim.fn.delete(M.draft_path(root, branch))
end

return M
