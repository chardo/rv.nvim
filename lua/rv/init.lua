-- rv: review changes inside your normal buffers. Leave comments on
-- lines or ranges while you browse, peek at deleted code inline, export
-- everything as markdown for a coding agent.
local session = require("rv.session")
local comments = require("rv.comments")
local hunks = require("rv.hunks")
local decor = require("rv.decor")
local git = require("rv.git")
local ui = require("rv.ui")

local M = {}

M.opts = {
	keymaps = true,
	context_lines = 3,
	refresh_debounce_ms = 150,
	export = { context = 2, max_snippet_lines = 80 },
	anchor = { min_ratio = 0.6 },
	gitsigns = true, -- point gitsigns at the review base while a session runs
	max_ts_lines = 20000, -- skip treesitter on base files longer than this
	hint_pos = "auto", -- "auto" | "eol" | "right_align" (comment hints)
}

local function notify(msg, level)
	vim.notify("rv: " .. msg, level or vim.log.levels.INFO)
end

local function plural(n, word)
	return ("%d %s%s"):format(n, word, n == 1 and "" or "s")
end

local function define_highlights()
	local hl = vim.api.nvim_set_hl
	hl(0, "RvAddNr", { link = "Added", default = true })
	hl(0, "RvChangeNr", { link = "Changed", default = true })
	hl(0, "RvDeleteMarker", { link = "Removed", default = true })
	hl(0, "RvDeletedLine", { link = "DiffDelete", default = true })
	hl(0, "RvAddedLine", { link = "DiffAdd", default = true })
	hl(0, "RvCommentSign", { link = "DiagnosticHint", default = true })
	hl(0, "RvCommentSignMoved", { link = "DiagnosticWarn", default = true })
	hl(0, "RvCommentHint", { link = "DiagnosticVirtualTextHint", default = true })
	hl(0, "RvCommentBody", { link = "Comment", default = true })
	hl(0, "RvSeen", { link = "Added", default = true })
end

local function repo_root()
	local dir = vim.fn.expand("%:p:h")
	if dir == "" or dir:match("^%w+://") then
		dir = vim.fn.getcwd()
	end
	return git.root_for(dir) or git.root_for(vim.fn.getcwd())
end

---The running session, or nil (with a hint).
local function need_session()
	local S = session.current
	if not S then
		notify("no review session — <leader>rr to start one", vim.log.levels.WARN)
	end
	return S
end

---The running session, starting one (base from draft, else HEAD) if needed.
local function ensure_session(defer_files)
	if session.current then
		return session.current
	end
	local root = repo_root()
	if not root then
		notify("not inside a git repository", vim.log.levels.ERROR)
		return nil
	end
	local S = session.start(root, nil, defer_files)
	if S then
		notify(("review started (base %s)"):format(S.base.label))
	end
	return S
end

---Session + attached state for the current buffer, attaching if needed.
local function current_buf(S)
	local buf = vim.api.nvim_get_current_buf()
	local B = S.bufs[buf] or session.attach(S, buf)
	if not B then
		notify("this buffer isn't a reviewable file in " .. vim.fn.fnamemodify(S.root, ":~"), vim.log.levels.WARN)
	end
	return B
end

-- ---------------------------------------------------------------------------
-- Session
-- ---------------------------------------------------------------------------

function M.toggle()
	if session.current then
		local S = session.current
		session.sync_all(S)
		local n = vim.tbl_count(S.comments)
		session.stop()
		notify(("review stopped — %s kept in the draft"):format(plural(n, "comment")))
		return
	end
	local root = repo_root()
	if not root then
		notify("not inside a git repository", vim.log.levels.ERROR)
		return
	end
	local S = session.start(root)
	if not S then
		return
	end
	local n = vim.tbl_count(S.comments)
	notify(("review started (base %s, %s changed%s)"):format(
		S.base.label,
		plural(#S.files, "file"),
		n > 0 and (", " .. plural(n, "draft comment") .. " restored") or ""
	))
end

---@param base RvBase
local function use_base(base)
	if session.current then
		if session.set_base(session.current, base) then
			notify(("base is now %s (%s changed)"):format(base.label, plural(#session.current.files, "file")))
		end
	else
		local root = repo_root()
		if not root then
			return
		end
		local S = session.start(root, base)
		if S then
			notify(("review started (base %s)"):format(base.label))
		end
	end
end

function M.pick_base()
	local root = repo_root()
	if not root then
		notify("not inside a git repository", vim.log.levels.ERROR)
		return
	end
	local items = {
		{ display = "Uncommitted changes", hint = "HEAD", value = { rev = "HEAD", label = "HEAD" } },
		{ display = "Last commit + uncommitted", hint = "HEAD~1", value = { rev = "HEAD~1", label = "HEAD~1" } },
	}
	local db = git.default_base(root)
	if db then
		table.insert(items, {
			display = "Whole branch",
			hint = db .. "...",
			value = { rev = db, merge_base = true, label = db .. "..." },
		})
	end
	table.insert(items, { display = "Type a ref…", hint = "e.g. main... or abc123", value = "__input__" })
	ui.select_list({
		title = "rv — review against",
		items = items,
		on_pick = function(value)
			if value == "__input__" then
				vim.ui.input({ prompt = "Base ref (REF, or REF... for merge-base): " }, function(input)
					if input and vim.trim(input) ~= "" then
						use_base(session.parse_base(input))
					end
				end)
			else
				use_base(value)
			end
		end,
	})
end

---Statusline component: "" when no session is running.
---@return string
function M.statusline()
	local S = session.current
	if not S then
		return ""
	end
	local seen, total = session.seen_counts(S)
	local parts = { "rv:" .. S.base.label }
	local n = vim.tbl_count(S.comments)
	if n > 0 then
		table.insert(parts, "✎" .. n)
	end
	table.insert(parts, ("✓%d/%d"):format(seen, total))
	local B = S.bufs[vim.api.nvim_get_current_buf()]
	if B and S.hashes[B.path] then
		table.insert(parts, session.is_seen(S, B.path) and "[seen]" or "[unseen]")
	end
	return table.concat(parts, " ")
end

function M.status()
	local S = session.current
	local lines = {}
	local function add(s)
		table.insert(lines, " " .. s)
	end
	if S then
		session.sync_all(S)
		session.refresh_files(S)
		local seen, total = session.seen_counts(S)
		local stats = require("rv.diff").file_stats(S.files)
		local attention = 0
		for _, c in pairs(S.comments) do
			if c.status ~= "ok" then
				attention = attention + 1
			end
		end
		add("● Review session ACTIVE")
		add("")
		add(("repo      %s  (branch %s)"):format(vim.fn.fnamemodify(S.root, ":~"), S.branch))
		add(("base      %s  (%s)"):format(S.base.label, S.sha:sub(1, 7)))
		add(("files     %s changed  +%d −%d  ·  %d seen"):format(total, stats.additions, stats.deletions, seen))
		add(("comments  %d%s"):format(vim.tbl_count(S.comments),
			attention > 0 and ("  (%d moved/lost)"):format(attention) or ""))
		add(("buffers   %d decorated"):format(vim.tbl_count(S.bufs)))
		add(("draft     %s"):format(vim.fn.fnamemodify(require("rv.store").path(S.root, S.branch), ":~")))
		add("")
		add("<leader>rr stop · rb base · rf files · rl comments · re export")
	else
		add("○ No review session")
		local root = repo_root()
		if root then
			local branch = git.branch(root)
			local draft = require("rv.store").load(root, branch)
			add("")
			add(("repo      %s  (branch %s)"):format(vim.fn.fnamemodify(root, ":~"), branch))
			if draft then
				add(("draft     %s, base %s"):format(plural(#draft.comments, "comment"),
					draft.base and draft.base.label or "HEAD"))
			else
				add("draft     none")
			end
		end
		add("")
		add("<leader>rr start · <leader>rb start against a chosen base")
	end
	ui.info("rv status", lines)
end

-- ---------------------------------------------------------------------------
-- Comments
-- ---------------------------------------------------------------------------

---Comment on the current line / visual range, or edit the comment under
---the cursor (normal mode).
---@param visual boolean
function M.comment(visual)
	local ls, le
	if visual then
		ls, le = vim.fn.line("v"), vim.fn.line(".")
		if ls > le then
			ls, le = le, ls
		end
		vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
	else
		ls = vim.fn.line(".")
		le = ls
	end
	local S = ensure_session()
	if not S then
		return
	end
	local B = current_buf(S)
	if not B then
		return
	end
	session.sync(S, B)
	local existing = not visual and comments.at_line(S.comments, B.path, ls)[1] or nil
	local title = existing
		and ("edit comment · %s:%d"):format(B.path, existing.line_start)
		or (ls == le and ("%s:%d"):format(B.path, ls) or ("%s:%d-%d"):format(B.path, ls, le))
	ui.comment_editor({ title = title, initial = existing and existing.body or "" }, function(body)
		if not session.current or session.current ~= S then
			return
		end
		if existing then
			if body == "" then
				session.delete_comment(S, existing.id)
			else
				session.update_comment(S, existing.id, body)
			end
		elseif body ~= "" then
			session.add_comment(S, B, ls, le, body)
		end
	end)
end

function M.delete_comment()
	local S = need_session()
	local B = S and current_buf(S)
	if not B then
		return
	end
	session.sync(S, B)
	local c = comments.at_line(S.comments, B.path, vim.fn.line("."))[1]
	if not c then
		notify("no comment on this line")
		return
	end
	session.delete_comment(S, c.id)
	notify("comment deleted")
end

function M.toggle_bodies()
	local S = need_session()
	if not S then
		return
	end
	S.show_bodies = not S.show_bodies
	session.redraw_all(S)
end

---@param delta 1|-1
function M.jump_comment(delta)
	local S = need_session()
	if not S then
		return
	end
	session.sync_all(S)
	local B = S.bufs[vim.api.nvim_get_current_buf()]
	local path = B and B.path or ""
	local lnum = vim.fn.line(".")
	local list = comments.sorted(S.comments)
	local target
	if delta > 0 then
		for _, c in ipairs(list) do
			if c.file > path or (c.file == path and c.line_start > lnum) then
				target = c
				break
			end
		end
	else
		for i = #list, 1, -1 do
			local c = list[i]
			if c.file < path or (c.file == path and c.line_start < lnum) then
				target = c
				break
			end
		end
	end
	if not target then
		notify(delta > 0 and "no more comments" or "no earlier comments")
		return
	end
	M.jump_to(target.file, target.line_start)
end

---Open a repo file (if needed) and put the cursor on a line.
---@param path string
---@param lnum integer
function M.jump_to(path, lnum)
	local S = session.current
	if not S then
		return
	end
	local B = S.bufs[vim.api.nvim_get_current_buf()]
	if not B or B.path ~= path then
		vim.cmd.edit(vim.fn.fnameescape(S.root .. "/" .. path))
	end
	local lc = vim.api.nvim_buf_line_count(0)
	vim.api.nvim_win_set_cursor(0, { math.max(1, math.min(lnum, lc)), 0 })
	vim.cmd("normal! zv")
end

function M.list_comments()
	local S = session.current
	if S then
		session.sync_all(S)
	else
		S = ensure_session()
		if not S then
			return
		end
	end
	local list = comments.sorted(S.comments)
	if #list == 0 then
		notify("no comments yet — <leader>rc on a line", vim.log.levels.WARN)
		return
	end
	local items = {}
	for _, c in ipairs(list) do
		table.insert(items, { comment = c, abs = S.root .. "/" .. c.file })
	end
	require("rv.picker").comments(items, function(it)
		M.jump_to(it.comment.file, it.comment.line_start)
	end, function(it)
		session.delete_comment(S, it.comment.id)
	end)
end

-- ---------------------------------------------------------------------------
-- Hunks
-- ---------------------------------------------------------------------------

---@param delta 1|-1
function M.jump_hunk(delta)
	local S = need_session()
	local B = S and current_buf(S)
	if not B then
		return
	end
	local lc = vim.api.nvim_buf_line_count(B.buf)
	local lnum = vim.fn.line(".")
	local target
	for i = (delta > 0 and 1 or #B.hunks), (delta > 0 and #B.hunks or 1), delta do
		local l = hunks.anchor_line(B.hunks[i], lc)
		if (delta > 0 and l > lnum) or (delta < 0 and l < lnum) then
			target = l
			break
		end
	end
	if not target then
		notify(#B.hunks == 0 and "no changes in this file" or (delta > 0 and "no more changes" or "no earlier changes"))
		return
	end
	vim.cmd("normal! m'")
	vim.api.nvim_win_set_cursor(0, { target, 0 })
	vim.cmd("normal! zv")
end

---Toggle inline display of the deleted base lines for the hunk at the
---cursor.
function M.toggle_expand()
	local S = need_session()
	local B = S and current_buf(S)
	if not B then
		return
	end
	local h = hunks.at_line(B.hunks, vim.fn.line("."), vim.api.nvim_buf_line_count(B.buf))
	if not h then
		notify("no change on this line")
		return
	end
	local key = hunks.key(h)
	if B.expand_all then
		-- collapsing one hunk out of "expand all": materialize the rest
		B.expand_all = false
		for _, other in ipairs(B.hunks) do
			B.expanded[hunks.key(other)] = true
		end
	end
	B.expanded[key] = not B.expanded[key] or nil
	decor.draw_hunks(B)
end

---Toggle inline display for every hunk in the buffer.
function M.toggle_expand_all()
	local S = need_session()
	local B = S and current_buf(S)
	if not B then
		return
	end
	local any = B.expand_all or next(B.expanded) ~= nil
	B.expand_all = not any
	B.expanded = {}
	decor.draw_hunks(B)
end

-- ---------------------------------------------------------------------------
-- Files / seen
-- ---------------------------------------------------------------------------

local function file_items(S)
	local counts = {}
	for _, c in pairs(S.comments) do
		counts[c.file] = (counts[c.file] or 0) + 1
	end
	local items = {}
	local diff = require("rv.diff")
	for _, f in ipairs(S.files) do
		local path = diff.display_path(f)
		table.insert(items, {
			path = path,
			file = f,
			seen = session.is_seen(S, path),
			n_comments = counts[path] or 0,
		})
	end
	return items
end

function M.files()
	local S = ensure_session(true)
	if not S then
		return
	end
	session.sync_all(S)
	local update, buf = require("rv.picker").files(file_items(S), S.root, function(it)
		if session.current ~= S then
			return
		end
		if it.file.status == "deleted" then
			notify(it.path .. " was deleted — nothing to open")
			return
		end
		local first = it.file.hunks[1]
		M.jump_to(it.path, first and math.max(1, first.new_start) or 1)
	end)
	local listener = vim.api.nvim_create_autocmd("User", {
		pattern = "RvSessionChanged",
		callback = function()
			if session.current ~= S then
				update(nil)
			elseif not S.loading and #S.files == 0 then
				update(nil)
				notify("no changes vs " .. S.base.label)
			else
				update(file_items(S))
			end
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = buf,
		once = true,
		callback = function()
			vim.api.nvim_del_autocmd(listener)
		end,
	})
	session.check_base(S)
end

function M.toggle_seen()
	local S = need_session()
	local B = S and current_buf(S)
	if not B then
		return
	end
	local state = session.toggle_seen(S, B.path)
	if state == nil then
		notify(B.path .. " has no changes vs " .. S.base.label .. " (on disk)")
	else
		local seen, total = session.seen_counts(S)
		notify(("%s marked %s (%d/%d seen)"):format(B.path, state and "seen" or "unseen", seen, total))
	end
end

-- ---------------------------------------------------------------------------
-- Export / discard
-- ---------------------------------------------------------------------------

---Session to export from: the live one, or a transient one built from
---this repo's draft.
local function export_session()
	local S = session.current
	if S then
		session.sync_all(S)
		return S
	end
	local root = repo_root()
	if not root then
		return nil
	end
	local branch = git.branch(root)
	local draft = require("rv.store").load(root, branch)
	if not draft then
		return nil
	end
	local base = draft.base or session.DEFAULT_BASE
	local sha = session.resolve(root, base)
	if not sha then
		return nil
	end
	local cs = {}
	for _, c in ipairs(draft.comments) do
		cs[c.id] = c
	end
	return { root = root, branch = branch, base = base, sha = sha, comments = cs, bufs = {} }
end

function M.export()
	local S = export_session()
	if not S then
		notify("nothing to export — no session or draft here", vim.log.levels.WARN)
		return
	end
	local md, err = require("rv.render").build(S)
	if not md then
		notify(err, vim.log.levels.WARN)
		return
	end
	vim.fn.setreg("+", md)
	notify(plural(vim.tbl_count(S.comments), "comment") .. " copied to clipboard as markdown")
end

---Discard all comments and seen marks for this repo + branch.
---@param opts { force: boolean }|nil
function M.discard(opts)
	local store = require("rv.store")
	local S = session.current
	local root, branch, n
	if S then
		root, branch, n = S.root, S.branch, vim.tbl_count(S.comments)
	else
		root = repo_root()
		if not root then
			return
		end
		branch = git.branch(root)
		local draft = store.load(root, branch)
		n = draft and #draft.comments or 0
	end
	if not (opts and opts.force) then
		local choice = vim.fn.confirm(
			("Discard %s and seen marks for %s?"):format(plural(n, "comment"), branch),
			"&Discard\n&Cancel", 2
		)
		if choice ~= 1 then
			return
		end
	end
	if S then
		for id in pairs(S.comments) do
			session.delete_comment(S, id)
		end
		S.seen = {}
		session.save(S)
		pcall(vim.cmd.redrawstatus)
	else
		store.delete(root, branch)
	end
	notify(("discarded %s"):format(plural(n, "comment")))
end

-- ---------------------------------------------------------------------------
-- Setup
-- ---------------------------------------------------------------------------

local function buffer_keymaps(buf)
	local function map(lhs, rhs, desc)
		vim.keymap.set("n", lhs, rhs, { buffer = buf, silent = true, desc = "Review: " .. desc })
	end
	map("]h", function() M.jump_hunk(1) end, "next change")
	map("[h", function() M.jump_hunk(-1) end, "previous change")
	map("]r", function() M.jump_comment(1) end, "next comment")
	map("[r", function() M.jump_comment(-1) end, "previous comment")
end

local function clear_buffer_keymaps(buf)
	for _, lhs in ipairs({ "]h", "[h", "]r", "[r" }) do
		pcall(vim.keymap.del, "n", lhs, { buffer = buf })
	end
end

local timers = {}

local function debounced_refresh(buf)
	local S = session.current
	if not S or not S.bufs[buf] then
		return
	end
	if timers[buf] then
		timers[buf]:stop()
	else
		timers[buf] = vim.loop.new_timer()
	end
	timers[buf]:start(M.opts.refresh_debounce_ms, 0, vim.schedule_wrap(function()
		local cur = session.current
		if cur and cur.bufs[buf] then
			session.refresh(cur, cur.bufs[buf])
		end
	end))
end

local last_base_check = 0

function M.setup(opts)
	M.opts = vim.tbl_deep_extend("force", M.opts, opts or {})
	comments.opts.min_ratio = M.opts.anchor.min_ratio
	session.opts.context_lines = M.opts.context_lines
	session.opts.gitsigns = M.opts.gitsigns
	require("rv.render").opts.context = M.opts.export.context
	require("rv.render").opts.max_snippet_lines = M.opts.export.max_snippet_lines
	require("rv.hl").opts.max_lines = M.opts.max_ts_lines
	decor.opts.hint_pos = M.opts.hint_pos

	session.on_attach = M.opts.keymaps and buffer_keymaps or nil
	session.on_detach = M.opts.keymaps and clear_buffer_keymaps or nil

	define_highlights()
	local group = vim.api.nvim_create_augroup("rv", { clear = true })
	local function au(events, fn)
		vim.api.nvim_create_autocmd(events, { group = group, callback = fn })
	end

	au("ColorScheme", function()
		define_highlights()
		require("rv.hl").clear_cache()
	end)
	au("BufReadPost", function(ev)
		local S = session.current
		if S then
			session.reloaded(S, ev.buf)
		end
	end)
	au("FileChangedShellPost", function(ev)
		local S = session.current
		if S and S.bufs[ev.buf] then
			session.reloaded(S, ev.buf)
		end
	end)
	au("BufEnter", function(ev)
		local S = session.current
		if not S or S.loading then
			return
		end
		session.attach(S, ev.buf)
		-- Notice commits made from a terminal inside nvim without blocking navigation.
		local now = vim.loop.now()
		if now - last_base_check > 3000 then
			last_base_check = now
			session.check_base(S, true)
		end
	end)
	au({ "TextChanged", "TextChangedI" }, function(ev)
		debounced_refresh(ev.buf)
	end)
	au("BufWritePost", function(ev)
		local S = session.current
		if S and S.bufs[ev.buf] then
			session.refresh(S, S.bufs[ev.buf])
			session.check_base(S)
		end
	end)
	-- hint placement depends on window width (hint_pos = "auto")
	au({ "WinResized", "VimResized", "BufWinEnter" }, function()
		local S = session.current
		if S then
			for _, B in pairs(S.bufs) do
				decor.draw_notes(B, comments.for_file(S.comments, B.path), S.show_bodies)
			end
		end
	end)
	au("FocusGained", function()
		local S = session.current
		if S then
			session.check_base(S)
		end
	end)
	au("BufUnload", function(ev)
		local S = session.current
		if S and S.bufs[ev.buf] then
			session.detach(S, ev.buf)
			session.save(S)
		end
		if timers[ev.buf] then
			timers[ev.buf]:stop()
			timers[ev.buf]:close()
			timers[ev.buf] = nil
		end
	end)
	au("VimLeavePre", function()
		local S = session.current
		if S then
			session.sync_all(S)
			session.save(S)
		end
	end)

	vim.api.nvim_create_user_command("Rv", function(cmd)
		if #cmd.fargs == 0 then
			M.toggle()
		else
			use_base(session.parse_base(table.concat(cmd.fargs, " ")))
		end
	end, {
		nargs = "?",
		desc = "rv: toggle review session, or start/rebase it on REF (REF... = merge-base)",
		complete = function()
			return git.complete_refs()
		end,
	})
	vim.api.nvim_create_user_command("RvStatus", M.status, { desc = "rv: session status" })
	vim.api.nvim_create_user_command("RvExport", M.export, { desc = "rv: export comments" })
	vim.api.nvim_create_user_command("RvDiscard", function(cmd)
		M.discard({ force = cmd.bang })
	end, { bang = true, desc = "rv: discard comments + seen marks (! skips confirm)" })

	if M.opts.keymaps then
		local function map(mode, lhs, rhs, desc)
			vim.keymap.set(mode, lhs, rhs, { silent = true, desc = "Review: " .. desc })
		end
		map("n", "<leader>rr", M.toggle, "start / stop session")
		map("n", "<leader>rS", M.status, "session status")
		map("n", "<leader>rb", M.pick_base, "choose base")
		map("n", "<leader>rc", function() M.comment(false) end, "comment (or edit)")
		map("x", "<leader>rc", function() M.comment(true) end, "comment on range")
		map("n", "<leader>rx", M.delete_comment, "delete comment")
		map("n", "<leader>ri", M.toggle_expand, "show deleted lines (hunk)")
		map("n", "<leader>rI", M.toggle_expand_all, "show deleted lines (buffer)")
		map("n", "<leader>rh", M.toggle_bodies, "toggle comment bodies")
		map("n", "<leader>rf", M.files, "changed files")
		map("n", "<leader>rv", M.toggle_seen, "toggle file seen")
		map("n", "<leader>rl", M.list_comments, "list comments")
		map("n", "<leader>re", M.export, "export comments")
		map("n", "<leader>rD", M.discard, "discard comments")
	end
end

return M
