-- rv: review git diffs, leave comments, export markdown for coding agents.
local state = require("rv.state")

local M = {}

M.opts = {
	context_lines = 3,
	keymaps = true,
	auto_refresh = true,
	refresh_debounce_ms = 300,
	export = { context = 2 },
	anchor = { min_ratio = 0.6 },
	panel_width = 36,
	max_ts_hunk_lines = 4000,
}

local function notify(msg, level)
	vim.notify("rv: " .. msg, level or vim.log.levels.INFO)
end

local function define_highlights()
	local hl = vim.api.nvim_set_hl
	hl(0, "RvFileHeader", { link = "Title", default = true })
	hl(0, "RvHunkHeader", { link = "Directory", default = true })
	hl(0, "RvAddPrefix", { link = "diffAdded", default = true })
	hl(0, "RvDelPrefix", { link = "diffRemoved", default = true })
	hl(0, "RvCommentSign", { link = "DiagnosticInfo", default = true })
	hl(0, "RvCommentSignMoved", { link = "WarningMsg", default = true })
	hl(0, "RvCommentRange", { link = "CursorLine", default = true })
	hl(0, "RvCommentBody", { link = "Comment", default = true })
end

-- ---------------------------------------------------------------------------
-- Opening a review
-- ---------------------------------------------------------------------------

---Synthesize RvFiles for untracked worktree files so they appear in the
---review alongside the real diff. Binary files get a "binary" status;
---empty files get an "added" status with no hunks; everything else is
---one hunk covering the whole file. Returns {} for non-worktree refspecs.
---@param root string
---@param touches_worktree boolean
---@return RvFile[]
local function collect_untracked_files(root, touches_worktree)
	if not touches_worktree then
		return {}
	end
	local git = require("rv.git")
	local diff = require("rv.diff")
	local untracked = git.untracked(root)
	if #untracked == 0 then
		return {}
	end
	local files = {}
	for _, path in ipairs(untracked) do
		local lines, noeol, is_binary = git.read_worktree_file(root, path)
		if is_binary then
			table.insert(files, {
				old_path = nil,
				new_path = path,
				status = "binary",
				additions = 0,
				deletions = 0,
				hunks = {},
			})
		elseif lines == nil then
			-- read error: skip silently
		elseif #lines == 0 then
			table.insert(files, {
				old_path = nil,
				new_path = path,
				status = "added",
				additions = 0,
				deletions = 0,
				hunks = {},
			})
		else
			table.insert(files, diff.synthetic_added(path, lines, noeol))
		end
	end
	return files
end

---@param refspec RvRefspec
---@param root string
local function open_session(root, refspec)
	local git = require("rv.git")
	local diff = require("rv.diff")
	local comments = require("rv.comments")
	local view = require("rv.view")

	local text, err = git.diff(root, git.diff_argv(refspec, M.opts.context_lines))
	if text == nil then
		notify(err or "git diff failed", vim.log.levels.ERROR)
		return
	end

	-- tear down any previous session
	local old = state.get()
	if old then
		if view.is_open(old) then
			view.close()
		end
		view.destroy(old)
		state.clear()
	end

	local files = diff.parse(text)
	local untracked = collect_untracked_files(root, refspec.touches_worktree)
	if #untracked > 0 then
		vim.list_extend(files, untracked)
	end

	if #files == 0 then
		notify("no changes for `" .. refspec.label .. "`")
		return
	end

	local session = {
		root = root,
		branch = git.branch(root),
		refspec = refspec,
		files = files,
		rows = diff.flatten(files),
		comments = {},
		order = {},
	}

	-- load draft comments for this repo+branch, then re-anchor them
	local draft = comments.load(root, session.branch)
	if draft and #draft.comments > 0 then
		for _, c in ipairs(draft.comments) do
			session.comments[c.id] = c
		end
		comments.remap_all(session)
		notify(("restored %d draft comment%s"):format(#draft.comments, #draft.comments == 1 and "" or "s"))
	end

	state.set(session)
	view.open_ui(session)
	view.render(session)
end

local function repo_root()
	local git = require("rv.git")
	local dir = vim.fn.expand("%:p:h")
	if dir == "" or dir:match("^%w+://") then
		dir = vim.fn.getcwd()
	end
	local root = git.root_for(dir) or git.root_for(vim.fn.getcwd())
	if not root then
		notify("not inside a git repository", vim.log.levels.ERROR)
	end
	return root
end

---Open a review. With fargs, parse them as a refspec; without, diff the
---working tree against the index (like plain `git diff`).
---@param fargs string[]|nil
function M.open(fargs)
	local git = require("rv.git")
	local root = repo_root()
	if not root then
		return
	end
	local refspec, err = git.parse_refspec(fargs)
	if not refspec then
		notify(err, vim.log.levels.ERROR)
		return
	end
	open_session(root, refspec)
end

---Open the refspec picker, then the review.
function M.pick()
	local git = require("rv.git")
	local ui = require("rv.ui")
	local root = repo_root()
	if not root then
		return
	end

	local items = {
		{ display = "Working tree (unstaged)", value = {} },
		{ display = "Staged only", value = { "--cached" }, hint = "--cached" },
		{ display = "All uncommitted", value = { "HEAD" }, hint = "HEAD" },
		{ display = "Last commit", value = { "HEAD~1..HEAD" }, hint = "HEAD~1..HEAD" },
	}
	local base = git.default_base(root)
	if base then
		table.insert(items, {
			display = "Branch changes",
			value = { base .. "...HEAD" },
			hint = base .. "...HEAD",
		})
	end
	table.insert(items, { display = "Type a refspec…", value = "__input__" })

	ui.select_list({
		title = "rv — pick a diff",
		items = items,
		on_pick = function(value)
			if value == "__input__" then
				vim.ui.input({ prompt = "Diff refspec: " }, function(input)
					if input and input ~= "" then
						M.open(vim.split(vim.trim(input), "%s+"))
					end
				end)
			else
				M.open(value)
			end
		end,
	})
end

---Resume / toggle: from outside the review, jump to it (reattaching or
---rebuilding from a draft as needed); from inside it, jump back to the tab
---you came from.
function M.resume()
	local view = require("rv.view")
	local comments = require("rv.comments")
	local session = state.get()
	if session and view.is_open(session)
		and vim.api.nvim_get_current_tabpage() == session.tab then
		-- already looking at the review: toggle back to where we came from
		local ret = session.return_tab
		if ret and ret ~= session.tab and vim.api.nvim_tabpage_is_valid(ret) then
			vim.api.nvim_set_current_tabpage(ret)
		elseif #vim.api.nvim_list_tabpages() > 1 then
			vim.cmd("tabprevious")
		else
			notify("review is the only tab — q closes it")
		end
		return
	end
	if session then
		if view.reattach(session) ~= false then
			return
		end
	end
	local root = repo_root()
	if not root then
		return
	end
	local git = require("rv.git")
	local draft = comments.load(root, git.branch(root))
	if draft then
		open_session(root, draft.refspec)
	else
		notify("nothing to resume — start with <leader>rr or :Rv")
	end
end

---Re-run the diff for the current session and re-render, keeping comments
---anchored and the cursor in place.
function M.refresh()
	local git = require("rv.git")
	local diff = require("rv.diff")
	local comments = require("rv.comments")
	local view = require("rv.view")
	local session = state.get()
	if not session then
		return
	end
	local text = git.diff(session.root, git.diff_argv(session.refspec, M.opts.context_lines))
	if text == nil then
		return
	end
	session.files = diff.parse(text)
	local untracked = collect_untracked_files(session.root, session.refspec.touches_worktree)
	if #untracked > 0 then
		vim.list_extend(session.files, untracked)
	end
	session.rows = diff.flatten(session.files)
	comments.remap_all(session)
	if view.is_open(session) then
		local v
		vim.api.nvim_win_call(session.diff_win, function()
			v = vim.fn.winsaveview()
		end)
		view.render(session)
		vim.api.nvim_win_call(session.diff_win, function()
			v.lnum = math.min(v.lnum, math.max(1, #session.rows))
			vim.fn.winrestview(v)
		end)
	end
end

-- ---------------------------------------------------------------------------
-- Export / list
-- ---------------------------------------------------------------------------

function M.export()
	local render = require("rv.render")
	local session = state.get()
	if not session then
		notify("no active review — start with <leader>rr or resume with <leader>rR", vim.log.levels.WARN)
		return
	end
	local md, err = render.build(session)
	if not md then
		notify(err, vim.log.levels.WARN)
		return
	end
	vim.fn.setreg("+", md)
	local n = require("rv.comments").count(session)
	notify(("%d comment%s copied to clipboard as markdown"):format(n, n == 1 and "" or "s"))
end

function M.list_comments()
	local comments = require("rv.comments")
	local view = require("rv.view")
	local ui = require("rv.ui")
	local session = state.get()
	if not session then
		notify("no active review", vim.log.levels.WARN)
		return
	end
	local ids = comments.sorted_ids(session)
	if #ids == 0 then
		notify("no comments yet — press c on a diff line", vim.log.levels.WARN)
		return
	end
	local items = {}
	for _, id in ipairs(ids) do
		local c = session.comments[id]
		local loc = c.line_start == c.line_end and tostring(c.line_start)
			or ("%d-%d"):format(c.line_start, c.line_end)
		local first = vim.split(c.body, "\n", { plain = true })[1]
		local marker = c.status == "ok" and "" or (" [" .. c.status .. "]")
		table.insert(items, {
			display = ("%s:%s%s — %s"):format(c.file, loc, marker, first),
			value = id,
		})
	end
	ui.select_list({
		title = ("rv — %d comment%s"):format(#ids, #ids == 1 and "" or "s"),
		items = items,
		footer = "<CR> jump · dd delete · q close",
		on_pick = function(id)
			view.jump_to_comment(id)
		end,
		on_delete = function(id)
			comments.delete(session, id)
			view.render_comments(session)
			return true
		end,
	})
end

---Discard all comments for the current review (or this repo+branch's
---draft when no review is open). Asks for confirmation unless
---opts.force is set.
---@param opts { force: boolean }|nil
function M.discard(opts)
	local comments = require("rv.comments")
	local view = require("rv.view")
	local session = state.get()

	local root, branch, n
	if session then
		root, branch = session.root, session.branch
		n = comments.count(session)
	else
		root = repo_root()
		if not root then
			return
		end
		branch = require("rv.git").branch(root)
		local draft = comments.load(root, branch)
		n = draft and #draft.comments or 0
	end
	if n == 0 then
		notify("no comments to discard for " .. branch)
		return
	end

	if not (opts and opts.force) then
		local choice = vim.fn.confirm(
			("Discard %d comment%s for %s?"):format(n, n == 1 and "" or "s", branch),
			"&Discard\n&Cancel", 2
		)
		if choice ~= 1 then
			return
		end
	end

	comments.delete_draft(root, branch)
	if session then
		for id in pairs(session.comments) do
			session.comments[id] = nil
		end
		if view.is_open(session) then
			view.render_comments(session)
		end
	end
	notify(("discarded %d comment%s"):format(n, n == 1 and "" or "s"))
end

-- ---------------------------------------------------------------------------
-- Setup
-- ---------------------------------------------------------------------------

local refresh_generation = 0

function M.setup(opts)
	M.opts = vim.tbl_deep_extend("force", M.opts, opts or {})
	require("rv.comments").opts.min_ratio = M.opts.anchor.min_ratio
	require("rv.comments").opts.export_context = M.opts.export.context
	require("rv.view").opts.panel_width = M.opts.panel_width
	require("rv.hl").opts.max_hunk_lines = M.opts.max_ts_hunk_lines

	define_highlights()

	local group = vim.api.nvim_create_augroup("rv", { clear = true })

	vim.api.nvim_create_autocmd("ColorScheme", {
		group = group,
		callback = define_highlights,
	})

	if M.opts.auto_refresh then
		vim.api.nvim_create_autocmd("BufWritePost", {
			group = group,
			callback = function(ev)
				local session = state.get()
				if not session or not session.refspec.touches_worktree then
					return
				end
				local path = vim.api.nvim_buf_get_name(ev.buf)
				if path == "" or not vim.startswith(path, session.root .. "/") then
					return
				end
				refresh_generation = refresh_generation + 1
				local gen = refresh_generation
				vim.defer_fn(function()
					if gen == refresh_generation and state.get() == session then
						M.refresh()
					end
				end, M.opts.refresh_debounce_ms)
			end,
		})
	end

	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = group,
		callback = function()
			local session = state.get()
			if session and require("rv.comments").count(session) > 0 then
				require("rv.comments").save(session)
			end
		end,
	})

	if M.opts.keymaps then
		local kmap = function(lhs, rhs, desc)
			vim.keymap.set("n", lhs, rhs, { silent = true, desc = desc })
		end
		kmap("<leader>rr", M.pick, "Review: open (pick diff)")
		kmap("<leader>rR", M.resume, "Review: toggle / resume")
		kmap("<leader>re", M.export, "Review: export comments to clipboard")
		kmap("<leader>rc", M.list_comments, "Review: list comments")
		kmap("<leader>rd", M.discard, "Review: discard all comments")
	end
end

return M
