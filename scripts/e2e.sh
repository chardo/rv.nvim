#!/usr/bin/env bash
# End-to-end test: build a sandbox repo, drive rv headless, assert behavior.
set -euo pipefail

RV_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
BOX="$TMP/rvbox"
mkdir -p "$BOX"
cd "$BOX"
trap 'rm -rf "$TMP"' EXIT
export XDG_STATE_HOME="$TMP/state" # keep drafts out of the real state dir

git init -q -b main
git config user.email rv@test.local
git config user.name rv-test

# --- commit 1: base files ------------------------------------------------
cat > a.lua <<'LUA'
local M = {}

function M.add(a, b)
	return a + b
end

function M.sub(a, b)
	return a - b
end

function M.mul(a, b)
	return a * b
end

return M
LUA
echo "# Readme" > README.md
echo "*.log" > .gitignore
git add -A && git commit -qm "base"

# --- commit 2 ------------------------------------------------------------
sed -i '' 's/return a + b/return a + b + 0/' a.lua
git add -A && git commit -qm "changes"

# --- worktree state vs HEAD: staged + unstaged + deletion + untracked ----
echo "more docs" >> README.md
git add README.md                                     # staged
sed -i '' 's/return a - b/return a - b - 0/' a.lua    # unstaged change
sed -i '' '/function M.mul/,/^end/d' a.lua            # unstaged deletion
printf 'local N = 1\nreturn N\n' > new.lua            # untracked
echo "noise" > debug.log                              # ignored

nvim --headless --clean --cmd "set rtp+=$RV_ROOT" -l "$RV_ROOT/scripts/e2e.lua" "$BOX"
echo "E2E PASS"
