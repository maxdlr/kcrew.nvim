local M = {}

---@class KcrewFocus Where the user was before a menu, a picker, a prompt or a float took the focus
---@field win integer
---@field buf integer
---@field tick integer Changes of the buffer: the cursor is put back only if the text did not change
---@field cursor integer[] {row, col}
---@field mode "n"|"i"|"v"|"V"|"\22"
---@field anchor integer[]? {row, col} where a Visual selection started

---@type KcrewFocus?
local inherited

local restoring = false

---True while `restore_place` moves the focus back: entering a window then is not a move of the user, so no
---window picks a mode for them (`restore_mode` puts theirs back).
---@return boolean
function M.is_restoring()
	return restoring
end

---@return KcrewFocus
local function snapshot()
	local win = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_win_get_buf(win)
	local mode = vim.api.nvim_get_mode().mode
	local kind = mode:sub(1, 1)
	local focus = {
		win = win,
		buf = buf,
		tick = vim.api.nvim_buf_get_changedtick(buf),
		cursor = vim.api.nvim_win_get_cursor(win),
		mode = "n",
	}
	if kind == "i" or kind == "R" then
		focus.mode = "i"
	elseif kind == "v" or kind == "V" or kind == "\22" then
		focus.mode = kind
		local start = vim.fn.getpos("v")
		focus.anchor = { start[2], start[3] - 1 }
	end
	return focus
end

---Where the focus is now. Inside an action of a menu or a picker, where it was before that menu opened: a
---prompt that the action opens then gives the focus back to the same place.
---@return KcrewFocus
function M.capture()
	return inherited or snapshot()
end

---@param win integer
---@param cursor integer[]
local function put_cursor(win, cursor)
	local last = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
	pcall(vim.api.nvim_win_set_cursor, win, { math.min(cursor[1], last), cursor[2] })
end

---Puts back the window and the cursor.
---@param focus KcrewFocus
---@return boolean ok False when the window is gone
function M.restore_place(focus)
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
		put_cursor(focus.win, focus.cursor)
	end
	return true
end

---Puts back the mode (Insert, Visual) in the current window, which must be the one captured.
---@param focus KcrewFocus
function M.restore_mode(focus)
	if not vim.api.nvim_buf_is_valid(focus.buf) or not vim.api.nvim_win_is_valid(focus.win) then
		return
	end
	local now = vim.api.nvim_get_mode().mode:sub(1, 1)
	local unchanged = vim.api.nvim_buf_get_changedtick(focus.buf) == focus.tick
	if focus.mode == "i" then
		if now ~= "i" then
			local line = vim.api.nvim_get_current_line()
			vim.cmd(focus.cursor[2] >= #line and "startinsert!" or "startinsert")
		end
		return
	end
	if now == "i" then
		vim.cmd.stopinsert()
		vim.schedule(function()
			if unchanged and vim.api.nvim_win_get_buf(focus.win) == focus.buf then
				put_cursor(focus.win, focus.cursor)
			end
		end)
		return
	end
	if focus.mode ~= "n" and unchanged and focus.anchor then
		if now ~= "n" then
			vim.cmd.normal({ args = { vim.keycode("<Esc>") }, bang = true })
		end
		put_cursor(focus.win, focus.anchor)
		vim.cmd.normal({ args = { focus.mode }, bang = true })
		put_cursor(focus.win, focus.cursor)
	end
end

---Puts back the window, the cursor and the mode.
---@param focus KcrewFocus
function M.restore(focus)
	if M.restore_place(focus) then
		M.restore_mode(focus)
	end
end

---Runs what a menu or a prompt asked for, as the code that opened it would have: a prompt that action opens
---remembers `origin`, not the place the menu left the focus in.
---@param origin KcrewFocus
---@param action fun(...: any)
---@return boolean moved The action moved the focus (a window or a buffer opened on purpose)
function M.act(origin, action, ...)
	local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
	local previous = inherited
	inherited = origin
	local ok, err = pcall(action, ...)
	inherited = previous
	if not ok then
		error(err, 0)
	end
	return vim.api.nvim_get_current_win() ~= win or vim.api.nvim_get_current_buf() ~= buf
end

---@class KcrewFocusGuard
---@field origin KcrewFocus
---@field moved boolean An action moved the focus on purpose: it is not given back
local Guard = {}
Guard.__index = Guard

---@param origin KcrewFocus?
---@return KcrewFocusGuard
function M.guard(origin)
	return setmetatable({ origin = origin or M.capture(), moved = false }, Guard)
end

---@param fn fun(...: any)?
---@return fun(...: any)? The same action, which tells the guard when it moves the focus
function Guard:wrap(fn)
	if not fn then
		return nil
	end
	return function(...)
		if M.act(self.origin, fn, ...) then
			self.moved = true
		end
	end
end

---Gives the focus back, unless an action moved it on purpose.
function Guard:finish()
	if not self.moved then
		M.restore(self.origin)
	end
end

---@param guard KcrewFocusGuard
---@param items table[]
---@return table[]
local function wrap_list(guard, items)
	return vim.tbl_map(function(item)
		if not item.action and not item.items then
			return item
		end
		local wrapped = vim.tbl_extend("force", {}, item)
		wrapped.action = guard:wrap(item.action)
		if item.items then
			wrapped.items = M.wrap_items(guard, item.items)
		end
		return wrapped
	end, items)
end

---Wraps the actions of the items of a menu of honcho, the submenus included.
---@param guard KcrewFocusGuard
---@param items table[]|fun(...: any): table[]
---@return table[]|fun(...: any): table[]
function M.wrap_items(guard, items)
	if type(items) == "function" then
		return function(...)
			return wrap_list(guard, items(...))
		end
	end
	return wrap_list(guard, items)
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
				if M.restore_place(origin) then
					inherited = origin
					vim.schedule(function()
						inherited = nil
						if vim.api.nvim_get_current_win() == origin.win then
							M.restore_mode(origin)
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
		M.restore_place(origin)
		local moved = M.act(origin, on_done, text)
		if not moved then
			vim.schedule(function()
				M.restore(origin)
			end)
		end
	end)
end

return M
