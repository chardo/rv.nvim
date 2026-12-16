-- Pickers for changed files and comments: telescope when it's installed,
-- rv's own list float otherwise.
local diff = require("rv.diff")
local ui = require("rv.ui")

local M = {}

local function telescope()
	local ok = pcall(require, "telescope")
	if not ok then
		return nil
	end
	return {
		pickers = require("telescope.pickers"),
		finders = require("telescope.finders"),
		previewers = require("telescope.previewers"),
		conf = require("telescope.config").values,
		actions = require("telescope.actions"),
		state = require("telescope.actions.state"),
		entry_display = require("telescope.pickers.entry_display"),
	}
end

---@class RvFileItem
---@field path string
---@field file RvFile
---@field seen boolean
---@field n_comments integer

---@param items RvFileItem[]
---@param root string
---@param on_pick fun(item: RvFileItem)
---@return fun(items: RvFileItem[]|nil) refresh the open picker, or close with nil
---@return integer buf
function M.files(items, root, on_pick)
	local t = telescope()
	if not t then
		local function list_items(values)
			local list = {}
			for _, it in ipairs(values) do
				table.insert(list, {
					id = it.path,
					display = ("%s %s"):format(it.seen and "✓" or " ", it.path),
					hint = ("+%d −%d%s"):format(it.file.additions, it.file.deletions,
						it.n_comments > 0 and ("  ✎%d"):format(it.n_comments) or ""),
					value = it,
				})
			end
			return list
		end
		local function title(values)
			return ("rv — %d changed file%s"):format(#values, #values == 1 and "" or "s")
		end
		local update, buf = ui.select_list({ title = title(items), items = list_items(items), on_pick = on_pick })
		return function(values)
			update(values and list_items(values), values and title(values))
		end, buf
	end

	local displayer = t.entry_display.create({
		separator = " ",
		items = { { width = 1 }, { remaining = true }, { width = 14 }, { width = 4 } },
	})
	local entries = {}
	local function finder(values)
		return t.finders.new_table({
			results = values,
			entry_maker = function(it)
				-- Telescope's "follow" strategy matches entries by identity.
				local entry = entries[it.path] or {}
				entries[it.path] = entry
				entry.value, entry.ordinal, entry.path = it, it.path, root .. "/" .. it.path
				entry.display = function()
					local value = entry.value
					return displayer({
						{ value.seen and "✓" or " ", "RvSeen" },
						value.path,
						{ ("+%d −%d"):format(value.file.additions, value.file.deletions), "Comment" },
						{ value.n_comments > 0 and ("✎%d"):format(value.n_comments) or "", "RvCommentHint" },
					})
				end
				return entry
			end,
		})
	end
	local picker = t.pickers.new({}, {
		prompt_title = "rv — changed files (✓ seen)",
		finder = finder(items),
		sorter = t.conf.generic_sorter({}),
		previewer = t.previewers.new_buffer_previewer({
			title = "diff vs base",
			define_preview = function(self, entry)
				local lines = diff.unified_lines(entry.value.file)
				vim.api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, lines)
				vim.bo[self.state.bufnr].filetype = "diff"
			end,
		}),
		attach_mappings = function(prompt_bufnr)
			t.actions.select_default:replace(function()
				local entry = t.state.get_selected_entry()
				t.actions.close(prompt_bufnr)
				if entry then
					on_pick(entry.value)
				end
			end)
			return true
		end,
	})
	local restore_strategy
	picker:register_completion_callback(function()
		if restore_strategy then
			picker.selection_strategy = restore_strategy
			restore_strategy = nil
		end
	end)
	picker:find()
	local buf = picker.prompt_bufnr
	return function(values)
		if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_win_is_valid(picker.prompt_win) then
			return
		end
		if not values then
			t.actions.close(buf)
			return
		end
		restore_strategy = restore_strategy or picker.selection_strategy
		picker.selection_strategy = "follow"
		picker:refresh(finder(values), { reset_prompt = false })
	end, buf
end

---@class RvCommentItem
---@field comment RvComment
---@field abs string absolute path

---@param items RvCommentItem[]
---@param on_pick fun(item: RvCommentItem)
---@param on_delete fun(item: RvCommentItem)
function M.comments(items, on_pick, on_delete)
	local function label(c)
		local loc = c.line_start == c.line_end and tostring(c.line_start)
			or ("%d-%d"):format(c.line_start, c.line_end)
		local first = vim.split(c.body, "\n", { plain = true })[1]
		local flag = c.status == "ok" and "" or (" [" .. c.status .. "]")
		return ("%s:%s%s — %s"):format(c.file, loc, flag, first)
	end

	local t = telescope()
	if not t then
		local list = {}
		for _, it in ipairs(items) do
			table.insert(list, { display = label(it.comment), value = it })
		end
		ui.select_list({
			title = ("rv — %d comment%s"):format(#items, #items == 1 and "" or "s"),
			items = list,
			footer = "<CR> jump · dd delete · q close",
			on_pick = on_pick,
			on_delete = function(it)
				on_delete(it)
				return true
			end,
		})
		return
	end

	t.pickers.new({}, {
		prompt_title = "rv — comments",
		finder = t.finders.new_table({
			results = items,
			entry_maker = function(it)
				local c = it.comment
				return {
					value = it,
					ordinal = label(c) .. " " .. c.body,
					display = label(c),
					filename = it.abs,
					path = it.abs,
					lnum = c.line_start,
				}
			end,
		}),
		sorter = t.conf.generic_sorter({}),
		previewer = t.conf.grep_previewer({}),
		attach_mappings = function(prompt_bufnr)
			t.actions.select_default:replace(function()
				local entry = t.state.get_selected_entry()
				t.actions.close(prompt_bufnr)
				if entry then
					on_pick(entry.value)
				end
			end)
			return true
		end,
	}):find()
end

return M
