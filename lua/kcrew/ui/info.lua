local focus = require("kcrew.ui.focus")
local window = require("kcrew.ui.window")

local M = {}

local MAX_WIDTH = 140
local MAX_HEIGHT = 50

---@class KcrewInfoState
---@field win integer
---@field origin KcrewFocus Where the focus goes back to when the float closes

---@type KcrewInfoState?
local current

---@type table<string, any>
local WINDOW_OPTIONS = {
	wrap = true,
	linebreak = true,
	cursorline = false,
	number = false,
	relativenumber = false,
	signcolumn = "no",
	foldcolumn = "0",
	list = false,
}

---@return table Geometry of the float: centered, about 80% of the editor, capped
local function geometry()
	local width = math.min(MAX_WIDTH, math.max(40, math.floor(vim.o.columns * 0.8)), vim.o.columns - 2)
	local height = math.min(MAX_HEIGHT, math.max(5, math.floor((vim.o.lines - vim.o.cmdheight) * 0.8)), vim.o.lines - 4)
	return {
		relative = "editor",
		width = width,
		height = height,
		row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
		col = math.max(0, math.floor((vim.o.columns - width) / 2)),
	}
end

---@return integer? win The shared float, when it is open
function M.win()
	if current and vim.api.nvim_win_is_valid(current.win) then
		return current.win
	end
	current = nil
	return nil
end

---@return boolean Whether the current window is the shared float
function M.is_current()
	return M.win() == vim.api.nvim_get_current_win()
end

---Closes the shared float and gives the focus back to the window, the cursor and the mode it was opened from.
---@return boolean closed False when it was not open
function M.close()
	local win = M.win()
	if not win or not current then
		return false
	end
	local origin = current.origin
	current = nil
	pcall(vim.api.nvim_win_close, win, true)
	focus.restore(origin)
	return true
end

---@param buf integer
local function map_close(buf)
	if vim.b[buf].kcrew_info_keys then
		return
	end
	vim.b[buf].kcrew_info_keys = true
	vim.keymap.set("n", "<Esc>", function()
		if not M.close() then
			vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "ni", false)
		end
	end, { buffer = buf, silent = true, nowait = true, desc = "Kcrew: close" })
	vim.keymap.set("n", "q", function()
		if not M.close() then
			require("kcrew.ui.keys").close()
		end
	end, { buffer = buf, silent = true, nowait = true, desc = "Kcrew: close" })
end

---@param win integer
---@param title string
local function style(win, title)
	vim.api.nvim_win_set_config(win, { title = " " .. title .. " ", title_pos = "center" })
	local border = require("honcho.highlight").border(require("kcrew.ui.menus").border_color())
	window.apply(win, vim.tbl_extend("force", WINDOW_OPTIONS, border and { winhighlight = border } or {}))
end

---Shows a buffer as an informational view: in the one centered float of Kcrew (`ui.info = "float"`), where a
---second view takes the place of the first, or in the current window (`ui.info = "split"`, how views opened
---before). The buffer keeps its name and its keys.
---@param buf integer
---@param title string Name of the view
---@param opts { float: boolean? }? `float`: show it in the float whatever `ui.info` says
---@return integer win
function M.show(buf, title, opts)
	local mode = require("kcrew.config").get().ui.info
	if mode == "split" and not (opts and opts.float) then
		M.close()
		vim.api.nvim_set_current_buf(buf)
		return vim.api.nvim_get_current_win()
	end
	map_close(buf)
	local win = M.win()
	if win and current then
		vim.api.nvim_win_set_buf(win, buf)
		vim.api.nvim_set_current_win(win)
	else
		local origin = focus.capture()
		win = vim.api.nvim_open_win(
			buf,
			true,
			vim.tbl_extend("force", geometry(), { style = "minimal", border = "rounded", title = " " .. title .. " " })
		)
		current = { win = win, origin = origin }
		vim.api.nvim_create_autocmd("WinClosed", {
			pattern = tostring(win),
			once = true,
			callback = function()
				if current and current.win == win then
					local origin_of = current.origin
					current = nil
					vim.schedule(function()
						focus.restore(origin_of)
					end)
				end
			end,
		})
	end
	style(win, title)
	return win
end

---Shows lines in a scratch buffer, in the float.
---@param lines string[]
---@param title string
---@return integer win
function M.show_lines(lines, title)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = "wipe"
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	return M.show(buf, title, { float = true })
end

return M
