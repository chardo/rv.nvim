#!/usr/bin/env bash
# End-to-end test: build a sandbox repo, drive rv headless, assert export.
set -euo pipefail

RV_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BOX="$(mktemp -d)/rvbox"
mkdir -p "$BOX"
cd "$BOX"
trap 'rm -rf "$(dirname "$BOX")"' EXIT

git init -q -b main
git config user.email rv@test.local
git config user.name rv-test

# --- commit 1: base files ------------------------------------------------
cat > a.lua <<'EOF'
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
EOF
cat > b.py <<'EOF'
import os

def main():
    print("hello")
    return 0
EOF
echo "# Readme" > README.md
printf 'a\0b' > bin.dat
printf 'x\r\ny\r\n' > crlf.txt
printf 'no newline' > noeol.txt
git add -A && git commit -qm "base"

# --- commit 2: edits, rename, delete, add --------------------------------
sed -i '' 's/return a + b/return a + b + 0/' a.lua
git mv README.md docs.md
echo "more docs" >> docs.md
git rm -q b.py
cat > c.ts <<'EOF'
const x: number = 1;
export default x;
EOF
printf 'c\0d' > bin.dat
git add -A && git commit -qm "changes"

# --- worktree state: staged + unstaged + untracked ------------------------
echo "-- staged trailer" >> docs.md
git add docs.md
sed -i '' 's/return a - b/return a - b - 0/' a.lua   # unstaged
echo "untracked" > new.lua                            # untracked

# --- headless drive --------------------------------------------------------
nvim --headless --clean --cmd "set rtp+=$RV_ROOT" -l "$RV_ROOT/scripts/e2e.lua" "$BOX"
echo "E2E PASS"
