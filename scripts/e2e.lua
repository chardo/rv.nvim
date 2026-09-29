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

local rv = require("rv")
rv.setup({})
local session = require("rv.session")
local decor = require("rv.decor")
local ui = require("rv.ui")
local render = require("rv.render")
local hunks = require("rv.hunks")

local function marks(buf, ns)
	return vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
end
local function virt_text_of(m)
	local out = {}
	for _, line in ipairs(m[4].virt_lines or {}) do
		local s = ""
		for _, chunk in ipairs(line) do
			s = s .. chunk[1]
		end
		table.insert(out, s)
	end
	return out
end
local function find_line(buf, pat)
	for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
		if l:find(pat, 1, true) then
			return i
		end
	end
end
local function write_file(path, text)
	local f = assert(io.open(box .. "/" .. path, "w"))
	f:write(text)
	f:close()
end
local function read_file(path)
	local f = assert(io.open(box .. "/" .. path, "r"))
	local s = f:read("*a")
	f:close()
	return s
end

-- 1. no session: nothing decorated, statusline empty ------------------------
vim.cmd.edit("a.lua")
local buf = vim.api.nvim_get_current_buf()
check(rv.statusline() == "", "statusline empty without a session")
check(#marks(buf, decor.ns.hunks) == 0, "no decorations without a session")

-- 2. start: base HEAD, loaded buffer attached -------------------------------
rv.toggle()
local S = session.current
check(S ~= nil, "session started")
check(S and S.base.rev == "HEAD", "default base is HEAD")
local B = S and S.bufs[buf]
check(B ~= nil, "already-open buffer attached")
local paths = {}
for _, f in ipairs(S.files) do
	paths[require("rv.diff").display_path(f)] = f.status
end
check(paths["a.lua"] == "modified", "files: unstaged a.lua")
check(paths["README.md"] == "modified", "files: staged README.md (vs HEAD)")
check(paths["new.lua"] == "added", "files: untracked new.lua")
check(paths["debug.log"] == nil, "files: ignored file excluded")
local sl = rv.statusline()
check(sl:find("rv:HEAD", 1, true) and sl:find("[unseen]", 1, true), "statusline shows base + unseen: " .. sl)

-- 3. hunk decorations -------------------------------------------------------
local kinds = {}
for _, h in ipairs(B.hunks) do
	kinds[h.kind] = h
end
check(kinds.change ~= nil, "change hunk found")
check(kinds.delete ~= nil and kinds.delete.old_count == 3, "3-line deletion found")
local sub_line = find_line(buf, "return a - b - 0")
local nr_ok, marker = false, nil
for _, m in ipairs(marks(buf, decor.ns.hunks)) do
	if m[2] == sub_line - 1 and m[4].number_hl_group == "RvChangeNr" then
		nr_ok = true
	end
	if m[4].virt_lines then
		marker = m
	end
end
check(nr_ok, "changed line gets number-column highlight")
check(marker and virt_text_of(marker)[1]:find("3 lines deleted", 1, true), "deletion marker virtual line")

-- 4. inline expand ------------------------------------------------------------
local del_line = hunks.anchor_line(kinds.delete, vim.api.nvim_buf_line_count(buf))
vim.api.nvim_win_set_cursor(0, { del_line, 0 })
rv.toggle_expand()
local expanded
for _, m in ipairs(marks(buf, decor.ns.hunks)) do
	local vt = virt_text_of(m)
	if vt[1] and vt[1]:find("function M.mul", 1, true) then
		expanded = vt
	end
end
check(expanded and #expanded == 3, "expanded: 3 deleted base lines shown inline")
check(expanded and expanded[2]:find("^%s+return a %* b") and not expanded[2]:find("\t"), "expanded: tabs expanded")
rv.toggle_expand()
local still = false
for _, m in ipairs(marks(buf, decor.ns.hunks)) do
	if (virt_text_of(m)[1] or ""):find("function M.mul", 1, true) then
		still = true
	end
end
check(not still, "collapse hides deleted lines again")
rv.toggle_expand_all()
local n_old = 0
for _, m in ipairs(marks(buf, decor.ns.hunks)) do
	n_old = n_old + #virt_text_of(m)
end
check(n_old == 4, "expand all: change (1) + deletion (3) old lines = " .. n_old)
rv.toggle_expand_all()

-- 5. comments -----------------------------------------------------------------
vim.api.nvim_win_set_cursor(0, { sub_line, 0 })
rv.comment(false)
ui.__debug_save("why the - 0?")
check(vim.tbl_count(S.comments) == 1, "comment added via editor")
local hint = false
for _, m in ipairs(marks(buf, decor.ns.notes)) do
	local vt = m[4].virt_text
	if vt and vt[1][1]:find("why the - 0?", 1, true) then
		hint = true
	end
end
check(hint, "eol hint shows comment")
check(rv.statusline():find("✎1", 1, true), "statusline counts comments")

-- edit existing comment via <leader>rc path on same line
rv.comment(false)
ui.__debug_save("why the - 0? (edited)")
check(vim.tbl_count(S.comments) == 1, "comment edited, not duplicated")

-- comment under the deletion marker, and one on unchanged code
session.add_comment(S, B, del_line, del_line, "bring mul back")
local add_line = find_line(buf, "function M.add")
session.add_comment(S, B, add_line, add_line + 2, "unchanged range")
check(vim.tbl_count(S.comments) == 3, "three comments")

-- bodies toggle
rv.toggle_bodies()
local bodies = 0
for _, m in ipairs(marks(buf, decor.ns.notes)) do
	if m[4].virt_lines then
		bodies = bodies + 1
	end
end
check(bodies == 3, "bodies shown as virtual lines")
rv.toggle_bodies()

-- visual-mode <leader>rc through the real mapping
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.api.nvim_feedkeys(vim.keycode("Vj<leader>rc"), "x", false)
ui.__debug_save("visual range")
local vis
for _, c in pairs(S.comments) do
	if c.body == "visual range" then
		vis = c
	end
end
check(vis and vis.line_start == 1 and vis.line_end == 2, "visual <leader>rc comments on the selected range (ends on a blank line)")
check(vim.fn.mode() == "n", "back in normal mode after visual comment")
-- dd on the last line of a range shrinks it rather than sliding onto the next line
local s3 = find_line(buf, "function M.sub")
session.add_comment(S, B, s3, s3 + 1, "shrink me")
local shrink
for _, c in pairs(S.comments) do
	if c.body == "shrink me" then
		shrink = c
	end
end
vim.api.nvim_buf_set_lines(buf, s3, s3 + 1, false, {})
session.refresh(S, B)
check(shrink.line_start == s3 and shrink.line_end == s3, "deleting a range's last line shrinks the range")
local c_why
for _, c in pairs(S.comments) do
	if c.body:find("why the") then
		c_why = c
	end
end
check(c_why.status == "orphaned", "deleting a comment's only line orphans it")
vim.cmd("silent undo")
session.refresh(S, B)
check(c_why.status == "ok", "undo brings the orphaned comment back")
session.delete_comment(S, shrink.id)
session.delete_comment(S, vis.id)

-- 6. your own edits: anchors follow ------------------------------------------
vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "-- pad 1", "-- pad 2" })
session.refresh(S, B)
local c_sub
for _, c in pairs(S.comments) do
	if c.body:find("why the") then
		c_sub = c
	end
end
check(c_sub and c_sub.line_start == sub_line + 2, "comment follows buffer edit (line " .. (c_sub and c_sub.line_start or -1) .. ")")
vim.api.nvim_buf_set_lines(buf, 0, 2, false, {})
session.refresh(S, B)
check(c_sub.line_start == sub_line, "comment follows line removal")
vim.cmd("silent write")

-- 7. export -------------------------------------------------------------------
local md = assert(render.build(S))
check(md:find("Base: `HEAD`", 1, true), "export: base line")
check(md:find(("a.lua:%d\n"):format(sub_line), 1, true), "export: location of changed-line comment")
check(md:find("> why the - 0? (edited)", 1, true), "export: body quoted")
check(md:find("-function M.mul(a, b)", 1, true), "export: deleted lines in snippet")
check(md:find("+\treturn a - b - 0", 1, true), "export: added line marked")
check(md:find("*(unchanged code)*", 1, true), "export: unchanged code labeled")
check(md:find("```lua", 1, true), "export: lua fence")
rv.export()
check(vim.fn.getreg("+") ~= "", "export: clipboard set")

-- 8. agent edits the file on disk -> reload re-anchors ------------------------
write_file("a.lua", "-- agent header\n-- more header\n" .. read_file("a.lua"))
vim.cmd("checktime")
check(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "-- agent header", "buffer reloaded from disk")
check(c_sub.line_start == sub_line + 2 and c_sub.status == "ok",
	("comment re-anchored after reload (line %d, %s)"):format(c_sub.line_start, c_sub.status))
local anchor_ls = decor.get_anchor(buf, B.anchors[c_sub.id])
check(anchor_ls == sub_line + 2, "fresh anchor mark after reload")
check(#B.hunks >= 3, "hunks recomputed after reload (header add)")

-- 9. seen ---------------------------------------------------------------------
rv.toggle_seen()
check(session.is_seen(S, "a.lua"), "a.lua marked seen")
check(rv.statusline():find("[seen]", 1, true), "statusline shows [seen]")
write_file("a.lua", read_file("a.lua") .. "-- another change\n")
vim.cmd("checktime")
session.refresh_files(S)
check(not session.is_seen(S, "a.lua"), "seen resets when the file's diff changes")

-- 10. other buffers ------------------------------------------------------------
vim.cmd.edit("new.lua")
local nb = vim.api.nvim_get_current_buf()
local NB = S.bufs[nb]
check(NB and NB.is_new and #NB.hunks == 1 and NB.hunks[1].kind == "add", "untracked file: one add hunk")
vim.cmd.edit("debug.log")
check(S.bufs[vim.api.nvim_get_current_buf()] == nil, "ignored file not attached")
vim.cmd("enew")
check(S.bufs[vim.api.nvim_get_current_buf()] == nil, "scratch buffer not attached")
vim.cmd("buffer " .. buf)

-- 11. jumps ---------------------------------------------------------------------
vim.api.nvim_win_set_cursor(0, { 2, 0 })
rv.jump_hunk(1)
check(vim.fn.line(".") > 2, "]h moves to the next change")
rv.jump_hunk(-1)
check(vim.fn.line(".") == 1, "[h moves back to the header add")
rv.jump_comment(1)
local l1 = vim.fn.line(".")
check(l1 > 1, "]r moves to the first comment")
rv.jump_comment(1)
check(vim.fn.line(".") > l1, "]r moves to the next comment")
rv.jump_comment(-1)
check(vim.fn.line(".") == l1, "[r moves back")
check(vim.fn.maparg("]h", "n", false, true).buffer == 1, "]h is buffer-local on attached buffers")

-- 12. stop / restart / draft ----------------------------------------------------
rv.toggle()
check(session.current == nil, "session stopped")
check(#marks(buf, decor.ns.hunks) == 0 and #marks(buf, decor.ns.notes) == 0, "decorations cleared on stop")
check(rv.statusline() == "", "statusline empty after stop")
vim.fn.setreg("+", "")
rv.export()
check(vim.fn.getreg("+"):find("bring mul back", 1, true), "export works from the draft without a session")
rv.toggle()
S = session.current
check(S and vim.tbl_count(S.comments) == 3, "draft comments restored on restart")
check(S and S.bufs[buf] and #marks(buf, decor.ns.notes) > 0, "restored comments drawn")

-- 13. base switch -----------------------------------------------------------------
session.set_base(S, session.parse_base("HEAD~1"))
check(S.base.label == "HEAD~1", "base switched")
local B2 = S.bufs[buf]
local saw_plus0 = false
for _, h in ipairs(B2.hunks) do
	for i = h.new_start, h.new_start + h.new_count - 1 do
		if (vim.api.nvim_buf_get_lines(buf, i - 1, i, false)[1] or ""):find("a + b + 0", 1, true) then
			saw_plus0 = true
		end
	end
end
check(saw_plus0, "HEAD~1 base shows the committed change too")
local mb = session.parse_base("main...")
check(mb.merge_base and mb.rev == "main", "REF... parses as merge-base")

-- 14. discard ---------------------------------------------------------------------
rv.discard({ force = true })
check(vim.tbl_count(S.comments) == 0, "discard clears comments")
check(#marks(buf, decor.ns.notes) == 0, "discard clears comment marks")
rv.toggle()

io.write(("\n%d failure(s)\n"):format(failures))
os.exit(failures == 0 and 0 or 1)
