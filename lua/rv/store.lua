-- Draft persistence: one JSON file per repo + branch holding the base,
-- comments and seen marks. Lives under state/rv2/ so it never collides
-- with v1 drafts (state/rv/).
local M = {}

M.VERSION = 2

local function sanitize(s)
	return (s:gsub("^/", ""):gsub("[/:\\]", "%%"))
end

---@param root string
---@param branch string
---@return string
function M.path(root, branch)
	return table.concat({
		vim.fn.stdpath("state"),
		"rv2",
		sanitize(root),
		sanitize(branch) .. ".json",
	}, "/")
end

---@class RvDraft
---@field base RvBase
---@field comments RvComment[]
---@field seen table<string, string>

---@param root string
---@param branch string
---@param draft RvDraft
function M.save(root, branch, draft)
	local path = M.path(root, branch)
	vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
	local payload = {
		version = M.VERSION,
		root = root,
		branch = branch,
		base = draft.base,
		saved_at = os.time(),
		comments = draft.comments,
		-- vim.json encodes {} as [], which decodes fine as an empty table
		seen = draft.seen,
	}
	local tmp = path .. ".tmp"
	local fd = io.open(tmp, "w")
	if not fd then
		vim.notify("rv: cannot write draft file " .. path, vim.log.levels.ERROR)
		return
	end
	fd:write(vim.json.encode(payload))
	fd:close()
	vim.loop.fs_rename(tmp, path)
end

---@param root string
---@param branch string
---@return RvDraft|nil
function M.load(root, branch)
	local fd = io.open(M.path(root, branch), "r")
	if not fd then
		return nil
	end
	local raw = fd:read("*a")
	fd:close()
	local ok, data = pcall(vim.json.decode, raw)
	if not ok or type(data) ~= "table" or data.version ~= M.VERSION then
		return nil
	end
	local seen = {}
	for k, v in pairs(type(data.seen) == "table" and data.seen or {}) do
		if type(k) == "string" then
			seen[k] = v
		end
	end
	return {
		base = type(data.base) == "table" and data.base or nil,
		comments = data.comments or {},
		seen = seen,
	}
end

---@param root string
---@param branch string
function M.delete(root, branch)
	vim.fn.delete(M.path(root, branch))
end

return M
