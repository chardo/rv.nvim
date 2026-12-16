-- Floating-window UIs: comment editor, selectable lists, help.
local M = {}

local function close_win(win)
	if win and vim.api.nvim_win_is_valid(win) then
		vim.api.nvim_win_close(win, true)
	end
end

---Create a centered float on a fresh scratch buffer.
---@param opts { title: string, width: integer|nil, height: integer|nil, footer: string|nil }
---@return integer buf, integer win
function M.float(opts)
	local width = math.min(opts.width or 72, vim.o.columns - 8)
	local height = math.min(opts.height or 14, vim.o.lines - 6)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		row = math.floor((vim.o.lines - height) / 2) - 1,
		col = math.floor((vim.o.columns - width) / 2),
		width = width,
		height = height,
		style = "minimal",
		border = "rounded",
		title = " " .. opts.title .. " ",
		title_pos = "center",
		footer = opts.footer and (" " .. opts.footer .. " ") or nil,
		footer_pos = opts.footer and "center" or nil,
	})
	vim.wo[win].cursorline = false
	vim.wo[win].wrap = true
	return buf, win
end

-- ---------------------------------------------------------------------------
-- Comment editor
-- ---------------------------------------------------------------------------

local editor_win = nil
local pending_save = nil -- test hook target

---Open the comment editor float.
---@param opts { title: string, initial: string }
---@param on_save fun(body: string)
function M.comment_editor(opts, on_save)
	if editor_win and vim.api.nvim_win_is_valid(editor_win) then
		vim.api.nvim_set_current_win(editor_win)
		return
	end
	local buf, win = M.float({
		title = opts.title,
		width = 72,
		height = 8,
		footer = "<C-s> save · <Esc> cancel",
	})
	editor_win = win
	vim.bo[buf].filetype = "markdown"
	vim.bo[buf].modifiable = true
	if opts.initial and opts.initial ~= "" then
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(opts.initial, "\n", { plain = true }))
	end
	vim.wo[win].wrap = true
	vim.wo[win].linebreak = true

	local function save()
		local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		-- drop trailing blank lines
		while #lines > 0 and lines[#lines]:match("^%s*$") do
			table.remove(lines)
		end
		local body = vim.trim(table.concat(lines, "\n"))
		close_win(win)
		editor_win = nil
		on_save(body)
	end
	pending_save = save

	local function cancel()
		close_win(win)
		editor_win = nil
		pending_save = nil
	end

	vim.keymap.set({ "n", "i" }, "<C-s>", function()
		vim.cmd.stopinsert()
		save()
	end, { buffer = buf, silent = true, desc = "rv: save comment" })
	vim.keymap.set("n", "<Esc>", cancel, { buffer = buf, silent = true, desc = "rv: cancel" })
	vim.keymap.set("n", "q", cancel, { buffer = buf, silent = true, desc = "rv: cancel" })

	if opts.initial == "" or opts.initial == nil then
		vim.cmd.startinsert()
	end
end

---Test hook: programmatically save the open editor with `body`.
---@param body string
function M.__debug_save(body)
	if not pending_save then
		error("rv: no comment editor open")
	end
	local buf = vim.api.nvim_win_get_buf(editor_win)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(body, "\n", { plain = true }))
	vim.cmd.stopinsert()
	pending_save()
	pending_save = nil
end

-- ---------------------------------------------------------------------------
-- Selectable list
-- ---------------------------------------------------------------------------

---@class RvListItem
---@field display string
---@field value any
---@field hint string|nil dimmed suffix
---@field id string|nil stable identity for selection across list refreshes

---Simple selectable list float.
---@param opts { title: string, items: RvListItem[], footer: string|nil,
---  on_pick: fun(value: any), on_delete: nil|fun(value: any): boolean }
---@return fun(items: RvListItem[]|nil, title: string|nil) update the list, or close with nil
---@return integer buf
function M.select_list(opts)
	local height = math.max(3, math.min(#opts.items, 16))
	local width = 40
	for _, it in ipairs(opts.items) do
		width = math.max(width, #it.display + (it.hint and #it.hint + 2 or 0) + 4)
	end
	local buf, win = M.float({
		title = opts.title,
		width = width,
		height = height,
		footer = opts.footer or "<CR> select · q close",
	})
	vim.wo[win].cursorline = true

	local items = opts.items
	local function render()
		local lines = {}
		for _, it in ipairs(items) do
			table.insert(lines, " " .. it.display)
		end
		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.bo[buf].modifiable = false
		local ns = vim.api.nvim_create_namespace("rv_list")
		vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		for i, it in ipairs(items) do
			if it.hint then
				vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, {
					virt_text = { { it.hint, "NonText" } },
					virt_text_pos = "eol",
				})
			end
		end
	end
	render()

	local function current_item()
		local lnum = vim.api.nvim_win_get_cursor(win)[1]
		return items[lnum], lnum
	end

	vim.keymap.set("n", "<CR>", function()
		local it = current_item()
		close_win(win)
		if it then
			opts.on_pick(it.value)
		end
	end, { buffer = buf, silent = true, desc = "rv: select" })
	for _, key in ipairs({ "q", "<Esc>" }) do
		vim.keymap.set("n", key, function()
			close_win(win)
		end, { buffer = buf, silent = true, desc = "rv: close" })
	end
	if opts.on_delete then
		vim.keymap.set("n", "dd", function()
			local it, lnum = current_item()
			if it and opts.on_delete(it.value) then
				table.remove(items, lnum)
				if #items == 0 then
					close_win(win)
				else
					render()
				end
			end
		end, { buffer = buf, silent = true, desc = "rv: delete" })
	end
	return function(new_items, title)
		if not vim.api.nvim_win_is_valid(win) then
			return
		end
		if not new_items then
			close_win(win)
			return
		end
		local selected = current_item()
		items = new_items
		render()
		local row = 1
		width = 40
		for i, it in ipairs(items) do
			width = math.max(width, #it.display + (it.hint and #it.hint + 2 or 0) + 4)
			if selected and ((it.id and it.id == selected.id) or it.value == selected.value) then
				row = i
			end
		end
		width = math.min(width, vim.o.columns - 8)
		height = math.min(math.max(3, math.min(#items, 16)), vim.o.lines - 6)
		vim.api.nvim_win_set_config(win, {
			relative = "editor",
			width = width, height = height,
			row = math.floor((vim.o.lines - height) / 2) - 1,
			col = math.floor((vim.o.columns - width) / 2),
			title = " " .. (title or opts.title) .. " ",
		})
		vim.api.nvim_win_set_cursor(win, { row, 0 })
	end, buf
end

-- ---------------------------------------------------------------------------
-- Info float (status, help)
-- ---------------------------------------------------------------------------

---@param title string
---@param lines string[]
function M.info(title, lines)
	local width = 40
	for _, l in ipairs(lines) do
		width = math.max(width, vim.fn.strdisplaywidth(l) + 4)
	end
	local buf, win = M.float({
		title = title,
		width = width,
		height = #lines,
		footer = "q close",
	})
	vim.wo[win].wrap = false
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	for _, key in ipairs({ "q", "<Esc>" }) do
		vim.keymap.set("n", key, function()
			close_win(win)
		end, { buffer = buf, silent = true })
	end
end

return M
