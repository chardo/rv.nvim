-- Session singleton. Leaf module so everything can require it without cycles.
local M = {}

---@class RvSession
---@field root string
---@field branch string
---@field refspec RvRefspec
---@field files RvFile[]
---@field rows RvRow[]
---@field comments table<string, RvComment>
---@field order string[] comment ids in display order (rebuilt on render)
---@field tab integer|nil
---@field return_tab integer|nil tab to bounce back to on toggle
---@field diff_buf integer|nil
---@field diff_win integer|nil
---@field panel_buf integer|nil
---@field panel_win integer|nil
---@field saved_view table|nil winsaveview() snapshot

M.session = nil ---@type RvSession|nil

function M.get()
	return M.session
end

function M.set(s)
	M.session = s
end

function M.clear()
	M.session = nil
end

return M
