local window = require("kcrew.ui.window")

local M = {}

M.PAD = vim.api.nvim_create_namespace("kcrew_input_pad")

---Top border only: it separates the box from the chat and carries the title.
local BORDER = { "", "─", "", "", "", "", "", "" }

---@param win integer
---@return boolean Whether the window is the message box floating over a chat window
function M.is_float(win)
	return vim.api.nvim_win_is_valid(win) and vim.w[win].kcrew_input_float == true
end

---@param chat_win integer
---@return integer? The box floating over this chat window
function M.of_chat(chat_win)
	if not vim.api.nvim_win_is_valid(chat_win) then
		return nil
	end
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(chat_win))) do
		if M.is_float(win) and vim.w[win].kcrew_chat_win == chat_win then
			return win
		end
	end
	return nil
end

---Layer of the box, its bar and its strip over a chat window that does not float: under the floats of every
---other plugin (snacks zen is 40, most are 50), which cover them as they cover the chat window.
M.LAYER = 20

---@param chat_win integer
---@return integer Layer of what kcrew draws over the chat window: just above it when it floats (a zen or zoom
---window), else `LAYER`
function M.zindex(chat_win)
	local zindex = vim.api.nvim_win_get_config(chat_win).zindex
	return zindex and zindex + 1 or M.LAYER
end

---@param chat_win integer
---@param height integer Lines of text wanted
---@param lift integer Rows kept free under the box (the bar of waiting bots)
---@return table Window config: bottom of the chat window, above `lift` rows, its whole width
local function geometry(chat_win, height, lift)
	local room = vim.api.nvim_win_get_height(chat_win) - lift
	height = math.max(1, math.min(height, room - 3))
	return {
		relative = "win",
		win = chat_win,
		anchor = "NW",
		width = math.max(1, vim.api.nvim_win_get_width(chat_win)),
		height = height,
		row = math.max(0, room - height - 1),
		col = 0,
		zindex = M.zindex(chat_win),
	}
end

---Sets the name in the top border, and the colors of the border.
---@param win integer
---@param name string
function M.title(win, name)
	vim.api.nvim_win_set_config(win, { title = { { " Message to " .. name .. " ", "FloatTitle" } }, title_pos = "left" })
	local border = require("honcho.highlight").border(require("kcrew.ui.menus").border_color())
	if border then
		window.apply(win, { winhighlight = border })
	end
end

---Puts the box at the bottom of its chat window, as high as asked unless the chat window is too small.
---@param win integer
---@param height integer
function M.place(win, height)
	local chat_win = vim.w[win].kcrew_chat_win
	if not chat_win or not vim.api.nvim_win_is_valid(chat_win) then
		return
	end
	local bar = require("kcrew.ui.input.bar")
	local wanted = geometry(chat_win, height, bar.rows(win))
	local now = vim.api.nvim_win_get_config(win)
	if
		now.win ~= chat_win
		or now.width ~= wanted.width
		or now.height ~= wanted.height
		or now.row ~= wanted.row
		or now.col ~= wanted.col
		or now.zindex ~= wanted.zindex
	then
		vim.api.nvim_win_set_config(win, wanted)
	end
	bar.place(win)
end

---@param chat_win integer
---@param buf integer Message box buffer
---@return integer win
function M.open(chat_win, buf)
	local win = vim.api.nvim_open_win(
		buf,
		false,
		vim.tbl_extend("force", geometry(chat_win, require("kcrew.ui.input").HEIGHT, 0), {
			style = "minimal",
			border = BORDER,
			focusable = true,
		})
	)
	vim.w[win].kcrew_input_float = true
	vim.w[win].kcrew_chat_win = chat_win
	require("kcrew.ui.input.bar").start()
	window.apply(win, {
		wrap = true,
		linebreak = true,
		signcolumn = require("kcrew.config").get().chat.signs and "yes:1" or "no",
	})
	return win
end

---Keeps the last line of the chat above the box when the cursor is on it: the lines the box covers are virtual
---lines of the buffer, and only `zb` counts them. Skipped in terminal mode (lazygit in a float), where `:normal`
---cannot run: the next fit, once out of it, does it.
---@param win integer Chat window
function M.keep_visible(win)
	if vim.api.nvim_get_mode().mode:sub(1, 1) == "t" then
		return
	end
	local buf = vim.api.nvim_win_get_buf(win)
	if vim.api.nvim_win_get_cursor(win)[1] >= vim.api.nvim_buf_line_count(buf) and M.of_chat(win) then
		vim.api.nvim_win_call(win, function()
			pcall(vim.cmd.normal, { args = { "zb" }, bang = true })
		end)
	end
end

---True while a mouse drag runs: a selection is being made, the view is not ours to move.
local dragging = false

---Sets the drag flag (tests: a headless run never types a key).
---@param value boolean
function M._set_dragging(value)
	dragging = value
end

vim.on_key(function(_, typed)
	if typed == nil or typed == "" then
		return
	end
	local was = dragging
	dragging = vim.fn.keytrans(typed) == "<LeftDrag>"
	if was and not dragging then
		vim.schedule(function()
			M.clear_cursor(vim.api.nvim_get_current_win())
		end)
	end
end, vim.api.nvim_create_namespace("kcrew_input_drag"))

---The chat cursor never sits on a row the box, its bar or the activity strip cover: when it does (a scrolled-up
---chat, a cursor moved down, a box that grew), the view scrolls down by whole lines, just enough, so the cursor
---is right above them. The cursor never moves. Skipped in terminal mode and during a mouse drag. Runs again only
---when the view, the cursor or the covered rows changed.
---shortcut: a cursor line taller than the visible rows is not scrolled inside itself (`skipcol`); upgrade if a
---single wrapped line must be followed.
---@param win integer Chat window
function M.clear_cursor(win)
	if dragging or not vim.api.nvim_win_is_valid(win) or vim.api.nvim_get_mode().mode:sub(1, 1) == "t" then
		return
	end
	local box = M.of_chat(win)
	if not box then
		return
	end
	local covered = vim.api.nvim_win_get_height(box)
		+ 1
		+ require("kcrew.ui.activity").rows(win)
		+ require("kcrew.ui.input.bar").rows(box)
	local free = vim.api.nvim_win_get_height(win) - covered
	if free < 1 then
		return
	end
	local info = vim.fn.getwininfo(win)[1]
	local cursor = vim.api.nvim_win_get_cursor(win)
	local stamp = table.concat({ info.topline, cursor[1], cursor[2], covered, free, info.height }, "|")
	if stamp == vim.w[win].kcrew_clear_stamp then
		return
	end
	vim.w[win].kcrew_clear_stamp = stamp
	vim.api.nvim_win_call(win, function()
		local excess = vim.fn.winline() - free
		local top, removed = info.topline, 0
		while removed < excess and top < cursor[1] do
			local last = vim.fn.foldclosedend(top)
			last = last > 0 and last or top
			if last >= cursor[1] then
				break
			end
			removed = removed + vim.api.nvim_win_text_height(win, { start_row = top - 1, end_row = last - 1 }).all
			top = last + 1
		end
		if removed > 0 then
			vim.fn.winrestview({ topline = top })
		end
	end)
	vim.w[win].kcrew_clear_stamp =
		table.concat({ vim.fn.getwininfo(win)[1].topline, cursor[1], cursor[2], covered, free, info.height }, "|")
end

---Reserves under the last line of a chat the room of the box that floats over it, so no message is ever hidden.
---@param buf integer Chat buffer
function M.pad(buf)
	if not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local total = 0
	local wins = {}
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		local box = M.of_chat(win)
		if box then
			local strip = require("kcrew.ui.activity").rows(win)
			local bar = require("kcrew.ui.input.bar").rows(box)
			total = math.max(total, vim.api.nvim_win_get_height(box) + 1 + strip + bar)
			table.insert(wins, win)
		end
	end
	local last = vim.api.nvim_buf_line_count(buf) - 1
	local marks = vim.api.nvim_buf_get_extmarks(buf, M.PAD, 0, -1, { details = true })
	local same = #marks == (total > 0 and 1 or 0)
		and (total == 0 or (marks[1][2] == last and #marks[1][4].virt_lines == total))
	if not same then
		vim.api.nvim_buf_clear_namespace(buf, M.PAD, 0, -1)
		if total > 0 then
			local lines = {}
			for position = 1, total do
				lines[position] = { { "" } }
			end
			vim.api.nvim_buf_set_extmark(buf, M.PAD, last, 0, { virt_lines = lines })
		end
	end
	for _, win in ipairs(wins) do
		M.keep_visible(win)
		M.clear_cursor(win)
	end
end

---A window that splits comes from the previous window when the box is the current one, which is not always its
---chat window: make it the chat window, so the new window lands beside the whole block.
vim.api.nvim_create_autocmd("WinEnter", {
	group = vim.api.nvim_create_augroup("kcrew_input_float_split", { clear = true }),
	callback = function()
		local win = vim.api.nvim_get_current_win()
		local chat_win = M.is_float(win) and vim.w[win].kcrew_chat_win
		if chat_win and vim.api.nvim_win_is_valid(chat_win) and vim.fn.win_getid(vim.fn.winnr("#")) ~= chat_win then
			vim.cmd("noautocmd call win_gotoid(" .. chat_win .. ")")
			vim.cmd("noautocmd call win_gotoid(" .. win .. ")")
		end
	end,
})

---@param win integer
---@return boolean
local function floating(win)
	return vim.api.nvim_win_get_config(win).relative ~= ""
end

---The box follows the chat into a floating window that shows it (a zen or zoom window, from any plugin) and back
---out of it. Between two plain windows of the same chat it stays put, so moving between splits never drags it.
---@param win integer Window just entered
function M.follow(win)
	if M.is_float(win) or M.of_chat(win) then
		return
	end
	local buf = vim.api.nvim_win_get_buf(win)
	local id = require("kcrew.ui.chat").identity(buf)
	if not id then
		return
	end
	local input = require("kcrew.ui.input")
	for _, box in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win))) do
		local box_buf = M.is_float(box) and vim.api.nvim_win_get_buf(box)
		local box_id = box_buf and input.identity(box_buf)
		local anchor = box_id and vim.w[box].kcrew_chat_win
		local on_float = anchor and vim.api.nvim_win_is_valid(anchor) and floating(anchor)
		if box_buf and box_id and box_id.key == id.key and (floating(win) or on_float) then
			vim.w[box].kcrew_chat_win = win
			vim.b[buf].kcrew_input = { buf = box_buf, win = box }
			input.fit(box_buf)
			M.keep_visible(win)
			M.clear_cursor(win)
			return
		end
	end
end

---A window opened with `nvim_open_win(buf, true, ...)` is entered before it shows `buf`: BufWinEnter catches it.
vim.api.nvim_create_autocmd({ "WinEnter", "BufWinEnter" }, {
	group = vim.api.nvim_create_augroup("kcrew_input_float_follow", { clear = true }),
	callback = function()
		M.follow(vim.api.nvim_get_current_win())
	end,
})

---A split of the box copies its buffer: the new window shows the chat the box floats over instead.
vim.api.nvim_create_autocmd("WinNew", {
	group = vim.api.nvim_create_augroup("kcrew_input_float_new", { clear = true }),
	callback = function()
		local win = vim.api.nvim_get_current_win()
		if M.is_float(win) or vim.api.nvim_win_get_config(win).relative ~= "" then
			return
		end
		local buf = vim.api.nvim_win_get_buf(win)
		for _, box in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
			local chat_win = M.is_float(box) and vim.api.nvim_win_get_buf(box) == buf and vim.w[box].kcrew_chat_win
			if chat_win and vim.api.nvim_win_is_valid(chat_win) then
				return vim.api.nvim_win_set_buf(win, vim.api.nvim_win_get_buf(chat_win))
			end
		end
	end,
})

return M
