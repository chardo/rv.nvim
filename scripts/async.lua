-- Background refresh regressions. Run: nvim --headless -u NONE -l scripts/async.lua
-- Optional: RV_TELESCOPE=<telescope.nvim> RV_PLENARY=<plenary.nvim> to test Telescope too.
local script = debug.getinfo(1, "S").source:sub(2)
vim.opt.rtp:prepend(vim.env.RV_TEST_ROOT or vim.fn.fnamemodify(script, ":p:h:h"))
if vim.env.RV_TELESCOPE then
	vim.opt.rtp:append(vim.env.RV_TELESCOPE)
	vim.opt.rtp:append(assert(vim.env.RV_PLENARY))
	require("telescope").setup({ defaults = { initial_mode = "normal" } })
end
local box = vim.fn.tempname()
vim.fn.mkdir(box, "p")
box = vim.uv.fs_realpath(box)
local git = require("rv.git")
local session = require("rv.session")
local rv = require("rv")
local diff = require("rv.diff")
local function write(path, lines)
	vim.fn.writefile(lines, box .. "/" .. path)
end
local function run(args)
	local result = git.run(box, args)
	assert(result.ok, result.stderr)
	return vim.trim(result.stdout)
end
local function check(cond, msg)
	assert(cond, msg)
	print("PASS " .. msg)
end
local function paths(S)
	return vim.tbl_map(diff.display_path, S.files)
end
local function close_picker()
	local buf = vim.api.nvim_get_current_buf()
	if vim.bo[buf].filetype == "TelescopePrompt" then
		require("telescope.actions").close(buf)
	else
		vim.api.nvim_win_close(0, true)
	end
end

run({ "init", "-q" })
run({ "config", "user.name", "rv-test" })
run({ "config", "user.email", "rv@test.local" })
run({ "config", "commit.gpgsign", "false" })
run({ "config", "core.hooksPath", "/dev/null" })
write("a.txt", { "base a" })
write("c.txt", { "base c" })
run({ "add", "." })
run({ "commit", "-qm", "base" })
local base_sha = run({ "rev-parse", "HEAD" })
write("a.txt", { "changed a" })
write("c.txt", { "changed c" })
vim.cmd.cd(box)
local S = assert(session.start(box))
local cached_files = S.files

-- Delay delivery, not execution: Git produces real snapshots, and tests release
-- each completion explicitly to place writes/base switches between scan steps.
local pending, requests = {}, {}
local run_async = git.run_async
git.run_async = function(root, argv, callback)
	requests[#requests + 1] = argv
	run_async(root, argv, function(result)
		pending[#pending + 1] = { callback = callback, result = result }
	end)
end
local function deliver()
	assert(vim.wait(3000, function() return #pending > 0 end, 5), "Git completion did not arrive")
	local completion = table.remove(pending, 1)
	completion.callback(completion.result)
end
local function drain()
	while S.refresh or #pending > 0 do
		deliver()
	end
end

-- Cached picker opening must not execute a blocking full-repository command.
local run_sync = git.run
git.run = function(root, args)
	assert(args[1] ~= "diff" and args[1] ~= "ls-files", "picker ran a blocking repository scan")
	return run_sync(root, args)
end
rv.files()
check(vim.api.nvim_win_get_config(0).relative ~= "", "picker opens before Git finishes")
check(S.files == cached_files, "cached snapshot remains available during refresh")
git.run = run_sync
close_picker()
drain()
check(#vim.api.nvim_get_autocmds({ event = "User", pattern = "RvSessionChanged" }) == 0,
	"closing the picker removes its refresh listener")

-- Refresh requests during a scan coalesce into one trailing scan. Do not publish
-- the old diff after a newer write, even briefly, or seen marks can regress.
local count = #requests
local before = S.hashes["a.txt"]
session.check_base(S)
deliver() -- base resolved; diff launched
assert(vim.wait(3000, function() return #pending > 0 end, 5)) -- old diff is captured
write("a.txt", { "newer a" })
write("new.txt", { "untracked" })
for _ = 1, 5 do session.check_base(S) end
deliver() -- old diff delivered; untracked enumeration launched
deliver() -- discard superseded scan; start trailing scan
check(S.hashes["a.txt"] == before, "superseded scan never publishes an intermediate snapshot")
drain()
check(#requests - count == 6, "overlapping requests coalesce into two scans")
check(S.hashes["a.txt"] ~= before and vim.deep_equal(paths(S), { "a.txt", "c.txt", "new.txt" }),
	"trailing scan includes tracked and untracked writes")

-- Marking seen uses a newer synchronous snapshot, not the pending scan's diff.
session.check_base(S)
deliver()
assert(vim.wait(3000, function() return #pending > 0 end, 5))
write("a.txt", { "seen content" })
check(session.toggle_seen(S, "a.txt") == true, "seen mark reads current disk content")
local seen_hash = S.hashes["a.txt"]
drain()
check(S.hashes["a.txt"] == seen_hash and session.is_seen(S, "a.txt"),
	"older background results cannot undo a newer seen snapshot")
write("a.txt", { "changed after seen" })
session.check_base(S)
drain()
check(not session.is_seen(S, "a.txt"), "background refresh invalidates seen after content changes")

-- A commit changes the resolved HEAD without changing the configured base.
run({ "add", "." })
run({ "commit", "-qm", "next" })
local next_sha = run({ "rev-parse", "HEAD" })
session.check_base(S)
drain()
check(S.sha == next_sha and #S.files == 0, "background refresh follows a moved HEAD")
count = #requests
session.check_base(S, true)
drain()
check(#requests - count == 1, "unchanged BufEnter base check avoids a repository scan")

-- Explicit base switches supersede a running scan, including switching away
-- and back to the same SHA before the old scan completes.
session.check_base(S)
deliver()
assert(vim.wait(3000, function() return #pending > 0 end, 5))
session.set_base(S, session.parse_base(base_sha))
session.set_base(S, session.parse_base("HEAD"))
session.set_base(S, session.parse_base(base_sha))
local switched_hash = S.hashes["a.txt"]
drain()
check(S.sha == base_sha and S.hashes["a.txt"] == switched_hash and #S.files == 3,
	"base switch cannot be overwritten by an older scan")

-- Failed scans keep the last good list and allow subsequent refreshes.
local notifications = {}
local notify = vim.notify
vim.notify = function(msg) notifications[#notifications + 1] = msg end
session.check_base(S)
assert(vim.wait(3000, function() return #pending > 0 end, 5))
pending[1].result = { ok = false, stderr = "test git failure" }
local good_files, good_hashes = S.files, S.hashes
deliver()
check(S.files == good_files and S.hashes == good_hashes and #notifications == 1,
	"failed refresh retains the cache and reports failure")
session.check_base(S)
drain()
check(S.refresh == nil and #S.files == 3, "refresh recovers after Git failure")
vim.notify = notify

-- Late completion after stop must not touch even the old session's snapshot.
session.set_base(S, session.parse_base("HEAD"))
session.check_base(S)
local stopped_files = S.files
session.stop()
deliver()
check(session.current == nil and S.files == stopped_files and S.refresh == nil,
	"late completion after stop cannot revive or change a session")
S = assert(session.start(box))
session.check_base(S)
local replacement = assert(session.start(box))
local replacement_files = replacement.files
deliver()
check(session.current == replacement and replacement.files == replacement_files,
	"late completion from a replaced session cannot change the new session")
session.stop()

-- First picker invocation defers the full scan and attaches renamed buffers
-- only once their old paths are available in the file list.
run({ "mv", "a.txt", "renamed.txt" })
vim.cmd.edit("renamed.txt")
local buf = vim.api.nvim_get_current_buf()
rv.setup({ gitsigns = false })
git.run = function(root, args)
	assert(args[1] ~= "diff" and args[1] ~= "ls-files", "initial picker ran a blocking repository scan")
	return run_sync(root, args)
end
rv.files()
S = session.current
git.run = run_sync
check(S.loading and S.bufs[buf] == nil, "first picker opens before initial scan and rename-aware attachment")
drain()
check(not S.loading and S.bufs[buf] and not S.bufs[buf].is_new,
	"initial refresh attaches renamed buffer against its old path")
close_picker()

-- Exercise real picker refreshes, including path identity when ordering changes.
local function items(names)
	local result = {}
	for _, name in ipairs(names) do
		result[#result + 1] = { path = name, file = diff.synthetic_added(name, { name }, false), seen = false, n_comments = 0 }
	end
	return result
end
local update, picker_buf = require("rv.picker").files(items({ "c.txt", "a.txt" }), box, function() end)
if vim.env.RV_TELESCOPE then
	local picker = require("telescope.actions.state").get_current_picker(picker_buf)
	picker:reset_prompt(".txt")
	assert(vim.wait(3000, function() return picker.manager and picker.manager:num_results() == 2 end, 5))
	local selected = picker:get_selection().value.path
	update(items({ "b.txt", "a.txt", "c.txt" }))
	assert(vim.wait(3000, function() return picker.manager:num_results() == 3 end, 5))
	check(picker:_get_prompt() == ".txt" and picker:get_selection().value.path == selected,
		"Telescope refresh preserves query and selected path")
	update(items({ "z.txt" }))
	assert(vim.wait(3000, function() return picker:get_selection() and picker:get_selection().value.path == "z.txt" end, 5))
	check(picker:_get_prompt() == ".txt", "Telescope handles removal of the selected file")
else
	vim.api.nvim_win_set_cursor(0, { 1, 0 }) -- c.txt
	update(items({ "a.txt", "b.txt", "c.txt" }))
	check(vim.api.nvim_win_get_cursor(0)[1] == 3, "fallback refresh preserves selected path")
	update(items({ "z.txt" }))
	check(vim.api.nvim_win_get_cursor(0)[1] == 1, "fallback handles removal of the selected file")
end
update(nil)
update(items({ "late.txt" }))
check(not vim.api.nvim_buf_is_valid(picker_buf), "late refresh does not reopen a closed picker")

-- Focus events and writes must take the same asynchronous path.
vim.cmd.buffer(buf)
git.run = function(root, args)
	assert(args[1] ~= "diff" and args[1] ~= "ls-files" and args[1] ~= "rev-parse",
		"focus/write event ran blocking Git")
	return run_sync(root, args)
end
vim.api.nvim_exec_autocmds("FocusGained", {})
vim.api.nvim_exec_autocmds("BufWritePost", { buffer = buf })
git.run = run_sync
drain()
check(S.refresh == nil, "focus and write refresh without blocking Git")

-- A cached nonempty picker closes when the fresh scan finds no changes.
rv.files()
local empty_picker_buf = vim.api.nvim_get_current_buf()
run({ "add", "." })
run({ "commit", "-qm", "rename" })
session.check_base(S)
drain()
check(#S.files == 0 and not vim.api.nvim_buf_is_valid(empty_picker_buf),
	"picker closes when the refreshed review has no changes")
session.stop()
git.run_async = run_async
vim.fn.delete(box, "rf")
check(vim.v.errmsg == "", "no asynchronous autocommand errors: " .. vim.v.errmsg)
print("ASYNC PASS")
vim.cmd("qa!")
