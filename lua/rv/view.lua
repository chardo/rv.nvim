-- The review UI: dedicated tabpage with a file panel and the diff buffer.
local diff = require("rv.diff")
local comments = require("rv.comments")
local state = require("rv.state")

local M = {}

local ns_struct = vim.api.nvim_create_namespace("rv_struct")
local ns_lines = vim.api.nvim_create_namespace("rv_lines")
local ns_comments = vim.api.nvim_create_namespace("rv_comments")

M.opts = { panel_width = 36, sign_text = "◆ " }

local function map(buf, mode, lhs, rhs, desc)
	vim.keymap.set(mode, lhs, rhs, { buffer = buf, silent = true, nowait = true, desc = desc })
end

local function write_buffer(buf, lines)
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].modified = false
end

local function notify(msg, level)
	vim.notify("rv: " .. msg, level or vim.log.levels.INFO)
end

-- ---------------------------------------------------------------------------
-- Rendering
-- ---------------------------------------------------------------------------

local function render_structure(session)
	local buf = session.diff_buf
	vim.api.nvim_buf_clear_namespace(buf, ns_struct, 0, -1)
	vim.api.nvim_buf_clear_namespace(buf, ns_lines, 0, -1)
	for r, row in ipairs(session.rows) do
		if row.kind == "file-header" then
			vim.api.nvim_buf_set_extmark(buf, ns_struct, r - 1, 0, {
				line_hl_group = "RvFileHeader",
				priority = 10,
			})
		elseif row.kind == "hunk-header" then
			vim.api.nvim_buf_set_extmark(buf, ns_struct, r - 1, 0, {
				line_hl_group = "RvHunkHeader",
				priority = 10,
			})
		elseif row.kind == "add" then
			vim.api.nvim_buf_set_extmark(buf, ns_lines, r - 1, 0, {
				line_hl_group = "DiffAdd",
				priority = 20,
			})
			vim.api.nvim_buf_set_extmark(buf, ns_lines, r - 1, 0, {
				end_col = 1,
				hl_group = "RvAddPrefix",
				priority = 30,
			})
		elseif row.kind == "del" then
			vim.api.nvim_buf_set_extmark(buf, ns_lines, r - 1, 0, {
				line_hl_group = "DiffDelete",
				priority = 20,
			})
			vim.api.nvim_buf_set_extmark(buf, ns_lines, r - 1, 0, {
				end_col = 1,
				hl_group = "RvDelPrefix",
				priority = 30,
			})
		end
	end
end

---Wrap text into chunks no wider than `width`.
local function wrap_text(text, width)
	local out = {}
	for _, para in ipairs(vim.split(text, "\n", { plain = true })) do
		if para == "" then
			table.insert(out, "")
		end
		local line = ""
		for word in para:gmatch("%S+") do
			if line == "" then
				line = word
			elseif #line + 1 + #word <= width then
				line = line .. " " .. word
			else
				table.insert(out, line)
				line = word
			end
		end
		if line ~= "" then
			table.insert(out, line)
		end
	end
	return out
end

function M.render_comments(session)
	local buf = session.diff_buf
	if not (buf and vim.api.nvim_buf_is_valid(buf)) then
		return
	end
	vim.api.nvim_buf_clear_namespace(buf, ns_comments, 0, -1)
	local width = 78
	if session.diff_win and vim.api.nvim_win_is_valid(session.diff_win) then
		width = math.max(20, vim.api.nvim_win_get_width(session.diff_win) - 10)
	end

	local ids = comments.sorted_ids(session)
	session.order = ids

	for _, id in ipairs(ids) do
		local c = session.comments[id]
		local rs, re = comments.row_range(session, c)
		if rs and re then
			local sign_hl = c.status == "ok" and "RvCommentSign" or "RvCommentSignMoved"
			vim.api.nvim_buf_set_extmark(buf, ns_comments, rs - 1, 0, {
				sign_text = M.opts.sign_text,
				sign_hl_group = sign_hl,
				priority = 40,
			})
			for r = rs, re do
				vim.api.nvim_buf_set_extmark(buf, ns_comments, r - 1, 0, {
					line_hl_group = "RvCommentRange",
					priority = 25,
				})
			end
			local virt = {}
			local body_lines = wrap_text(c.body, width)
			for i, bl in ipairs(body_lines) do
				local chunk = { { "  ▎ ", sign_hl }, { bl, "RvCommentBody" } }
				if i == #body_lines then
					local hint = c.status == "moved" and "  (moved) · c edit · dc delete"
						or "  · c edit · dc delete"
					table.insert(chunk, { hint, "NonText" })
				end
				table.insert(virt, chunk)
			end
			vim.api.nvim_buf_set_extmark(buf, ns_comments, re - 1, 0, {
				virt_lines = virt,
				virt_lines_above = false,
				priority = 40,
			})
		end
	end
end

---Shorten a directory path to fit `max` display cells: first pathshorten
---("lua/rv" -> "l/r"), then hard-truncate from the left with a leading "…".
local function shorten_dir(dir, max)
	if dir == "" or #dir <= max then
		return dir
	end
	local short = vim.fn.pathshorten(dir)
	if #short <= max then
		return short
	end
	return "…" .. short:sub(#short - max + 2)
end

local function render_panel(session)
	local buf = session.panel_buf
	if not (buf and vim.api.nvim_buf_is_valid(buf)) then
		return
	end
	local stats = diff.file_stats(session.files)
	local lines = {
		(" %s"):format(session.refspec.label),
		(" %d file%s  +%d −%d"):format(
			stats.files, stats.files == 1 and "" or "s", stats.additions, stats.deletions
		),
		"",
	}
	local status_char = {
		modified = "M", added = "A", deleted = "D", renamed = "R", binary = "B", mode = "T",
	}
	-- filename first (emphasized), dimmed directory after it
	session.panel_file_rows = {} -- panel line -> file_idx
	local dims = {} -- panel line -> dim suffix text
	for fi, f in ipairs(session.files) do
		local path = diff.display_path(f)
		local name = vim.fn.fnamemodify(path, ":t")
		local dir = vim.fn.fnamemodify(path, ":h")
		dir = dir == "." and "" or dir
		local avail = math.max(8, M.opts.panel_width - #name - 8)
		local dim = shorten_dir(dir, avail)
		if f.status == "renamed" and f.old_path ~= f.new_path then
			local was = shorten_dir(f.old_path, math.max(8, avail - #dim - 3))
			dim = dim ~= "" and (dim .. "  ← " .. was) or ("← " .. was)
		end
		table.insert(lines, (" %s  %s"):format(status_char[f.status] or "?", name))
		session.panel_file_rows[#lines] = fi
		dims[#lines] = dim
	end

	-- key legend at the bottom of the panel
	local leader = vim.g.mapleader == " " and "␣" or (vim.g.mapleader or "\\")
	local legend_start = #lines + 1
	local legend = {
		"",
		" ── keys ──────────────",
		" c       comment line",
		" " .. leader .. "re     export",
		" " .. leader .. "rc     list comments",
		" " .. leader .. "rd     discard comments",
		" " .. leader .. "rR     toggle review",
		" q       close · g? help",
	}
	vim.list_extend(lines, legend)
	write_buffer(buf, lines)

	vim.api.nvim_buf_clear_namespace(buf, ns_struct, 0, -1)
	vim.api.nvim_buf_set_extmark(buf, ns_struct, 0, 0, { line_hl_group = "RvFileHeader", priority = 10 })
	local status_hl = {
		M = "diffChanged", A = "diffAdded", D = "diffRemoved", R = "Directory", B = "NonText", T = "NonText",
	}
	for lnum, fi in pairs(session.panel_file_rows) do
		local ch = status_char[session.files[fi].status] or "?"
		vim.api.nvim_buf_set_extmark(buf, ns_struct, lnum - 1, 1, {
			end_col = 2,
			hl_group = status_hl[ch] or "Normal",
			priority = 20,
		})
		if dims[lnum] and dims[lnum] ~= "" then
			vim.api.nvim_buf_set_extmark(buf, ns_struct, lnum - 1, 0, {
				virt_text = { { dims[lnum], "NonText" } },
				virt_text_pos = "eol",
			})
		end
	end
	for lnum = legend_start, #lines do
		vim.api.nvim_buf_set_extmark(buf, ns_struct, lnum - 1, 0, {
			line_hl_group = "NonText",
			priority = 10,
		})
	end
end

---Full render pipeline: rows -> buffer text -> highlight layers -> comments.
function M.render(session)
	local lines = {}
	for _, row in ipairs(session.rows) do
		table.insert(lines, diff.render_line(row))
	end
	write_buffer(session.diff_buf, lines)
	render_structure(session)
	pcall(function()
		require("rv.hl").apply(session.diff_buf, session)
	end)
	M.render_comments(session)
	render_panel(session)
end

-- ---------------------------------------------------------------------------
-- Commenting
-- ---------------------------------------------------------------------------

local function edit_comment(session, existing, anchor)
	local ui = require("rv.ui")
	local title
	if existing then
		local loc = existing.line_start == existing.line_end and tostring(existing.line_start)
			or ("%d-%d"):format(existing.line_start, existing.line_end)
		title = ("%s:%s (%s side)"):format(existing.file, loc, existing.side)
	else
		local file = session.files[anchor.file_idx]
		local loc = anchor.line_start == anchor.line_end and tostring(anchor.line_start)
			or ("%d-%d"):format(anchor.line_start, anchor.line_end)
		title = ("%s:%s (%s side)"):format(diff.display_path(file), loc, anchor.side)
	end
	ui.comment_editor({
		title = title,
		initial = existing and existing.body or "",
	}, function(body)
		if body == "" then
			if existing then
				comments.delete(session, existing.id)
				notify("comment deleted (empty body)")
				M.render_comments(session)
			end
			return
		end
		if existing then
			comments.update(session, existing.id, body)
		else
			comments.add(session, anchor, body)
		end
		M.render_comments(session)
	end)
end

---Comment on a buffer-row span (from normal or visual mode).
---@param rs integer
---@param re integer
function M.comment_on_rows(rs, re)
	local session = state.get()
	if not session then
		return
	end
	-- editing an existing comment? (single-row invocation on a commented line)
	if rs == re then
		local existing = comments.at_row(session, rs)[1]
		if existing then
			edit_comment(session, existing, nil)
			return
		end
	end
	local anchor, err = diff.resolve_span(session.rows, rs, re)
	if not anchor then
		notify(err or "cannot comment here", vim.log.levels.WARN)
		return
	end
	if anchor.clamped then
		local file = session.files[anchor.file_idx]
		notify("selection clamped to " .. diff.display_path(file), vim.log.levels.WARN)
	end
	edit_comment(session, nil, anchor)
end

function M.comment_at_cursor()
	local row = vim.api.nvim_win_get_cursor(0)[1]
	M.comment_on_rows(row, row)
end

function M.delete_at_cursor()
	local session = state.get()
	if not session then
		return
	end
	local row = vim.api.nvim_win_get_cursor(0)[1]
	local hit = comments.at_row(session, row)[1]
	if not hit then
		notify("no comment on this line", vim.log.levels.WARN)
		return
	end
	comments.delete(session, hit.id)
	notify("comment deleted")
	M.render_comments(session)
end

-- ---------------------------------------------------------------------------
-- Navigation
-- ---------------------------------------------------------------------------

---Jump to next/prev item from a sorted list of buffer rows. Wraps.
local function jump_rows(rows, delta, what)
	if #rows == 0 then
		notify("no " .. what, vim.log.levels.WARN)
		return
	end
	local cur = vim.api.nvim_win_get_cursor(0)[1]
	local target
	if delta > 0 then
		for _, r in ipairs(rows) do
			if r > cur then
				target = r
				break
			end
		end
		if not target then
			target = rows[1]
			notify("wrapped to first " .. what:gsub("s$", ""))
		end
	else
		for i = #rows, 1, -1 do
			if rows[i] < cur then
				target = rows[i]
				break
			end
		end
		if not target then
			target = rows[#rows]
			notify("wrapped to last " .. what:gsub("s$", ""))
		end
	end
	vim.api.nvim_win_set_cursor(0, { target, 0 })
	vim.cmd("normal! zz")
end

function M.jump_comment(delta)
	local session = state.get()
	if not session then
		return
	end
	local _, row_by_id = comments.sorted_ids(session)
	local rows = vim.tbl_values(row_by_id)
	table.sort(rows)
	jump_rows(rows, delta, "comments")
end

function M.jump_file(delta)
	local session = state.get()
	if not session then
		return
	end
	local rows = {}
	for r, row in ipairs(session.rows) do
		if row.kind == "file-header" then
			table.insert(rows, r)
		end
	end
	jump_rows(rows, delta, "files")
end

---@param file_idx integer
function M.jump_to_file(file_idx)
	local session = state.get()
	if not session then
		return
	end
	for r, row in ipairs(session.rows) do
		if row.kind == "file-header" and row.file_idx == file_idx then
			if session.diff_win and vim.api.nvim_win_is_valid(session.diff_win) then
				vim.api.nvim_set_current_win(session.diff_win)
				vim.api.nvim_win_set_cursor(session.diff_win, { r, 0 })
				vim.cmd("normal! zt")
			end
			return
		end
	end
end

---@param id string
function M.jump_to_comment(id)
	local session = state.get()
	if not session then
		return
	end
	local c = session.comments[id]
	if not c then
		return
	end
	local rs = comments.row_range(session, c)
	if rs and session.diff_win and vim.api.nvim_win_is_valid(session.diff_win) then
		vim.api.nvim_set_current_win(session.diff_win)
		vim.api.nvim_win_set_cursor(session.diff_win, { rs, 0 })
		vim.cmd("normal! zz")
	end
end

-- ---------------------------------------------------------------------------
-- Keymaps
-- ---------------------------------------------------------------------------

local HELP = {
	"rv — review keys (buffer-local)",
	"",
	"  c        comment on line (or edit existing)",
	"  c (V)    comment on visual selection",
	"  dc       delete comment on line",
	"  ]c / [c  next / prev comment",
	"  ]f / [f  next / prev file",
	"  q        close review (comments are saved)",
	"  g?       this help",
	"",
	"  <leader>re  export comments to clipboard",
	"  <leader>rc  list comments",
	"  <leader>rd  discard all comments",
	"  <leader>rR  toggle between review and editor",
	"",
	"Everything else is stock vim — search, marks,",
	"motions, and your own maps all work as usual.",
}

local function setup_diff_keymaps(buf)
	map(buf, "n", "c", M.comment_at_cursor, "rv: comment on line")
	vim.keymap.set("x", "c", function()
		local mode = vim.fn.mode()
		if mode == "\22" then
			vim.schedule(function()
				notify("use V or v for comment ranges (not ctrl-v)", vim.log.levels.WARN)
			end)
			return "<Esc>"
		end
		local a, b = vim.fn.getpos("v")[2], vim.fn.getpos(".")[2]
		vim.schedule(function()
			M.comment_on_rows(math.min(a, b), math.max(a, b))
		end)
		return "<Esc>"
	end, { buffer = buf, silent = true, nowait = true, expr = true, desc = "rv: comment on selection" })
	map(buf, "n", "dc", M.delete_at_cursor, "rv: delete comment")
	map(buf, "n", "]c", function() M.jump_comment(1) end, "rv: next comment")
	map(buf, "n", "[c", function() M.jump_comment(-1) end, "rv: prev comment")
	map(buf, "n", "]f", function() M.jump_file(1) end, "rv: next file")
	map(buf, "n", "[f", function() M.jump_file(-1) end, "rv: prev file")
	map(buf, "n", "q", M.close, "rv: close review")
	map(buf, "n", "g?", function()
		require("rv.ui").help(HELP)
	end, "rv: help")
end

local function setup_panel_keymaps(buf)
	map(buf, "n", "<CR>", function()
		local session = state.get()
		if not session then
			return
		end
		local lnum = vim.api.nvim_win_get_cursor(0)[1]
		local fi = session.panel_file_rows and session.panel_file_rows[lnum]
		if fi then
			M.jump_to_file(fi)
		end
	end, "rv: open file in diff")
	map(buf, "n", "q", function()
		local session = state.get()
		if session and session.panel_win and vim.api.nvim_win_is_valid(session.panel_win) then
			vim.api.nvim_win_close(session.panel_win, false)
			session.panel_win = nil
		end
	end, "rv: close panel")
	map(buf, "n", "g?", function()
		require("rv.ui").help(HELP)
	end, "rv: help")
end

-- ---------------------------------------------------------------------------
-- Window / lifecycle
-- ---------------------------------------------------------------------------

local function configure_diff_window(win)
	local o = vim.wo[win]
	o.number = true
	o.relativenumber = false
	o.signcolumn = "yes:1"
	o.foldcolumn = "0"
	o.cursorline = true
	o.wrap = false
	o.scrolloff = 3
	o.list = false
	o.spell = false
	-- pin the buffer: :bnext & friends can't swap the diff out of this window
	pcall(function()
		o.winfixbuf = true
	end)
end

local function configure_panel_window(win)
	local o = vim.wo[win]
	o.number = false
	o.relativenumber = false
	o.signcolumn = "no"
	o.cursorline = true
	o.wrap = false
	o.winfixwidth = true
	o.spell = false
	pcall(function()
		o.winfixbuf = true
	end)
end

---Create buffers + tabpage for a fresh session.
---@param session RvSession
function M.open_ui(session)
	-- diff buffer
	local dbuf = vim.api.nvim_create_buf(false, true)
	vim.bo[dbuf].buftype = "nofile"
	vim.bo[dbuf].bufhidden = "hide"
	vim.bo[dbuf].swapfile = false
	vim.bo[dbuf].filetype = "rv"
	vim.api.nvim_buf_set_name(dbuf, ("rv://%s/%s"):format(session.branch, session.refspec.label))
	session.diff_buf = dbuf
	setup_diff_keymaps(dbuf)

	-- panel buffer
	local pbuf = vim.api.nvim_create_buf(false, true)
	vim.bo[pbuf].buftype = "nofile"
	vim.bo[pbuf].bufhidden = "hide"
	vim.bo[pbuf].swapfile = false
	vim.bo[pbuf].filetype = "rv-panel"
	vim.api.nvim_buf_set_name(pbuf, "rv://files")
	session.panel_buf = pbuf
	setup_panel_keymaps(pbuf)

	M.attach(session)
end

---Open (or re-open) the tabpage showing the session's buffers.
---@param session RvSession
function M.attach(session)
	session.return_tab = vim.api.nvim_get_current_tabpage()
	vim.cmd("tabnew")
	session.tab = vim.api.nvim_get_current_tabpage()

	-- tabnew spawns an empty [No Name] buffer; drop it once the diff
	-- buffer replaces it so it doesn't linger in the buffer list
	local tabnew_buf = vim.api.nvim_get_current_buf()
	local dwin = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(dwin, session.diff_buf)
	if tabnew_buf ~= session.diff_buf
		and vim.api.nvim_buf_is_valid(tabnew_buf)
		and vim.api.nvim_buf_get_name(tabnew_buf) == ""
		and not vim.bo[tabnew_buf].modified then
		pcall(vim.api.nvim_buf_delete, tabnew_buf, {})
	end
	configure_diff_window(dwin)
	session.diff_win = dwin

	vim.cmd(("topleft %dvsplit"):format(M.opts.panel_width))
	local pwin = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(pwin, session.panel_buf)
	configure_panel_window(pwin)
	session.panel_win = pwin

	vim.api.nvim_set_current_win(dwin)
	if session.saved_view then
		vim.fn.winrestview(session.saved_view)
	end
end

function M.close()
	local session = state.get()
	if not session then
		return
	end
	if session.diff_win and vim.api.nvim_win_is_valid(session.diff_win) then
		vim.api.nvim_win_call(session.diff_win, function()
			session.saved_view = vim.fn.winsaveview()
		end)
	end
	if session.tab and vim.api.nvim_tabpage_is_valid(session.tab) then
		if #vim.api.nvim_list_tabpages() > 1 then
			vim.api.nvim_set_current_tabpage(session.tab)
			vim.cmd("tabclose")
		else
			-- last tab: replace windows with an empty buffer
			if session.panel_win and vim.api.nvim_win_is_valid(session.panel_win) then
				vim.api.nvim_win_close(session.panel_win, false)
			end
			if session.diff_win and vim.api.nvim_win_is_valid(session.diff_win) then
				vim.api.nvim_set_current_win(session.diff_win)
				pcall(function()
					vim.wo[session.diff_win].winfixbuf = false
				end)
				vim.cmd("enew")
			end
		end
	end
	session.tab, session.diff_win, session.panel_win = nil, nil, nil
	local n = comments.count(session)
	if n > 0 then
		notify(("closed — %d comment%s saved (resume: <leader>rR, export: <leader>re)")
			:format(n, n == 1 and "" or "s"))
	end
end

---True when the session's UI is currently visible.
---@param session RvSession
function M.is_open(session)
	return session.tab ~= nil
		and vim.api.nvim_tabpage_is_valid(session.tab)
		and session.diff_win ~= nil
		and vim.api.nvim_win_is_valid(session.diff_win)
end

---Resume: re-open the tab on the surviving buffers.
---@param session RvSession
function M.reattach(session)
	if M.is_open(session) then
		local cur = vim.api.nvim_get_current_tabpage()
		if cur ~= session.tab then
			session.return_tab = cur
		end
		vim.api.nvim_set_current_tabpage(session.tab)
		vim.api.nvim_set_current_win(session.diff_win)
		return
	end
	if not (session.diff_buf and vim.api.nvim_buf_is_valid(session.diff_buf)) then
		return false
	end
	M.attach(session)
	return true
end

---Destroy a session's buffers entirely (before starting a new one).
---@param session RvSession
function M.destroy(session)
	for _, buf in ipairs({ session.diff_buf, session.panel_buf }) do
		if buf and vim.api.nvim_buf_is_valid(buf) then
			pcall(vim.api.nvim_buf_delete, buf, { force = true })
		end
	end
end

return M
