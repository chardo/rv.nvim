-- Review session: a base commit, the comment store, seen marks, and the
-- set of file buffers currently decorated. One session at a time.
local git = require("rv.git")
local diff = require("rv.diff")
local hunks = require("rv.hunks")
local comments = require("rv.comments")
local store = require("rv.store")
local decor = require("rv.decor")

local M = {}

M.opts = { context_lines = 3, gitsigns = true }

---@class RvBase
---@field rev string
---@field merge_base boolean|nil diff against merge-base(rev, HEAD)
---@field label string

---@class RvBuf
---@field buf integer
---@field path string repo-relative path
---@field base_lines string[] base content ({} for files new since base)
---@field is_new boolean
---@field hunks RvLiveHunk[]
---@field expanded table<string, true> hunk keys shown inline
---@field expand_all boolean
---@field runs table|false|nil treesitter runs for base_lines (lazy)
---@field anchors table<string, integer> comment id -> anchor extmark id

---@class RvSession
---@field root string
---@field branch string
---@field base RvBase
---@field sha string resolved base commit
---@field comments table<string, RvComment>
---@field seen table<string, string> path -> content hash when marked seen
---@field bufs table<integer, RvBuf>
---@field files RvFile[] changed files vs base (disk state), refreshed lazily
---@field hashes table<string, string> path -> content hash of its current diff
---@field show_bodies boolean
---@field loading boolean|nil initial file scan and buffer attachment are pending
---@field files_generation integer|nil invalidates scans started before a synchronous refresh
---@field refresh { again: boolean }|nil the in-flight background refresh

---@type RvSession|nil
M.current = nil

M.DEFAULT_BASE = { rev = "HEAD", label = "HEAD" }

local function notify(msg, level)
	vim.notify("rv: " .. msg, level or vim.log.levels.INFO)
end

local function changed()
	pcall(vim.cmd.redrawstatus)
	vim.api.nvim_exec_autocmds("User", { pattern = "RvSessionChanged", modeline = false })
end

---@param root string
---@param base RvBase
---@return string|nil sha, string|nil err
function M.resolve(root, base)
	local sha
	if base.merge_base then
		sha = git.merge_base(root, base.rev, "HEAD")
	else
		sha = git.rev_parse(root, base.rev)
	end
	if not sha then
		return nil, ("can't resolve base `%s`"):format(base.label)
	end
	return sha
end

---Parse a user-typed base: "main..." means merge-base with main.
---@param s string
---@return RvBase
function M.parse_base(s)
	s = vim.trim(s)
	local rev = s:match("^(.-)%.%.%.$")
	if rev and rev ~= "" then
		return { rev = rev, merge_base = true, label = rev .. "..." }
	end
	return { rev = s, label = s }
end

-- ---------------------------------------------------------------------------
-- Persistence
-- ---------------------------------------------------------------------------

---@param S RvSession
function M.save(S)
	store.save(S.root, S.branch, {
		base = S.base,
		comments = vim.tbl_values(S.comments),
		seen = S.seen,
	})
end

-- ---------------------------------------------------------------------------
-- Changed files (disk state) and seen marks
-- ---------------------------------------------------------------------------

---Synthesize RvFiles for untracked files (git diff never lists them).
local function untracked_files(root, paths)
	local files = {}
	for _, path in ipairs(paths) do
		local lines, noeol, is_binary = git.read_worktree_file(root, path)
		if is_binary then
			table.insert(files, { new_path = path, status = "binary", additions = 0, deletions = 0, hunks = {} })
		elseif lines and #lines == 0 then
			table.insert(files, { new_path = path, status = "added", additions = 0, deletions = 0, hunks = {} })
		elseif lines then
			table.insert(files, diff.synthetic_added(path, lines, noeol))
		end
	end
	return files
end

local function file_snapshot(root, text, paths)
	local files = diff.parse(text)
	vim.list_extend(files, untracked_files(root, paths))
	table.sort(files, function(a, b)
		return diff.display_path(a) < diff.display_path(b)
	end)
	local hashes = {}
	for _, f in ipairs(files) do
		hashes[diff.display_path(f)] = diff.content_hash(f)
	end
	return files, hashes
end

---Recompute the changed-file list vs the base commit synchronously.
---Used when an action, such as marking a file seen, needs current disk state.
---@param S RvSession
function M.refresh_files(S)
	S.files_generation = (S.files_generation or 0) + 1
	local text = git.diff(S.root, git.diff_argv(S.sha, M.opts.context_lines)) or ""
	S.files, S.hashes = file_snapshot(S.root, text, git.untracked(S.root))
end

---@param S RvSession
---@param path string
---@return RvFile|nil
function M.file_entry(S, path)
	for _, f in ipairs(S.files) do
		if diff.display_path(f) == path then
			return f
		end
	end
	return nil
end

---True when `path` was marked seen and its diff hasn't changed since.
---@param S RvSession
---@param path string
---@return boolean
function M.is_seen(S, path)
	local h = S.hashes[path]
	return h ~= nil and S.seen[path] == h
end

---@param S RvSession
---@return integer seen, integer total
function M.seen_counts(S)
	local n = 0
	for _, f in ipairs(S.files) do
		if M.is_seen(S, diff.display_path(f)) then
			n = n + 1
		end
	end
	return n, #S.files
end

---Toggle seen for a path. Returns the new state, or nil when the file
---has no changes vs the base.
---@param S RvSession
---@param path string
---@return boolean|nil
function M.toggle_seen(S, path)
	M.refresh_files(S)
	local h = S.hashes[path]
	if not h then
		return nil
	end
	if S.seen[path] == h then
		S.seen[path] = nil
	else
		S.seen[path] = h
	end
	M.save(S)
	changed()
	return S.seen[path] ~= nil
end

-- ---------------------------------------------------------------------------
-- Buffers
-- ---------------------------------------------------------------------------

---Repo-relative path for a buffer inside the session's repo, or nil.
---@param S RvSession
---@param buf integer
---@return string|nil
function M.buf_path(S, buf)
	if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
		return nil
	end
	local name = vim.api.nvim_buf_get_name(buf)
	if name == "" or name:match("^%w+://") then
		return nil
	end
	local real = vim.loop.fs_realpath(name) or vim.fs.normalize(name)
	local prefix = S.root .. "/"
	if not vim.startswith(real, prefix) then
		return nil
	end
	local rel = real:sub(#prefix + 1)
	if rel:match("^%.git/") then
		return nil
	end
	return rel
end

---Base lines for a path: its content at the base commit (following a
---rename), {} + is_new for files added since, nil to skip (ignored/binary).
---@param S RvSession
---@param path string
---@return string[]|nil, boolean
local function load_base(S, path)
	local old = path
	local entry = M.file_entry(S, path)
	if entry and entry.status == "renamed" and entry.old_path then
		old = entry.old_path
	end
	local lines = git.show(S.root, S.sha, old)
	if lines == false then
		return nil, false
	end
	if lines then
		return lines, false
	end
	-- not at base: new (tracked or untracked-but-not-ignored) vs ignored
	local res = git.run(S.root, { "ls-files", "--cached", "--others", "--exclude-standard", "--", path })
	if res.ok and vim.trim(res.stdout) ~= "" then
		return {}, true
	end
	return nil, false
end

local function buf_lines(buf)
	return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

---Read anchor marks back into comment records. Returns true if any
---comment's range or status changed.
---@param S RvSession
---@param B RvBuf
---@return boolean
function M.sync(S, B)
	if not vim.api.nvim_buf_is_valid(B.buf) then
		return false
	end
	local dirty = false
	for id, mark in pairs(B.anchors) do
		local c = S.comments[id]
		if not c then
			B.anchors[id] = nil
		else
			local ls, le, valid = decor.get_anchor(B.buf, mark)
			if valid then
				if ls ~= c.line_start or le ~= c.line_end then
					c.line_start, c.line_end = ls, le
					dirty = true
				end
				local text = comments.fingerprint(vim.api.nvim_buf_get_lines(B.buf, ls - 1, le, false))
				if c.status == "orphaned" and vim.deep_equal(text, c.fingerprint) then
					-- the mark came back (undo) with the text we last saw
					c.status = "ok"
					dirty = true
				end
				if c.status ~= "orphaned" then
					-- keep the fingerprint current so a later reload re-anchors
					-- against what was last in the buffer
					c.fingerprint = text
				end
			elseif c.status ~= "orphaned" then
				c.status = "orphaned"
				dirty = true
			end
		end
	end
	return dirty
end

---Re-anchor this buffer's comments from their records (fingerprint
---search) and lay fresh anchor marks. Used on attach and on reload.
---@param S RvSession
---@param B RvBuf
function M.reanchor(S, B)
	local lines = buf_lines(B.buf)
	for id, mark in pairs(B.anchors) do
		pcall(vim.api.nvim_buf_del_extmark, B.buf, decor.ns.anchor, mark)
		B.anchors[id] = nil
	end
	for _, c in ipairs(comments.for_file(S.comments, B.path)) do
		comments.reanchor(c, lines)
		B.anchors[c.id] = decor.set_anchor(B.buf, c)
	end
end

---Recompute hunks and redraw everything for one buffer.
---@param S RvSession
---@param B RvBuf
function M.refresh(S, B)
	if not vim.api.nvim_buf_is_valid(B.buf) then
		return
	end
	if M.sync(S, B) then
		M.save(S)
	end
	B.hunks = hunks.compute(B.base_lines, buf_lines(B.buf))
	decor.draw_hunks(B)
	decor.draw_notes(B, comments.for_file(S.comments, B.path), S.show_bodies)
end

---@param S RvSession
function M.redraw_all(S)
	for _, B in pairs(S.bufs) do
		M.refresh(S, B)
	end
end

M.on_attach = nil ---@type fun(buf: integer)|nil
M.on_detach = nil ---@type fun(buf: integer)|nil

---Decorate a buffer if it's a file in the session's repo.
---@param S RvSession
---@param buf integer
---@return RvBuf|nil
function M.attach(S, buf)
	-- Rename-aware base lookup needs the initial changed-file list.
	if S.loading then
		return nil
	end
	if S.bufs[buf] then
		return S.bufs[buf]
	end
	if not vim.api.nvim_buf_is_loaded(buf) then
		return nil
	end
	local path = M.buf_path(S, buf)
	if not path then
		return nil
	end
	local base, is_new = load_base(S, path)
	if not base then
		return nil
	end
	local B = {
		buf = buf,
		path = path,
		base_lines = base,
		is_new = is_new,
		hunks = {},
		expanded = {},
		expand_all = false,
		anchors = {},
	}
	S.bufs[buf] = B
	M.reanchor(S, B)
	M.refresh(S, B)
	if M.on_attach then
		M.on_attach(buf)
	end
	return B
end

---Remove decorations from a buffer (syncing its comments first).
---@param S RvSession
---@param buf integer
function M.detach(S, buf)
	local B = S.bufs[buf]
	if not B then
		return
	end
	M.sync(S, B)
	S.bufs[buf] = nil
	if vim.api.nvim_buf_is_valid(buf) then
		decor.clear(buf)
		if M.on_detach then
			M.on_detach(buf)
		end
	end
end

---Buffer was reloaded from disk (agent edit, :e): re-anchor, redraw.
---@param S RvSession
---@param buf integer
function M.reloaded(S, buf)
	local B = S.bufs[buf]
	if not B then
		M.attach(S, buf)
		return
	end
	M.reanchor(S, B)
	M.refresh(S, B)
	M.save(S)
end

---Reload every attached buffer's base (the base commit changed).
---@param S RvSession
local function rebase_buffers(S)
	for buf in pairs(S.bufs) do
		M.detach(S, buf)
		M.attach(S, buf)
	end
end

local function sync_gitsigns(sha)
	if not M.opts.gitsigns or not package.loaded.gitsigns then
		return
	end
	local gs = package.loaded.gitsigns
	if sha then
		pcall(gs.change_base, sha, true)
	else
		pcall(gs.reset_base, true)
	end
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

---Start a session for `root` (restoring its draft). `base` overrides the
---draft's base; the default is HEAD (all uncommitted work).
---@param root string
---@param base RvBase|nil
---@param defer_files boolean|nil leave the initial scan to check_base (used by the picker)
---@return RvSession|nil
function M.start(root, base, defer_files)
	if M.current then
		M.stop()
	end
	local branch = git.branch(root)
	local draft = store.load(root, branch)
	base = base or (draft and draft.base) or M.DEFAULT_BASE
	local sha, err = M.resolve(root, base)
	if not sha then
		notify(err, vim.log.levels.ERROR)
		return nil
	end
	local S = {
		root = root,
		branch = branch,
		base = base,
		sha = sha,
		comments = {},
		seen = draft and draft.seen or {},
		bufs = {},
		files = {},
		hashes = {},
		show_bodies = false,
		loading = defer_files or false,
	}
	for _, c in ipairs(draft and draft.comments or {}) do
		S.comments[c.id] = c
	end
	M.current = S
	if not defer_files then
		M.refresh_files(S)
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			M.attach(S, buf)
		end
	end
	sync_gitsigns(sha)
	M.save(S)
	changed()
	return S
end

---End the session: save, strip decorations. The draft stays on disk.
function M.stop()
	local S = M.current
	if not S then
		return
	end
	for buf in pairs(S.bufs) do
		M.detach(S, buf)
	end
	M.save(S)
	M.current = nil
	sync_gitsigns(nil)
	changed()
end

---Switch the base of the running session.
---@param S RvSession
---@param base RvBase
---@return boolean
function M.set_base(S, base)
	local sha, err = M.resolve(S.root, base)
	if not sha then
		notify(err, vim.log.levels.ERROR)
		return false
	end
	S.base, S.sha = base, sha
	M.refresh_files(S)
	rebase_buffers(S)
	sync_gitsigns(sha)
	M.save(S)
	changed()
	return true
end

---Refresh the base and disk file list in the background. Overlapping requests
---share one scan plus a trailing scan when another full refresh is requested.
---A failed scan keeps the last good snapshot and reports the failure.
---@param S RvSession
---@param only_if_changed boolean|nil only refresh files when the base moved
function M.check_base(S, only_if_changed)
	if M.current ~= S then
		return
	end
	if S.refresh then
		if not only_if_changed then
			S.refresh.again = true
		end
		return
	end
	local refresh = { again = false }
	S.refresh = refresh
	local base, old_sha, generation = S.base, S.sha, S.files_generation
	local function finish(err, retry)
		S.refresh = nil
		if M.current ~= S then
			return
		end
		if err then
			notify("refresh failed; keeping previous file list: " .. err, vim.log.levels.WARN)
		end
		if refresh.again or retry then
			M.check_base(S)
		end
	end
	local function accept(res)
		if M.current ~= S then
			finish()
			return false
		end
		-- A base switch or a synchronous seen/status refresh supersedes this scan.
		if S.base ~= base or S.sha ~= old_sha or S.files_generation ~= generation then
			finish(nil, true)
			return false
		end
		if not res.ok then
			finish(res.stderr:match("[^\n]+") or "git command failed")
			return false
		end
		return true
	end
	local argv = base.merge_base and { "merge-base", base.rev, "HEAD" }
		or { "rev-parse", "--verify", "--quiet", base.rev .. "^{commit}" }
	git.run_async(S.root, argv, function(resolved)
		if not accept(resolved) then
			return
		end
		local sha = vim.trim(resolved.stdout)
		if only_if_changed and sha == old_sha and not S.loading then
			finish()
			return
		end
		git.run_async(S.root, git.diff_argv(sha, M.opts.context_lines), function(patch)
			if not accept(patch) then
				return
			end
			git.run_async(S.root, { "ls-files", "--others", "--exclude-standard" }, function(untracked)
				if not accept(untracked) then
					return
				end
				-- A write/focus event during the scan may have changed disk state.
				if refresh.again then
					finish()
					return
				end
				local paths = vim.split(untracked.stdout:gsub("%s+$", ""), "\n", { plain = true, trimempty = true })
				local files, hashes = file_snapshot(S.root, patch.stdout, paths)
				S.files, S.hashes, S.sha = files, hashes, sha
				S.refresh = nil
				if S.loading then
					S.loading = false
					for _, buf in ipairs(vim.api.nvim_list_bufs()) do
						M.attach(S, buf)
					end
				elseif sha ~= old_sha then
					rebase_buffers(S)
				end
				if sha ~= old_sha then
					sync_gitsigns(sha)
				end
				changed()
			end)
		end)
	end)
end

-- ---------------------------------------------------------------------------
-- Comment mutations (keep anchors + draft in step)
-- ---------------------------------------------------------------------------

---@param S RvSession
---@param B RvBuf
---@param ls integer
---@param le integer
---@param body string
---@return RvComment
function M.add_comment(S, B, ls, le, body)
	local c = comments.new(B.path, ls, le, buf_lines(B.buf), body)
	S.comments[c.id] = c
	B.anchors[c.id] = decor.set_anchor(B.buf, c)
	M.save(S)
	M.refresh(S, B)
	changed()
	return c
end

---@param S RvSession
---@param id string
---@param body string
function M.update_comment(S, id, body)
	local c = S.comments[id]
	if not c then
		return
	end
	c.body = body
	c.updated_at = os.time()
	M.save(S)
	for _, B in pairs(S.bufs) do
		if B.path == c.file then
			M.refresh(S, B)
		end
	end
end

---@param S RvSession
---@param id string
function M.delete_comment(S, id)
	local c = S.comments[id]
	if not c then
		return
	end
	S.comments[id] = nil
	for _, B in pairs(S.bufs) do
		if B.anchors[id] then
			pcall(vim.api.nvim_buf_del_extmark, B.buf, decor.ns.anchor, B.anchors[id])
			B.anchors[id] = nil
		end
		if B.path == c.file then
			M.refresh(S, B)
		end
	end
	M.save(S)
	changed()
end

---Sync every attached buffer's anchors into the records.
---@param S RvSession
function M.sync_all(S)
	for _, B in pairs(S.bufs) do
		M.sync(S, B)
	end
end

return M
