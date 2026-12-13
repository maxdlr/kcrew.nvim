local notify = require("kcrew.notify").notify
local refs = require("kcrew.ui.refs")

local M = {}

---Closes the window, or the buffer when it is the last window of the tab.
function M.close()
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

---Opens the file reference under the cursor, in the window the user came from when it is not a Kcrew buffer.
---@return boolean opened False when there is no readable file reference under the cursor
function M.open_ref_under_cursor()
	local ref = refs.at(vim.api.nvim_get_current_line(), vim.fn.col("."))
	local path = ref and refs.resolve(ref.path, vim.fn.getcwd())
	if not ref or not path then
		return false
	end
	local previous = vim.fn.win_getid(vim.fn.winnr("#"))
	if previous ~= 0 and previous ~= vim.api.nvim_get_current_win() then
		local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(previous))
		if not vim.startswith(name, "kcrew://") then
			vim.api.nvim_set_current_win(previous)
		end
	end
	vim.cmd.edit(vim.fn.fnameescape(path))
	pcall(vim.api.nvim_win_set_cursor, 0, { ref.first, 0 })
	return true
end

---@class KcrewBufferKeys
---@field refresh fun()? `R`
---@field open_in_app fun()? `go` when no URL is under the cursor
---@field act fun()? `<CR>`
---@field extra table<string, { [1]: fun(), [2]: string }>? More keys: lhs = { fn, desc }

---The keys every Kcrew buffer shares: `q` closes, `R` refreshes, `<CR>` acts, `go` opens the URL under the cursor
---(else the buffer in the app), `gf` opens the file reference under the cursor (else the native `gf`).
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
		if not refs.at(vim.api.nvim_get_current_line(), vim.fn.col(".")) then
			return "gf"
		end
		vim.schedule(M.open_ref_under_cursor)
		return ""
	end, "open the file reference / goto file", true)
	if spec.act then
		map("<CR>", spec.act, "act on the line")
	end
	map("q", M.close, "close")
	return map
end

return M
