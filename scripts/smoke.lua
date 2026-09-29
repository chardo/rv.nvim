-- Headless unit smoke tests. Run: nvim --headless -l scripts/smoke.lua
-- Exits non-zero on any failure.

local script = debug.getinfo(1, "S").source:sub(2)
local plugin_root = vim.fn.fnamemodify(script, ":p:h:h")
vim.opt.rtp:prepend(plugin_root)

local diff = require("rv.diff")
local comments = require("rv.comments")
local render = require("rv.render")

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
-- Flatten / rows
-- ---------------------------------------------------------------------------

do
	local files = diff.parse(FIX_MODIFIED)
	local rows = diff.flatten(files)
	-- 1 file header + 1 hunk header + 8 code lines
	eq(#rows, 10, "flatten: row count")
	eq(rows[1].kind, "file-header", "flatten: first row file header")
	eq(rows[2].kind, "hunk-header", "flatten: second row hunk header")
	eq(rows[5].kind, "del", "flatten: del row position")
	eq(diff.render_line(rows[5]), "- local c = a + b", "flatten: del render text")
	eq(diff.render_line(rows[6]), "+ local c = a * b", "flatten: add render text")
	check(rows[2].text:find("@@ %-3,7 %+3,8 @@") ~= nil, "flatten: hunk header text")
end

do
	local files = diff.parse(FIX_MULTI)
	local rows = diff.flatten(files)
	local headers = 0
	for _, r in ipairs(rows) do
		if r.kind == "file-header" then
			headers = headers + 1
		end
	end
	eq(headers, 6, "flatten: one header per file")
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
	-- empty file: 0 hunks, renders as a header + "(empty file)" note
	local f = diff.synthetic_added("empty.txt", {}, false)
	eq(#f.hunks, 0, "synth: empty file has no hunks")
	eq(f.additions, 0, "synth: empty file 0 additions")
	local rows = diff.flatten({ f })
	eq(#rows, 2, "synth: empty file -> header + note")
	eq(rows[1].kind, "file-header", "synth: empty file header row")
	eq(rows[2].kind, "note", "synth: empty file note row")
	check(rows[2].text:find("empty"), "synth: empty file note text")
end

do
	-- flatten + render + commentable: synthetic added file behaves like a real one
	local f = diff.synthetic_added("u.lua", { "a = 1", "b = 2" }, false)
	local rows = diff.flatten({ f })
	-- 1 file-header + 1 hunk-header + 2 add rows
	eq(#rows, 4, "synth: flatten row count")
	eq(rows[1].kind, "file-header", "synth: flatten file-header")
	eq(rows[2].kind, "hunk-header", "synth: flatten hunk-header")
	eq(rows[3].kind, "add", "synth: flatten add row 1")
	eq(rows[4].kind, "add", "synth: flatten add row 2")
	eq(diff.render_line(rows[3]), "+ a = 1", "synth: render add line")
	check(diff.is_commentable(rows[3]), "synth: add row is commentable")

	-- resolve_span on the synthetic adds -> new side, lines 1-2
	local a = assert(diff.resolve_span(rows, 3, 4))
	eq(a.side, "new", "synth: span resolves to new side")
	eq(a.line_start, 1, "synth: span line_start")
	eq(a.line_end, 2, "synth: span line_end")
end

-- ---------------------------------------------------------------------------
-- resolve_span
-- ---------------------------------------------------------------------------

do
	local rows = diff.flatten(diff.parse(FIX_MODIFIED))
	-- rows: 1 fh, 2 hh, 3 ctx(a=1), 4 ctx(b=2), 5 del, 6 add, 7 add, 8 ctx(return), 9 ctx(end), 10 ctx(trailer)

	local a = assert(diff.resolve_span(rows, 6, 7))
	eq(a.side, "new", "span: adds resolve to new side")
	eq(a.line_start, 5, "span: add range start")
	eq(a.line_end, 6, "span: add range end")

	local d = assert(diff.resolve_span(rows, 5, 5))
	eq(d.side, "old", "span: single del resolves to old side")
	eq(d.line_start, 5, "span: del lineno")

	local mixed = assert(diff.resolve_span(rows, 5, 7))
	eq(mixed.side, "new", "span: add-majority mixed selection -> new")

	local tie = assert(diff.resolve_span(rows, 5, 6))
	eq(tie.side, "new", "span: tie -> new")

	local trimmed = assert(diff.resolve_span(rows, 1, 4))
	eq(trimmed.row_start, 3, "span: leading headers trimmed")
	eq(trimmed.side, "new", "span: context-only -> new")
	eq(trimmed.line_start, 3, "span: context new lineno start")

	local none, err = diff.resolve_span(rows, 1, 2)
	check(none == nil and err ~= nil, "span: header-only selection rejected")
end

do
	local rows = diff.flatten(diff.parse(FIX_MULTI))
	-- find a span that crosses from file1 into file2
	local file2_header
	for r, row in ipairs(rows) do
		if row.kind == "file-header" and row.file_idx == 2 then
			file2_header = r
			break
		end
	end
	local a = assert(diff.resolve_span(rows, file2_header - 3, file2_header + 2))
	eq(a.file_idx, 1, "span: cross-file selection clamps to first file")
	eq(a.clamped, true, "span: clamped flag set")
end

-- ---------------------------------------------------------------------------
-- Comments: fingerprint + remap
-- ---------------------------------------------------------------------------

local function make_session(fixture)
	local files = diff.parse(fixture)
	return {
		root = "/tmp/rv-smoke-fake-root",
		branch = "smoke",
		refspec = { revs = {}, label = "worktree vs index", touches_worktree = true },
		files = files,
		rows = diff.flatten(files),
		comments = {},
	}
end

-- silence draft persistence for in-memory tests
local real_save = comments.save
comments.save = function() end

do
	local s = make_session(FIX_MODIFIED)
	local anchor = assert(diff.resolve_span(s.rows, 6, 7))
	local c = comments.add(s, anchor, "prefer explicit names here")
	eq(c.file, "lua/mod.lua", "comment: file path")
	eq(c.side, "new", "comment: side")
	eq(#c.fingerprint, 2, "comment: fingerprint length")
	eq(c.fingerprint[1].text, "local c = a * b", "comment: fingerprint text trimmed")
	check(#c.snippet > 0, "comment: snippet captured")

	local rs, re = comments.row_range(s, c)
	eq(rs, 6, "comment: row_range start")
	eq(re, 7, "comment: row_range end")

	local at = comments.at_row(s, 6)
	eq(#at, 1, "comment: at_row finds it")

	-- Remap stage 3: unchanged diff -> ok
	comments.remap_all(s)
	eq(c.status, "ok", "remap: exact match stays ok")

	-- Remap stage 4: hunk shifted down by 10 lines (same texts) -> moved
	local shifted = FIX_MODIFIED:gsub("@@ %-3,7 %+3,8 @@", "@@ -13,7 +13,8 @@")
	s.files = diff.parse(shifted)
	s.rows = diff.flatten(s.files)
	comments.remap_all(s)
	eq(c.status, "moved", "remap: shifted hunk -> moved")
	eq(c.line_start, 15, "remap: new line_start after shift")
	eq(c.line_end, 16, "remap: new line_end after shift")

	-- Remap stage 5: anchored lines gone entirely -> orphaned
	local gutted = table.concat({
		"diff --git a/lua/mod.lua b/lua/mod.lua",
		"index 1111111..2222222 100644",
		"--- a/lua/mod.lua",
		"+++ b/lua/mod.lua",
		"@@ -3,3 +3,3 @@ local function setup()",
		" local a = 1",
		"-local b = 2",
		"+local b = 3",
		" return b",
		"",
	}, "\n")
	s.files = diff.parse(gutted)
	s.rows = diff.flatten(s.files)
	comments.remap_all(s)
	eq(c.status, "orphaned", "remap: vanished lines -> orphaned")
	check(#c.snippet > 0, "remap: orphan keeps stale snippet")

	-- Remap stage 1: file missing from diff -> orphaned
	s.files = diff.parse(FIX_NOEOL)
	s.rows = diff.flatten(s.files)
	comments.remap_all(s)
	eq(c.status, "orphaned", "remap: file gone -> orphaned")
end

-- ---------------------------------------------------------------------------
-- Persistence round-trip (real save/load against a temp state dir)
-- ---------------------------------------------------------------------------

comments.save = real_save
do
	local s = make_session(FIX_MODIFIED)
	local anchor = assert(diff.resolve_span(s.rows, 5, 5))
	local c = comments.add(s, anchor, "line one\nline two")
	local loaded = comments.load(s.root, s.branch)
	check(loaded ~= nil, "persist: draft loads")
	eq(#loaded.comments, 1, "persist: one comment round-trips")
	eq(loaded.comments[1].body, "line one\nline two", "persist: multiline body intact")
	eq(loaded.comments[1].id, c.id, "persist: id intact")
	eq(loaded.refspec.label, "worktree vs index", "persist: refspec label intact")
	comments.delete_draft(s.root, s.branch)
	check(comments.load(s.root, s.branch) == nil, "persist: draft deleted")
end

-- ---------------------------------------------------------------------------
-- Export
-- ---------------------------------------------------------------------------

comments.save = function() end
do
	local s = make_session(FIX_MODIFIED)
	local none, err = render.build(s)
	check(none == nil and err == "no comments to export", "export: refuses with zero comments")

	local a1 = assert(diff.resolve_span(s.rows, 6, 7))
	comments.add(s, a1, "multiplication looks wrong\ncheck the spec")
	local a2 = assert(diff.resolve_span(s.rows, 5, 5))
	comments.add(s, a2, "old side note")

	local md = assert(render.build(s))
	check(md:find("## Code review — smoke", 1, true) ~= nil, "export: title")
	check(md:find("· 1 file changed · 2 comments", 1, true) ~= nil, "export: stats line")
	check(md:find("### 1. lua/mod.lua:5 (old side)", 1, true) ~= nil, "export: old-side single-line ref")
	check(md:find("### 2. lua/mod.lua:5-6 (new side)", 1, true) ~= nil, "export: new-side range ref")
	check(md:find("> multiplication looks wrong\n> check the spec", 1, true) ~= nil, "export: multiline quote")
	check(md:find("```lua", 1, true) ~= nil, "export: fence language from extension")
	check(md:find("+ local c = a * b", 1, true) ~= nil, "export: snippet keeps diff markers")
end
comments.save = real_save

-- ---------------------------------------------------------------------------
io.write(("\n%d failure(s)\n"):format(failures))
os.exit(failures == 0 and 0 or 1)
