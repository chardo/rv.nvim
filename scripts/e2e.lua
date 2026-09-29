-- Headless e2e driver, invoked by e2e.sh with the sandbox repo as arg 1.
local box = assert(_G.arg and _G.arg[1], "usage: nvim -l e2e.lua <repo>")
vim.cmd("cd " .. vim.fn.fnameescape(box))

local failures = 0
local function check(cond, msg)
	if cond then
		io.write("ok    " .. msg .. "\n")
	else
		failures = failures + 1
		io.write("FAIL  " .. msg .. "\n")
	end
end

require("rv").setup({})
local state = require("rv.state")
local view = require("rv.view")
local ui = require("rv.ui")
local comments = require("rv.comments")
local render = require("rv.render")

-- 1. open a commit-range review -------------------------------------------
require("rv").open({ "HEAD~1..HEAD" })
local s = state.get()
check(s ~= nil, "session created for HEAD~1..HEAD")
local paths = {}
for _, f in ipairs(s and s.files or {}) do
	paths[f.new_path or f.old_path] = f.status
end
check(paths["a.lua"] == "modified", "a.lua modified in diff")
check(paths["c.ts"] == "added", "c.ts added in diff")
check(paths["b.py"] == "deleted", "b.py deleted in diff")
check(paths["bin.dat"] == "binary", "bin.dat binary in diff")
check(paths["docs.md"] ~= nil, "docs.md present in diff")
check(s and #s.rows > 10, "rows flattened")
check(s and view.is_open(s), "review UI open")
check(s and vim.api.nvim_buf_line_count(s.diff_buf) == #s.rows, "buffer lines == rows")

-- find an add row in a.lua to comment on
local target
for r, row in ipairs(s.rows) do
	if row.kind == "add" and s.files[row.file_idx].new_path == "a.lua" then
		target = r
		break
	end
end
check(target ~= nil, "found an added line in a.lua")

-- 2. comment via the real editor path + debug save --------------------------
view.comment_on_rows(target, target)
ui.__debug_save("this looks redundant\nwhy the + 0?")
check(comments.count(s) == 1, "comment added through editor")

-- visual-range comment on the rename (docs.md)
local drs, dre
for r, row in ipairs(s.rows) do
	if s.files[row.file_idx].new_path == "docs.md" and require("rv.diff").is_commentable(row) then
		drs = drs or r
		dre = r
	end
end
check(drs ~= nil, "found commentable rows in renamed docs.md")
view.comment_on_rows(drs, dre)
ui.__debug_save("range comment on renamed file")
check(comments.count(s) == 2, "range comment added")

-- 3. export -----------------------------------------------------------------
local md = assert(render.build(s))
check(md:find("## Code review — main", 1, true) ~= nil, "export title has branch")
check(md:find("HEAD~1..HEAD", 1, true) ~= nil, "export mentions refspec")
check(md:find("a.lua:", 1, true) ~= nil, "export references a.lua")
check(md:find("docs.md:", 1, true) ~= nil, "export references docs.md")
check(md:find("> this looks redundant\n> why the %+ 0%?") ~= nil, "multiline body exported")
check(md:find("```lua", 1, true) ~= nil, "lua fence present")
vim.fn.setreg("+", md)
check(vim.fn.getreg("+") == md, "clipboard register set")

-- no stray [No Name] buffers from opening the review
local function count_unnamed_listed()
	local n = 0
	for _, b in ipairs(vim.api.nvim_list_bufs()) do
		if vim.bo[b].buflisted and vim.api.nvim_buf_get_name(b) == "" then
			n = n + 1
		end
	end
	return n
end
check(count_unnamed_listed() <= 1, "no stray [No Name] buffers after open")

-- 4. close + resume (live) + toggle -------------------------------------------
view.close()
check(not view.is_open(s), "review closed")
require("rv").resume()
check(view.is_open(s), "resume reattaches live session")
check(vim.api.nvim_get_current_tabpage() == s.tab, "resume lands in review tab")
-- toggle: rR from inside the review returns to the previous tab
require("rv").resume()
check(vim.api.nvim_get_current_tabpage() ~= s.tab, "toggle returns to editor tab")
check(view.is_open(s), "review stays open after toggle away")
-- toggle again: back into the review
require("rv").resume()
check(vim.api.nvim_get_current_tabpage() == s.tab, "toggle jumps back into review")
-- winfixbuf pins the diff buffer against :bnext
local pinned = pcall(vim.cmd, "bnext")
check(not pinned or vim.api.nvim_win_get_buf(s.diff_win) == s.diff_buf,
	"diff buffer pinned against :bnext")
view.close()

-- 5. draft persistence: simulate cold resume ---------------------------------
view.destroy(s)
state.clear()
require("rv").resume()
local s2 = state.get()
check(s2 ~= nil and s2 ~= s, "cold resume rebuilds session from draft")
check(s2 and comments.count(s2) == 2, "draft comments restored")
check(s2 and s2.refspec.label == "HEAD~1..HEAD", "draft refspec restored")

-- 6. worktree diff + untracked files + remap-on-refresh ---------------------
-- wipe the draft so restored comments don't collide with the ones we add here
comments.delete_draft(s2.root, s2.branch)
for id in pairs(s2.comments) do
	s2.comments[id] = nil
end
require("rv").open({})
local s3 = state.get()
check(s3 and s3.refspec.touches_worktree, "worktree refspec")
-- a.lua (unstaged mod) + new.lua (untracked -> synthetic added)
check(s3 and #s3.files == 2, "worktree diff shows a.lua + untracked new.lua")
local s3paths = {}
for _, f in ipairs(s3 and s3.files or {}) do
	s3paths[f.new_path or f.old_path] = f.status
end
check(s3paths["a.lua"] == "modified", "a.lua modified in worktree diff")
check(s3paths["new.lua"] == "added", "new.lua shown as added (untracked)")
-- new.lua has a commentable add row
local new_lua_add
for r, row in ipairs(s3 and s3.rows or {}) do
	if row.kind == "add" and s3.files[row.file_idx].new_path == "new.lua" then
		new_lua_add = r
		break
	end
end
check(new_lua_add ~= nil, "new.lua has an add row")
-- comment on the untracked file works end-to-end
view.comment_on_rows(new_lua_add, new_lua_add)
ui.__debug_save("note on untracked file")
check(comments.count(s3) == 1, "comment added on untracked file")

-- comment on the unstaged change, then mutate the file and refresh
local t2
for r, row in ipairs(s3.rows) do
	if row.kind == "add" and s3.files[row.file_idx].new_path == "a.lua" then
		t2 = r
		break
	end
end
view.comment_on_rows(t2, t2)
ui.__debug_save("unstaged change comment")
check(comments.count(s3) == 2, "comment added on unstaged a.lua")
-- shift the hunk down by prepending lines to a.lua
local f = io.open(box .. "/a.lua", "r")
local content = f:read("*a")
f:close()
f = io.open(box .. "/a.lua", "w")
f:write("-- pad 1\n-- pad 2\n-- pad 3\n" .. content)
f:close()
require("rv").refresh()
-- untracked file survives refresh
local still_has_new = false
for _, fl in ipairs(s3.files) do
	if fl.new_path == "new.lua" then
		still_has_new = true
		break
	end
end
check(still_has_new, "untracked new.lua survives refresh")
local c3
for _, c in pairs(s3.comments) do
	if c.body == "unstaged change comment" then
		c3 = c
	end
end
check(c3 ~= nil and c3.status ~= "orphaned", "comment survives file shift (status=" .. (c3 and c3.status or "?") .. ")")

-- staged diff
require("rv").open({ "--cached" })
local s4 = state.get()
check(s4 and #s4.files == 1 and s4.files[1].new_path == "docs.md", "--cached shows staged docs.md")

-- bad ref errors cleanly
local before = state.get()
require("rv").open({ "not-a-ref-xyz" })
check(state.get() == before, "bad ref leaves session untouched")

-- 7. discard --------------------------------------------------------------
local s5 = state.get()
check(s5 ~= nil and comments.count(s5) > 0, "comments exist before discard")
require("rv").discard({ force = true })
check(comments.count(s5) == 0, "discard clears live session comments")
check(comments.load(s5.root, s5.branch) == nil, "discard deletes the draft file")

check(count_unnamed_listed() <= 1, "no stray [No Name] buffers after repeated opens")

io.write(("\n%d failure(s)\n"):format(failures))
if failures > 0 then
	os.exit(1)
end
vim.cmd("qa!")
