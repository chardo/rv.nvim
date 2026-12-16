# rv.nvim

Review changes **inside your normal buffers**. Browse the codebase the way
you do when editing — telescope, `gd`, `<S-l>`, whatever — while rv marks
what changed against a base commit, lets you peek at deleted code inline,
and collects comments on lines or ranges. Export everything as one
markdown blob to the clipboard, ready to paste into a coding agent.

Zero dependencies (telescope and gitsigns are used when present).

## Requirements

- Neovim 0.10+
- `git` in `$PATH`
- A clipboard provider for `"+`

## Install (lazy.nvim)

```lua
{
	"chardo/rv.nvim",
	name = "rv",
	lazy = false,
	config = function()
		require("rv").setup({})
	end,
}
```

To develop from a local checkout instead, replace the repo string with
`dir = vim.fn.expand("~/rv")`.

Statusline (lualine) — empty when no session is live:

```lua
lualine_x = {
	{
		function() return require("rv").statusline() end,
		cond = function() return require("rv").statusline() ~= "" end,
	},
	"encoding", "fileformat", "filetype",
},
```

It reads like `rv:HEAD ✎3 ✓4/9 [unseen]`: base, comment count, files
marked seen / files changed, and whether the current file is seen.

## Sessions

A review **session** is a base commit plus a comment store. While one is
live, every file buffer in the repo is decorated; stop it and everything
disappears (comments stay in the draft). `<leader>rS` shows the full
status; the statusline shows at a glance.

The base defaults to `HEAD` — all uncommitted work (staged + unstaged +
untracked). `<leader>rb` picks another: `HEAD~1`, the whole branch
(merge-base with `main`), or any ref. `:Rv main...` means merge-base with
`main`; `:Rv abc123` diffs against that commit. If the base is `HEAD` and
you commit, rv notices and re-diffs.

## Keys

| Key | Action |
|---|---|
| `<leader>rr` | Start / stop the session (base from the draft, else `HEAD`) |
| `<leader>rS` | Session status |
| `<leader>rb` | Choose the base |
| `<leader>rc` | Comment on the line, or edit the comment under the cursor |
| `<leader>rc` (visual) | Comment on the selected lines |
| `<leader>rx` | Delete the comment under the cursor |
| `<leader>ri` | Show / hide deleted lines for the change under the cursor |
| `<leader>rI` | Show / hide deleted lines for every change in the buffer |
| `<leader>rh` | Show / hide full comment bodies (default: end-of-line hints) |
| `<leader>rf` | Changed files (telescope, with diff preview; `✓` = seen) |
| `<leader>rv` | Toggle seen for this file |
| `<leader>rl` | List comments |
| `<leader>re` | Export all comments to the clipboard |
| `<leader>rD` | Discard all comments + seen marks (confirms) |
| `]h` / `[h` | Next / previous change (in session buffers) |
| `]r` / `[r` | Next / previous comment (crosses files) |

Commenting starts a session if none is running. In the comment editor:
`<C-s>` saves, `<Esc>` cancels; saving an empty body deletes the comment.

Commands: `:Rv [base]`, `:RvStatus`, `:RvExport`, `:RvDiscard[!]`.

The changed-files picker opens from the session's cached list, then refreshes
in the background without resetting your search or selected file. If it starts
a new session, the list fills after the initial scan. Returning focus to Neovim
and saving a reviewed buffer also refresh the list in the background. A failed
refresh keeps the previous list and reports the error. Marking a file seen still
checks its current changes on disk before recording the mark.

## What you see

- **Changed lines** — line numbers colored (`RvAddNr` / `RvChangeNr`).
  rv uses the number column so it doesn't fight gitsigns for the sign
  column; with `gitsigns = true` (default) rv also points gitsigns at the
  session's base so both agree.
- **Deletions** — a `╶─ 3 lines deleted ───` virtual line where code was
  removed. `<leader>ri` on it (or on a changed line) expands the original
  lines inline, with the base file's treesitter highlighting.
- **Comments** — a `✎` sign on the first commented line (`┆` down the
  rest of a range) plus an end-of-line hint pill. Colors come from
  `DiagnosticHint` so they don't blend in with gitsigns' add/change bars.
  Warning-colored signs mean rv had to re-find the code (moved) or
  couldn't (lost its line).

Diffs are computed live against the buffer (Neovim's built-in xdiff), so
unsaved edits and agent writes show up immediately.

### Commenting on deleted code

Put the comment on the line **right below the deletion marker**. Any
deletion touching a comment's range (or its export context) is included
in the exported snippet as `-` lines.

## Seen marks

`<leader>rv` marks a file seen. Like GitHub's "Viewed", the mark resets
automatically if the file's diff changes afterwards (tracked by a hash of
its changes on disk).

## Comment anchoring

Comments are file + line range + a fingerprint of the lines' text.

- While the buffer is open, an extmark tracks the range through your
  edits (and undo).
- When a file is (re)loaded — opened later, or rewritten by an agent — the
  comment is re-found: exact text at its old spot or nearest elsewhere →
  `ok`; ≥ 60% ordered match → `moved`; otherwise `orphaned` (export keeps
  the original code and flags it).

## Export

```markdown
## Code review — my-branch (abc1234) — 2026-09-29 14:02
Base: `HEAD` (abc1234) · 3 comments

### 1. lua/a.lua:8
> why the - 0?

```lua
 function M.sub(a, b)
-	return a - b
+	return a - b - 0
 end
```
```

Comments on untouched code are exported too, marked *(unchanged code)*.
Export works without a live session (from the draft).

## Drafts

`~/.local/state/nvim/rv2/<repo>/<branch>.json` — base, comments, seen
marks; saved on every change. One per repo + branch.

## Config (defaults)

```lua
require("rv").setup({
	keymaps = true,
	context_lines = 3,           -- diff context for the changed-files preview
	refresh_debounce_ms = 150,   -- re-diff after edits
	export = { context = 2, max_snippet_lines = 80 },
	anchor = { min_ratio = 0.6 },
	gitsigns = true,             -- sync gitsigns' base with the session
	max_ts_lines = 20000,        -- no treesitter for larger base files
	hint_pos = "auto",           -- comment hints: end of line when it fits,
	                             -- else pinned right (visible with 'nowrap');
	                             -- or "eol" / "right_align"
})
```

Highlight groups (all `default = true` links, override freely):
`RvAddNr`, `RvChangeNr`, `RvDeleteMarker`, `RvDeletedLine`, `RvAddedLine`,
`RvCommentSign`, `RvCommentSignMoved`, `RvCommentHint`, `RvCommentBody`,
`RvSeen`.

## Known limitations

- The cursor can't sit on deleted lines (they're virtual), so comments on
  deletions go on the line below the marker. A peek float that makes old
  lines commentable is a possible follow-up.
- A deletion at the very top of a file renders above line 1, which Neovim
  only shows once you scroll up past it (`<C-y>`).
- Line numbers must be on (`number` / `relativenumber`) for changed-line
  coloring.
- Renamed files diff against their old path when the rename is visible to
  `git diff -M`.

## Development

```sh
nvim --headless -l scripts/smoke.lua   # unit tests (hunks, anchoring, snippets, store)
nvim --headless -u NONE -l scripts/async.lua # async refresh + fallback picker regressions
./scripts/e2e.sh                       # end-to-end in a sandbox repo
```

To exercise Telescope's live picker refresh too, run `scripts/async.lua` with
`RV_TELESCOPE` and `RV_PLENARY` set to those plugins' directories. Use a temporary
`XDG_STATE_HOME` when running the Lua test scripts to keep test drafts separate.
