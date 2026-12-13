local state = require("kcrew.ui.chat.state")

local view_of = state.view_of

local M = {}

---@param win integer
function M.apply(win)
	local config = require("kcrew.config").get()
	require("kcrew.ui.window").apply(win, {
		wrap = true,
		linebreak = true,
		number = config.chat.number,
		relativenumber = config.chat.relativenumber,
		signcolumn = config.chat.signs and "yes:1" or "no",
		numberwidth = 4,
		foldmethod = "manual",
		foldenable = false,
	})
end

---@param slug string
function M.close(slug)
	local buf = state.buffers[slug]
	if not buf or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		if #vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win)) > 1 then
			pcall(vim.api.nvim_win_close, win, true)
		else
			vim.api.nvim_win_call(win, function()
				vim.cmd.enew()
			end)
		end
	end
	pcall(vim.api.nvim_buf_delete, buf, { force = true })
end

---@param win integer
---@return boolean True for the windows that only support the chat (the message input)
local function is_support_window(win)
	local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
	return name:find("kcrew://bot/[^/]+/input$") ~= nil
end

---Chat window to reuse: the current one, else one already showing a chat, else the first that is not a support window.
---@return integer
function M.main()
	local current = vim.api.nvim_get_current_win()
	if not is_support_window(current) then
		return current
	end
	local fallback
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if not is_support_window(win) then
			if view_of(vim.api.nvim_win_get_buf(win)) then
				return win
			end
			fallback = fallback or win
		end
	end
	return fallback or current
end

return M
