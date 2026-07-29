-- rv: user commands. Keymaps are registered by require("rv").setup().
if vim.g.loaded_rv then
	return
end
vim.g.loaded_rv = true

if vim.fn.has("nvim-0.10") ~= 1 then
	vim.notify("rv requires Neovim 0.10+", vim.log.levels.ERROR)
	return
end
if vim.fn.executable("git") ~= 1 then
	vim.notify("rv requires git in PATH", vim.log.levels.ERROR)
	return
end

vim.api.nvim_create_user_command("Rv", function(cmd)
	if #cmd.fargs == 0 then
		require("rv").pick()
	else
		require("rv").open(cmd.fargs)
	end
end, {
	nargs = "*",
	complete = function()
		return require("rv.git").complete_refs()
	end,
	desc = "rv: open a review (no args: pick a diff)",
})

vim.api.nvim_create_user_command("RvResume", function()
	require("rv").resume()
end, { desc = "rv: resume the last review" })

vim.api.nvim_create_user_command("RvExport", function()
	require("rv").export()
end, { desc = "rv: export comments to clipboard as markdown" })

vim.api.nvim_create_user_command("RvComments", function()
	require("rv").list_comments()
end, { desc = "rv: list review comments" })

vim.api.nvim_create_user_command("RvDiscard", function()
	require("rv").discard()
end, { desc = "rv: discard all comments for this repo+branch" })
