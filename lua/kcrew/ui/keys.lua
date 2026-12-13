local notify = require("kcrew.notify").notify
local refs = require("kcrew.ui.refs")

local M = {}

---Closes the window, or the buffer when it is the last window of the tab.
function M.close()
	if require("kcrew.ui.info").close() then
		return
	end
	if #vim.api.nvim_tabpage_list_wins(0) > 1 then
		vim.cmd.close()
	else
		vim.cmd.bdelete()
	end
end

---Opens a bot in the app.
---@param slug string
function M.open_bot_in_app(slug)
	local bots = require("kcrew.core.bots")
	for _, bot in ipairs(bots.list()) do
		if bot.slug == slug then
			return bots.open_in_app(bot, function(_, message)
				if message then
					notify("Bots", message, vim.log.levels.WARN)
				end
			end)
		end
	end
	notify("Bots", "Bot `" .. slug .. "` is not in the list: `:Kcrew bots` refreshes it.", vim.log.levels.INFO)
end

---@return string? url The http(s) URL under the cursor
function M.url_under_cursor()
	local col = vim.fn.col(".")
	for first, url in vim.api.nvim_get_current_line():gmatch("()(https?://[^%s%)%]>\"']+)") do
		if col >= first and col <= first + #url - 1 then
			return url
		end
	end
	return nil
end

---@param path string
---@return integer? A normal window, in any tab, that shows the file
local function window_showing(path)
	local full = vim.fn.fnamemodify(path, ":p")
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_get_name(buf) == full then
			for _, win in ipairs(vim.fn.win_findbuf(buf)) do
				if vim.api.nvim_win_get_config(win).relative == "" then
					return win
				end
			end
		end
	end
end

---@return integer? The chat window of the current window: itself, the chat its box floats over, else one of the tab
local function chat_window()
	local chat = require("kcrew.ui.chat")
	local current = vim.api.nvim_get_current_win()
	local linked = vim.w[current].kcrew_chat_win
	if linked and vim.api.nvim_win_is_valid(linked) then
		return linked
	end
	if chat.identity(vim.api.nvim_win_get_buf(current)) then
		return current
	end
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if chat.identity(vim.api.nvim_win_get_buf(win)) and vim.api.nvim_win_get_config(win).relative == "" then
			return win
		end
	end
end

---Opens a file: in the window that already shows it, in any tab; else in a vertical split to the right of the chat
---window, never in the chat nor in its box; else (no chat in sight) in the window the user came from when it is not
---a Kcrew buffer. The informational float, if the file is opened from it, closes first.
---@param path string
---@param lnum integer?
function M.open_file(path, lnum)
	require("kcrew.ui.info").close()
	local shown = window_showing(path)
	local chat_win = not shown and chat_window()
	if shown then
		vim.api.nvim_set_current_win(shown)
	elseif chat_win then
		vim.api.nvim_set_current_win(chat_win)
		vim.cmd("rightbelow vsplit " .. vim.fn.fnameescape(path))
	else
		local previous = vim.fn.win_getid(vim.fn.winnr("#"))
		if previous ~= 0 and previous ~= vim.api.nvim_get_current_win() then
			local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(previous))
			if not vim.startswith(name, "kcrew://") then
				vim.api.nvim_set_current_win(previous)
			end
		end
		vim.cmd.edit(vim.fn.fnameescape(path))
	end
	if lnum then
		pcall(vim.api.nvim_win_set_cursor, 0, { lnum, 0 })
	end
end

---The file under the cursor: a reference written in any form (`refs.at`), else the `<cfile>` found like the native `gf`
---does, with 'path' and 'suffixesadd'. A reference that resolve refuses is never retried through `<cfile>`.
---@return string? path Absolute, existing
---@return integer? lnum
function M.file_under_cursor()
	local ref = refs.at(vim.api.nvim_get_current_line(), vim.fn.col("."))
	if ref then
		local path = refs.resolve(ref.path, vim.fn.getcwd())
		return path, path and ref.first > 0 and ref.first or nil
	end
	local name = vim.fn.expand("<cfile>")
	if name == "" or name:find("%c") or name:find("^%a[%w+.%-]*://") then
		return nil
	end
	local found = vim.fn.findfile(vim.fs.normalize(name))
	if type(found) ~= "string" or found == "" then
		return nil
	end
	return vim.fn.fnamemodify(found, ":p")
end

---Opens the file under the cursor, never in the current Kcrew window.
---@return boolean opened False when no existing file is under the cursor
function M.open_ref_under_cursor()
	local path, lnum = M.file_under_cursor()
	if not path then
		return false
	end
	M.open_file(path, lnum)
	return true
end

---@class KcrewBufferKeys
---@field refresh fun()? `R`
---@field open_in_app fun()? `go` when no URL is under the cursor
---@field act fun()? `<CR>`
---@field extra table<string, { [1]: fun(), [2]: string }>? More keys: lhs = { fn, desc }

---The keys every Kcrew buffer shares: `q` closes, `R` refreshes, `<CR>` acts, `go` opens the URL under the cursor
---(else the buffer in the app), `gf` opens the file under the cursor beside the chat (never inside a Kcrew buffer).
---@param buf integer
---@param spec KcrewBufferKeys
---@return fun(lhs: string, fn: fun(), desc: string) map The mapper, for the keys of this buffer only
function M.attach(buf, spec)
	local function map(lhs, fn, desc, expr)
		vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, nowait = true, expr = expr, desc = "Kcrew: " .. desc })
	end
	if spec.refresh then
		map("R", spec.refresh, "refresh")
	end
	map("go", function()
		local url = M.url_under_cursor()
		if url then
			return vim.ui.open(url)
		end
		if spec.open_in_app then
			return spec.open_in_app()
		end
		notify("Kcrew", "No URL under the cursor.", vim.log.levels.INFO)
	end, "open the URL under the cursor, else in the app")
	map("gf", function()
		if not M.open_ref_under_cursor() then
			notify("Kcrew", "No file under the cursor.", vim.log.levels.INFO)
		end
	end, "open the file under the cursor")
	if spec.act then
		map("<CR>", spec.act, "act on the line")
	end
	map("q", M.close, "close")
	return map
end

return M
