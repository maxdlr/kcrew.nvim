local honcho_focus = require("honcho.focus")

local M = {}

---@class KcrewFocus Where the user was before a menu, a picker, a prompt or a float took the focus (a `HonchoFocus`)
---@field win integer
---@field buf integer
---@field tick integer
---@field cursor integer[]
---@field mode "n"|"i"|"v"|"V"|"\22"
---@field anchor integer[]?

local restoring = false

---True while the focus moves back: entering a window then is not a move of the user, so no window picks a
---mode for them (the restore puts theirs back).
---@return boolean
function M.is_restoring()
	return restoring
end

---Where the focus is now. Inside an action of a honcho menu, where it was before that menu opened: a prompt
---that the action opens then gives the focus back to the same place.
---@return KcrewFocus
function M.capture()
	return honcho_focus.capture()
end

---Puts back the window and, if the text did not change, the cursor. Not the mode: the caller does it later.
---@param focus KcrewFocus
---@return boolean ok False when the window is gone
local function restore_place(focus)
	if not vim.api.nvim_win_is_valid(focus.win) then
		return false
	end
	if vim.api.nvim_get_current_win() ~= focus.win then
		restoring = true
		local ok, err = pcall(vim.api.nvim_set_current_win, focus.win)
		restoring = false
		if not ok then
			error(err, 0)
		end
	end
	if vim.api.nvim_win_get_buf(focus.win) == focus.buf and vim.api.nvim_buf_get_changedtick(focus.buf) == focus.tick then
		local last = vim.api.nvim_buf_line_count(focus.buf)
		pcall(vim.api.nvim_win_set_cursor, focus.win, { math.min(focus.cursor[1], last), focus.cursor[2] })
	end
	return true
end

---Puts back the window, the cursor and the mode.
---@param focus KcrewFocus
function M.restore(focus)
	restoring = true
	local ok, err = pcall(honcho_focus.restore, focus)
	restoring = false
	if not ok then
		error(err, 0)
	end
end

---Runs what a prompt asked for, as the code that opened it would have: a prompt that action opens remembers
---`origin`, not the place the focus was left in.
---@param origin KcrewFocus
---@param action fun(...: any)
---@return boolean moved The action moved the focus (a window or a buffer opened on purpose)
function M.act(origin, action, ...)
	local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
	honcho_focus.act(origin, action, ...)
	return vim.api.nvim_get_current_win() ~= win or vim.api.nvim_get_current_buf() ~= buf
end

---Opens a picker of Snacks and gives the focus back where it was when it closes. What the chosen item does runs
---after that, so it can move the focus on purpose.
---@param spec table Spec of `Snacks.picker`
---@return any picker
function M.picker(spec)
	local origin = M.capture()
	local on_close = spec.on_close
	spec = vim.tbl_extend("force", spec, {
		on_close = function(picker)
			if on_close then
				on_close(picker)
			end
			vim.schedule(function()
				if restore_place(origin) then
					vim.schedule(function()
						if vim.api.nvim_get_current_win() == origin.win then
							M.restore(origin)
						end
					end)
				end
			end)
		end,
	})
	return require("snacks").picker(spec)
end

---A prompt (`vim.ui.input`) that gives the focus back where it was when it ends.
---@param opts table Options of `vim.ui.input`
---@param on_done fun(text: string?)
function M.input(opts, on_done)
	local origin = M.capture()
	vim.ui.input(opts, function(text)
		restore_place(origin)
		local moved = M.act(origin, on_done, text)
		if not moved then
			vim.schedule(function()
				M.restore(origin)
			end)
		end
	end)
end

return M
