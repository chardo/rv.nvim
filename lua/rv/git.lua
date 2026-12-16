-- Git plumbing: run git, resolve repo facts, parse refspec arguments.
local M = {}

---@class RvGitResult
---@field ok boolean
---@field code integer
---@field stdout string
---@field stderr string

---@param root string|nil cwd for the command (nil = current cwd)
---@param argv string[] git arguments (without leading "git")
---@return RvGitResult
function M.run(root, argv)
	local cmd = { "git" }
	vim.list_extend(cmd, argv)
	local ok, proc = pcall(vim.system, cmd, {
		cwd = root,
		text = true,
		env = { LC_ALL = "C", GIT_OPTIONAL_LOCKS = "0" },
	})
	if not ok then
		return { ok = false, code = -1, stdout = "", stderr = tostring(proc) }
	end
	local res = proc:wait()
	return {
		ok = res.code == 0,
		code = res.code,
		stdout = res.stdout or "",
		stderr = res.stderr or "",
	}
end

---Run git without blocking Neovim. The callback runs on the main loop.
---@param root string|nil
---@param argv string[]
---@param callback fun(result: RvGitResult)
function M.run_async(root, argv, callback)
	local cmd = { "git" }
	vim.list_extend(cmd, argv)
	local done = vim.schedule_wrap(function(res)
		callback({
			ok = res.code == 0,
			code = res.code,
			stdout = res.stdout or "",
			stderr = res.stderr or "",
		})
	end)
	local ok, err = pcall(vim.system, cmd, {
		cwd = root,
		text = true,
		env = { LC_ALL = "C", GIT_OPTIONAL_LOCKS = "0" },
	}, done)
	if not ok then
		done({ code = -1, stderr = tostring(err) })
	end
end

local function trimmed(res)
	return (res.stdout:gsub("%s+$", ""))
end

---Repo root for a directory (or cwd when nil). nil when not in a repo.
---@param dir string|nil
---@return string|nil
function M.root_for(dir)
	local res = M.run(dir, { "rev-parse", "--show-toplevel" })
	if not res.ok then
		return nil
	end
	return trimmed(res)
end

---Current branch name, or "DETACHED-<shortsha>" when detached.
---@param root string
---@return string
function M.branch(root)
	local res = M.run(root, { "branch", "--show-current" })
	local name = res.ok and trimmed(res) or ""
	if name ~= "" then
		return name
	end
	return "DETACHED-" .. M.short_sha(root)
end

---@param root string
---@return string
function M.short_sha(root)
	local res = M.run(root, { "rev-parse", "--short", "HEAD" })
	return res.ok and trimmed(res) or "no-head"
end

---Best-effort default base ref: origin/HEAD target, else local main/master.
---@param root string
---@return string|nil
function M.default_base(root)
	local res = M.run(root, { "symbolic-ref", "--short", "refs/remotes/origin/HEAD" })
	if res.ok then
		return trimmed(res) -- e.g. "origin/main"
	end
	for _, cand in ipairs({ "main", "master" }) do
		if M.run(root, { "rev-parse", "--verify", "--quiet", "refs/heads/" .. cand }).ok then
			return cand
		end
	end
	return nil
end

---Full argv for diffing the worktree against base commit `sha`.
---@param sha string
---@param context_lines integer
---@param paths string[]|nil limit to these repo-relative paths
---@return string[]
function M.diff_argv(sha, context_lines, paths)
	local argv = {
		"diff",
		"--no-color",
		"--no-ext-diff",
		"--no-textconv",
		"-M",
		"--src-prefix=a/",
		"--dst-prefix=b/",
		"--unified=" .. tostring(context_lines),
		sha,
		"--",
	}
	vim.list_extend(argv, paths or {})
	return argv
end

---Run the diff. Returns diff text ("" when no changes) or nil, err.
---@param root string
---@param argv string[]
---@return string|nil, string|nil
function M.diff(root, argv)
	local res = M.run(root, argv)
	if not res.ok then
		local first = res.stderr:match("^[^\n]*") or "git diff failed"
		return nil, first
	end
	return res.stdout
end

---Untracked file paths (repo-relative).
---@param root string
---@return string[]
function M.untracked(root)
	local res = M.run(root, { "ls-files", "--others", "--exclude-standard" })
	if not res.ok or res.stdout == "" then
		return {}
	end
	return vim.split(trimmed(res), "\n", { plain = true })
end

---Read a worktree file for synthetic diffing (e.g. untracked files).
---Returns lines (no trailing newline markers), noeol (file has no final
---newline), is_binary. `lines` is nil for binary files or read errors;
---`is_binary` distinguishes the two.
---@param root string
---@param path string repo-relative path
---@return string[]|nil lines, boolean noeol, boolean is_binary
function M.read_worktree_file(root, path)
	local full = root .. "/" .. path
	local fd = io.open(full, "rb")
	if not fd then
		return nil, false, false
	end
	local raw = fd:read("*a")
	fd:close()
	if raw:find("\0", 1, true) then
		return nil, false, true
	end
	local noeol = #raw > 0 and not raw:match("\n$")
	local lines = vim.split(raw, "\n", { plain = true })
	-- raw ending in "\n" yields a trailing "" element; drop it.
	if #lines > 0 and lines[#lines] == "" and not noeol then
		table.remove(lines)
	end
	return lines, noeol, false
end

---Resolve a rev to a full commit sha, or nil.
---@param root string
---@param rev string
---@return string|nil
function M.rev_parse(root, rev)
	local res = M.run(root, { "rev-parse", "--verify", "--quiet", rev .. "^{commit}" })
	if not res.ok then
		return nil
	end
	return trimmed(res)
end

---Merge-base of two revs, or nil.
---@param root string
---@param a string
---@param b string
---@return string|nil
function M.merge_base(root, a, b)
	local res = M.run(root, { "merge-base", a, b })
	if not res.ok then
		return nil
	end
	return trimmed(res)
end

---Content of `path` at commit `sha` as lines (CRs stripped, like a
---buffer). nil when the path doesn't exist there (a new file), false for
---binary content.
---@param root string
---@param sha string
---@param path string repo-relative path
---@return string[]|nil|false
function M.show(root, sha, path)
	local res = M.run(root, { "show", sha .. ":" .. path })
	if not res.ok then
		return nil
	end
	local raw = res.stdout
	if raw:find("\0", 1, true) then
		return false
	end
	local lines = vim.split(raw, "\n", { plain = true })
	if #lines > 0 and lines[#lines] == "" then
		table.remove(lines)
	end
	for i, l in ipairs(lines) do
		lines[i] = (l:gsub("\r$", ""))
	end
	return lines
end

---Completion candidates for rev arguments.
---@return string[]
function M.complete_refs()
	local out = { "HEAD", "HEAD~1", "HEAD~2", "HEAD~3" }
	local ok, res = pcall(M.run, nil, {
		"for-each-ref",
		"--format=%(refname:short)",
		"refs/heads",
		"refs/tags",
		"refs/remotes",
	})
	if ok and res.ok then
		for _, ref in ipairs(vim.split(res.stdout, "\n", { plain = true, trimempty = true })) do
			table.insert(out, ref)
		end
	end
	return out
end

return M
