# rv.nvim

Review git diffs inside Neovim, leave comments on lines or visual-mode
ranges, and export everything as one markdown blob to your clipboard —
ready to paste into a coding agent like Claude Code.

Zero dependencies. Inline (unified) diff view. Comments survive diff
refreshes, file edits, and Neovim restarts.

## Requirements

- Neovim 0.10+
- `git` in `$PATH`
- A clipboard provider for `"+` (pbcopy on macOS — already there)

## Install (lazy.nvim)

```lua
-- lua/plugins/rv.lua
return {
	{
		dir = vim.fn.expand("~/rv"),
		name = "rv",
		lazy = false,
		config = function()
			require("rv").setup({})
		end,
	},
}
```

Optional which-key group:

```lua
{ "<leader>r", group = "Review" },
```

## Usage

| Key | Action |
|---|---|
| `<leader>rr` | Open a review (pick the diff to review) |
| `<leader>rR` | Toggle between the review and your editor (resumes from draft if needed) |
| `<leader>re` | Export all comments to the clipboard as markdown |
| `<leader>rc` | List comments (jump with `<CR>`, delete with `dd`) |
| `<leader>rd` | Discard all comments for this repo + branch (confirms first) |

Or `:Rv [refspec]` directly:

| Command | Diff |
|---|---|
| `:Rv` | pick from presets |
| `:Rv --cached` | staged vs HEAD |
| `:Rv HEAD` | all uncommitted (worktree vs HEAD) |
| `:Rv A..B` / `:Rv A B` | between two revs |
| `:Rv A...B` | merge-base of A and B vs B |
| `:Rv main` | main vs worktree |

### In the review buffer

All your normal vim navigation, search, and mappings work untouched.
The buffer is read-only, so `c`/`d` are repurposed — they can't edit
anything here anyway:

| Key | Action |
|---|---|
| `c` | Comment on the current line (or edit the comment under the cursor) |
| `c` (visual) | Comment on the selected line range (`V` or `v`) |
| `dc` | Delete the comment under the cursor |
| `]c` / `[c` | Next / previous comment |
| `]f` / `[f` | Next / previous file |
| `q` | Close the review (comments are saved) |
| `g?` | Help |

File panel: `<CR>` jumps to the file in the diff, `q` closes the panel.
Filenames are shown first with the (shortened) directory dimmed after them.

The review lives in its own tabpage with pinned buffers (`winfixbuf`), so
`:bnext`/`<S-l>` can't swap the diff away. `<leader>rR` bounces you between
the review and the tab you came from — treat it as a review toggle.

In the comment editor: `<C-s>` saves, `<Esc>` (normal mode) cancels.
Saving an empty body deletes the comment.

### Workflow with a coding agent

1. Agent finishes a change → `<leader>rr`, pick "Working tree".
2. Read the diff, `V` + `c` on anything that needs attention.
3. `<leader>re` → paste into the agent.
4. Agent edits files → the review auto-refreshes on save, comments stay
   anchored. Re-anchored comments show a warning-colored sign; ones whose
   lines vanished are marked *(line may have moved)* in the export.

## Comment anchoring

Comments are keyed by file + side (new/old) + line range, plus a text
fingerprint of the anchored lines. On every refresh/resume each comment
is re-anchored:

1. exact position + text match → `ok`
2. fingerprint found elsewhere in the file's diff (≥ 60% subsequence
   match, endpoints intact) → `moved`
3. otherwise clamped to the nearest changed line → `orphaned` (export
   keeps the original snippet and flags it)

## Drafts

Comments persist to
`~/.local/state/nvim/rv/<repo>/<branch>.json` on every change — one
draft per repo + branch. `<leader>rR` restores them (re-anchored against
the current diff) even after restarting Neovim. Comments follow the
branch, not the refspec — opening a different range on the same branch
re-anchors the same comments. `<leader>rd` / `:RvDiscard` wipes them
(with confirmation) when a review cycle is done.

## Config (defaults)

```lua
require("rv").setup({
	context_lines = 3,          -- diff context
	keymaps = true,             -- register <leader>r* maps
	auto_refresh = true,        -- refresh review on BufWritePost
	refresh_debounce_ms = 300,
	export = { context = 2 },   -- snippet padding lines in the export
	anchor = { min_ratio = 0.6 },
	panel_width = 36,
	max_ts_hunk_lines = 4000,   -- skip treesitter above this per hunk
})
```

Highlight groups (all overridable): `RvFileHeader`, `RvHunkHeader`,
`RvAddPrefix`, `RvDelPrefix`, `RvCommentSign`, `RvCommentSignMoved`,
`RvCommentRange`, `RvCommentBody`.

## Known limitations (v1)

- Deleted lines get diff coloring but no treesitter tokens.
- One draft per repo + branch (the refspec is stored inside it).
- Treesitter runs per hunk, so tokens spanning hunk gaps may be slightly
  off — cosmetic only.

Untracked files are included as synthetic "added" entries when the
review touches the worktree (e.g. `:Rv`, `:Rv HEAD`). Binary and empty
untracked files get a header with a `(binary file)` / `(empty file)`
note instead of a hunk.

Roadmap: side-by-side view (the renderer is isolated behind
`diff.flatten` for exactly this), old-side treesitter, telescope backend
for the comment list.

## Development

```sh
nvim --headless -l scripts/smoke.lua   # unit tests (parser, remap, export)
./scripts/e2e.sh                       # end-to-end against a sandbox repo
```
