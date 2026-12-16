-- rv: runtime checks. Commands and keymaps are registered by require("rv").setup().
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
