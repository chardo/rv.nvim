-- Headless unit smoke tests. Run: nvim --headless -l scripts/smoke.lua
-- Exits non-zero on any failure.

local script = debug.getinfo(1, "S").source:sub(2)
local plugin_root = vim.fn.fnamemodify(script, ":p:h:h")
vim.opt.rtp:prepend(plugin_root)

local diff = require("rv.diff")
local hunks = require("rv.hunks")
local comments = require("rv.comments")
local hl = require("rv.hl")

local failures = 0
local function check(cond, msg)
	if cond then
		io.write("ok    " .. msg .. "\n")
	else
		failures = failures + 1
		io.write("FAIL  " .. msg .. "\n")
	end
end

local function eq(got, want, msg)
	local pass = vim.deep_equal(got, want)
	if not pass then
		msg = msg .. ("  (got %s, want %s)"):format(vim.inspect(got), vim.inspect(want))
	end
	check(pass, msg)
end

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------

local FIX_MODIFIED = table.concat({
	"diff --git a/lua/mod.lua b/lua/mod.lua",
	"index 1111111..2222222 100644",
	"--- a/lua/mod.lua",
	"+++ b/lua/mod.lua",
	"@@ -3,7 +3,8 @@ local function setup()",
	" local a = 1",
	" local b = 2",
	"-local c = a + b",
	"+local c = a * b",
	"+local d = c + 1",
	" return c",
	" end",
	" -- trailer",
	"",
}, "\n")

local FIX_MULTI = table.concat({
	"diff --git a/one.py b/one.py",
	"index 1111111..2222222 100644",
	"--- a/one.py",
	"+++ b/one.py",
	"@@ -1,3 +1,3 @@",
	" import os",
	"-print('hi')",
	"+print('hello')",
	" # end",
	"@@ -10,2 +10,3 @@ def main():",
	"     pass",
	"+    return 0",
	" # eof",
	"diff --git a/two.ts b/two.ts",
	"new file mode 100644",
	"index 0000000..3333333",
	"--- /dev/null",
	"+++ b/two.ts",
	"@@ -0,0 +1,2 @@",
	"+const x = 1;",
	"+export default x;",
	"diff --git a/gone.md b/gone.md",
	"deleted file mode 100644",
	"index 4444444..0000000",
	"--- a/gone.md",
	"+++ /dev/null",
	"@@ -1,2 +0,0 @@",
	"-# Title",
	"-body",
	"diff --git a/old-name.txt b/new-name.txt",
	"similarity index 90%",
	"rename from old-name.txt",
	"rename to new-name.txt",
	"index 5555555..6666666 100644",
	"--- a/old-name.txt",
	"+++ b/new-name.txt",
	"@@ -1,2 +1,2 @@",
	" keep",
	"-old line",
	"+new line",
	"diff --git a/bin.dat b/bin.dat",
	"index 7777777..8888888 100644",
	"Binary files a/bin.dat and b/bin.dat differ",
	"diff --git a/script.sh b/script.sh",
	"old mode 100644",
	"new mode 100755",
	"",
}, "\n")

local FIX_NOEOL = table.concat({
	"diff --git a/noeol.txt b/noeol.txt",
	"index 1111111..2222222 100644",
	"--- a/noeol.txt",
	"+++ b/noeol.txt",
	"@@ -1 +1 @@",
	"-no newline",
	"\\ No newline at end of file",
	"+now with newline",
	"",
}, "\n")

local FIX_CRLF = "diff --git a/crlf.txt b/crlf.txt\n"
	.. "index 1111111..2222222 100644\n"
	.. "--- a/crlf.txt\n"
	.. "+++ b/crlf.txt\n"
	.. "@@ -1,2 +1,2 @@\n"
	.. " x\r\n"
	.. "-y\r\n"
	.. "+z\r\n"

-- ---------------------------------------------------------------------------
-- Parser
-- ---------------------------------------------------------------------------

do
	local files = diff.parse(FIX_MODIFIED)
	eq(#files, 1, "modified: one file")
	local f = files[1]
	eq(f.new_path, "lua/mod.lua", "modified: new_path")
	eq(f.status, "modified", "modified: status")
	eq(f.additions, 2, "modified: additions")
	eq(f.deletions, 1, "modified: deletions")
	eq(#f.hunks, 1, "modified: one hunk")
	local h = f.hunks[1]
	eq(h.section, "local function setup()", "modified: hunk section text")
	eq(h.lines[3].kind, "del", "modified: del line kind")
	eq(h.lines[3].old_lineno, 5, "modified: del old_lineno")
	eq(h.lines[3].new_lineno, nil, "modified: del has no new_lineno")
	eq(h.lines[4].kind, "add", "modified: add line kind")
	eq(h.lines[4].new_lineno, 5, "modified: add new_lineno")
	eq(h.lines[6].kind, "context", "modified: context kind")
	eq(h.lines[6].old_lineno, 6, "modified: context old_lineno")
	eq(h.lines[6].new_lineno, 7, "modified: context new_lineno shifted by net add")
end

do
	local files = diff.parse(FIX_MULTI)
	eq(#files, 6, "multi: six files")
	eq(files[1].status, "modified", "multi: file1 modified")
	eq(#files[1].hunks, 2, "multi: file1 has two hunks")
	eq(files[2].status, "added", "multi: new file status")
	eq(files[2].old_path, nil, "multi: new file old_path nil")
	eq(files[3].status, "deleted", "multi: deleted file status")
	eq(files[3].new_path, nil, "multi: deleted file new_path nil")
	eq(files[4].status, "renamed", "multi: renamed status")
	eq(files[4].old_path, "old-name.txt", "multi: rename from")
	eq(files[4].new_path, "new-name.txt", "multi: rename to")
	eq(files[5].status, "binary", "multi: binary status")
	eq(#files[5].hunks, 0, "multi: binary has no hunks")
	eq(files[6].status, "mode", "multi: mode-only status")
end

do
	local files = diff.parse(FIX_NOEOL)
	local h = files[1].hunks[1]
	eq(#h.lines, 2, "noeol: marker consumed, two lines")
	eq(h.lines[1].noeol, true, "noeol: flag set on preceding line")
	eq(h.lines[2].kind, "add", "noeol: following add parsed")
end

do
	local files = diff.parse(FIX_CRLF)
	local h = files[1].hunks[1]
	eq(h.lines[1].text, "x", "crlf: trailing CR stripped from context")
	eq(h.lines[2].text, "y", "crlf: trailing CR stripped from del")
end

-- ---------------------------------------------------------------------------
-- synthetic_added (untracked files)
-- ---------------------------------------------------------------------------

do
	local f = diff.synthetic_added("new/untracked.lua", { "local x = 1", "return x" }, false)
	eq(f.status, "added", "synth: status added")
	eq(f.new_path, "new/untracked.lua", "synth: new_path")
	eq(f.old_path, nil, "synth: old_path nil")
	eq(f.additions, 2, "synth: additions count")
	eq(f.deletions, 0, "synth: no deletions")
	eq(#f.hunks, 1, "synth: one hunk")
	local h = f.hunks[1]
	eq(h.old_start, 0, "synth: hunk old_start")
	eq(h.old_count, 0, "synth: hunk old_count")
	eq(h.new_start, 1, "synth: hunk new_start")
	eq(h.new_count, 2, "synth: hunk new_count")
	eq(#h.lines, 2, "synth: two diff lines")
	eq(h.lines[1].kind, "add", "synth: line1 add")
	eq(h.lines[1].new_lineno, 1, "synth: line1 new_lineno")
	eq(h.lines[1].text, "local x = 1", "synth: line1 text")
	eq(h.lines[2].new_lineno, 2, "synth: line2 new_lineno")
	eq(h.lines[2].noeol, nil, "synth: noeol false -> nil on last line")
end

do
	local f = diff.synthetic_added("noeol.txt", { "only line" }, true)
	eq(f.hunks[1].lines[1].noeol, true, "synth: noeol flag set on last line")
end


do
	local f = diff.parse(FIX_MODIFIED)[1]
	local g = vim.deepcopy(f)
	g.hunks[1].lines[1].new_lineno = 99 -- line numbers don't matter
	eq(diff.content_hash(f), diff.content_hash(g), "hash: ignores line numbers")
	g.hunks[1].lines[4].text = "local c = a / b"
	check(diff.content_hash(f) ~= diff.content_hash(g), "hash: changes with content")
	local u = diff.unified_lines(f)
	check(u[1]:find("^@@ %-3,7 %+3,8 @@") ~= nil, "unified: hunk header")
	eq(u[4], "-local c = a + b", "unified: del line")
end

-- ---------------------------------------------------------------------------
-- Live hunks
-- ---------------------------------------------------------------------------

local BASE = { "a", "b", "c", "d", "e", "f" }

do
	local h = hunks.compute(BASE, { "a", "b", "C", "d", "e", "f" })
	eq(#h, 1, "hunks: one change")
	eq({ h[1].kind, h[1].old_start, h[1].old_count, h[1].new_start, h[1].new_count },
		{ "change", 3, 1, 3, 1 }, "hunks: change coords")
	eq(h[1].attach, 3, "hunks: change deletions attach above first new line")
end

do
	local h = hunks.compute(BASE, { "a", "b", "e", "f" })
	eq({ h[1].kind, h[1].old_start, h[1].old_count, h[1].new_count }, { "delete", 3, 2, 0 }, "hunks: delete coords")
	eq(h[1].new_start, 2, "hunks: delete follows line 2")
	eq(h[1].attach, 3, "hunks: delete marker sits above line 3")
	eq(hunks.anchor_line(h[1], 4), 3, "hunks: delete anchor line")
	check(hunks.at_line(h, 3, 4) == h[1], "hunks: cursor on marker line finds the deletion")
	check(hunks.at_line(h, 2, 4) == nil, "hunks: line above the gap is not the deletion")
end

do
	local h = hunks.compute(BASE, { "a", "b", "c", "d" })
	eq(h[1].attach, 5, "hunks: EOF deletion attaches past last line")
	eq(hunks.anchor_line(h[1], 4), 4, "hunks: EOF deletion anchored to last line")
	local h0 = hunks.compute(BASE, { "c", "d", "e", "f" })
	eq({ h0[1].new_start, h0[1].attach }, { 0, 1 }, "hunks: top-of-file deletion")
end

do
	local h = hunks.compute(BASE, { "a", "x", "y", "b", "c", "d", "e", "f" })
	eq({ h[1].kind, h[1].old_count, h[1].new_start, h[1].new_count }, { "add", 0, 2, 2 }, "hunks: add coords")
	check(hunks.at_line(h, 3, 8) == h[1], "hunks: cursor inside add")
	eq(#hunks.compute({}, { "new", "file" }), 1, "hunks: new file is one add")
	eq(#hunks.compute(BASE, BASE), 0, "hunks: identical -> none")
end

-- ---------------------------------------------------------------------------
-- Snippets
-- ---------------------------------------------------------------------------

do
	local cur = { "a", "b", "e", "f" }
	local h = hunks.compute(BASE, cur)
	-- comment on the line under the deletion marker, no padding
	local s, changed = hunks.snippet(BASE, cur, h, 3, 3, 0)
	eq(s, { "-c", "-d", " e" }, "snippet: deletion above commented line included")
	check(changed, "snippet: has_changes")
	local s2 = hunks.snippet(BASE, cur, h, 1, 1, 1)
	eq(s2, { "a", "b" }, "snippet: deletion outside window excluded")
end

do
	local cur = { "a", "b", "C", "d", "e", "f" }
	local h = hunks.compute(BASE, cur)
	local s = hunks.snippet(BASE, cur, h, 3, 3, 1)
	eq(s, { " b", "-c", "+C", " d" }, "snippet: change shows old and new")
	local plain, changed = hunks.snippet(BASE, cur, h, 6, 6, 1)
	eq(plain, { "e", "f" }, "snippet: unchanged code comes back unprefixed")
	check(not changed, "snippet: unchanged -> has_changes false")
	local eof = hunks.snippet(BASE, { "a", "b", "c", "d" }, hunks.compute(BASE, { "a", "b", "c", "d" }), 4, 4, 0)
	eq(eof, { " d", "-e", "-f" }, "snippet: EOF deletion after last line")
	local capped = hunks.snippet(BASE, BASE, {}, 1, 6, 0, 3)
	eq(capped, { "a", "b", "c", "… (3 more lines)" }, "snippet: max_lines cap")
end

-- ---------------------------------------------------------------------------
-- Comment anchoring
-- ---------------------------------------------------------------------------

local FILE = {
	"local M = {}",
	"",
	"function M.add(a, b)",
	"  return a + b",
	"end",
	"",
	"return M",
}

do
	local c = comments.new("m.lua", 3, 5, FILE, "why")
	eq(c.fingerprint, { "function M.add(a, b)", "return a + b", "end" }, "anchor: fingerprint trimmed")
	eq(c.original[2], "  return a + b", "anchor: original raw")
	comments.reanchor(c, FILE)
	eq({ c.line_start, c.line_end, c.status }, { 3, 5, "ok" }, "anchor: exact in place")

	local shifted = vim.list_extend({ "-- header", "-- more" }, FILE)
	comments.reanchor(c, shifted)
	eq({ c.line_start, c.line_end, c.status }, { 5, 7, "ok" }, "anchor: shifted exact is still ok")

	local edited = vim.deepcopy(shifted)
	table.insert(edited, 6, "  assert(a)")
	c.line_start, c.line_end = 5, 7
	comments.reanchor(c, edited)
	eq({ c.line_start, c.line_end, c.status }, { 5, 8, "moved" }, "anchor: inserted line -> moved, range grows")

	local gone = { "local M = {}", "return M" }
	comments.reanchor(c, gone)
	eq(c.status, "orphaned", "anchor: vanished -> orphaned")
	check(c.line_start >= 1 and c.line_start <= 2, "anchor: orphan clamped into file")
end

do
	local store = {}
	local a = comments.new("b.lua", 10, 12, vim.fn["repeat"]({ "x" }, 20), "a")
	local b = comments.new("a.lua", 5, 5, vim.fn["repeat"]({ "x" }, 20), "b")
	local c = comments.new("b.lua", 11, 11, vim.fn["repeat"]({ "x" }, 20), "c")
	store[a.id], store[b.id], store[c.id] = a, b, c
	local sorted = comments.sorted(store)
	eq({ sorted[1].body, sorted[2].body, sorted[3].body }, { "b", "a", "c" }, "sorted: by file then line")
	eq(comments.at_line(store, "b.lua", 11)[1].body, "c", "at_line: innermost first")
	eq(#comments.for_file(store, "b.lua"), 2, "for_file")
end

-- ---------------------------------------------------------------------------
-- Highlight chunks
-- ---------------------------------------------------------------------------

do
	local ch = hl.virt_chunks("\tx = 1", { { 1, 2, "Identifier" } }, "Del", 4, 10)
	eq(ch[1], { "    ", "Del" }, "chunks: tab expanded to tabstop")
	eq(ch[2], { "x", { "Del", "Identifier" } }, "chunks: token layered over base group")
	eq(ch[#ch], { " ", "Del" }, "chunks: padded to width (9 cells + 1)")
	local runs = hl.line_runs({ "local x = 1", "return x" }, "lua")
	if runs then
		check(runs[1] and #runs[1] > 0, "runs: lua keyword highlighted")
	else
		io.write("skip  runs: no lua parser\n")
	end
end

-- ---------------------------------------------------------------------------
-- Draft store
-- ---------------------------------------------------------------------------

do
	local store = require("rv.store")
	local root, branch = "/tmp/rv-smoke-" .. vim.loop.getpid(), "feat/x"
	local c = comments.new("m.lua", 3, 5, FILE, "persist me")
	store.save(root, branch, { base = { rev = "HEAD", label = "HEAD" }, comments = { c }, seen = { ["m.lua"] = "abc" } })
	local d = store.load(root, branch)
	eq(d and d.comments[1].body, "persist me", "store: round-trip comment")
	eq(d and d.seen["m.lua"], "abc", "store: round-trip seen")
	eq(d and d.base.rev, "HEAD", "store: round-trip base")
	check(store.path(root, branch):find("/rv2/", 1, true) ~= nil, "store: lives under rv2/")
	store.save(root, branch, { base = { rev = "HEAD", label = "HEAD" }, comments = {}, seen = {} })
	d = store.load(root, branch)
	eq(d and #d.comments, 0, "store: empty comments round-trip")
	store.delete(root, branch)
	eq(store.load(root, branch), nil, "store: deleted")
end

-- ---------------------------------------------------------------------------
io.write(("\n%d failure(s)\n"):format(failures))
os.exit(failures == 0 and 0 or 1)
