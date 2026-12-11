local M = {}

---Window options belong to the window, not to the buffer: a buffer shown later in the same window inherits them.
---So what kcrew sets on a window is remembered, and given back when a buffer that is not kcrew's takes the window.
---@param win integer
---@param opts table<string, any>
function M.apply(win, opts)
	local saved = vim.w[win].kcrew_wo or {}
	for name, value in pairs(opts) do
		if saved[name] == nil then
			saved[name] = vim.api.nvim_get_option_value(name, { scope = "local", win = win })
		end
		vim.api.nvim_set_option_value(name, value, { scope = "local", win = win })
	end
	vim.w[win].kcrew_wo = saved
end

---@param win integer
function M.restore(win)
	local saved = vim.w[win].kcrew_wo
	if not saved then
		return
	end
	vim.w[win].kcrew_wo = nil
	for name, value in pairs(saved) do
		vim.api.nvim_set_option_value(name, value, { scope = "local", win = win })
	end
end

vim.api.nvim_create_autocmd("BufWinEnter", {
	group = vim.api.nvim_create_augroup("kcrew_window", { clear = true }),
	callback = function(args)
		local win = vim.api.nvim_get_current_win()
		if vim.w[win].kcrew_wo and not vim.startswith(vim.api.nvim_buf_get_name(args.buf), "kcrew://") then
			M.restore(win)
		end
	end,
})

return M
