local chats = require("kcrew.core.chats")
local files = require("kcrew.ui.files")
local float = require("kcrew.ui.input.float")
local images = require("kcrew.core.images")
local notify = require("kcrew.notify").notify
local refs = require("kcrew.ui.refs")

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_input")
M.MENTIONS = vim.api.nvim_create_namespace("kcrew_input_mentions")
M.HEIGHT = 6
local PASTE = vim.api.nvim_create_namespace("kcrew_input_paste")

---@type table<string, integer>
local buffers = {}

---@class KcrewBrowse
---@field entries string[] Messages of the chat, newest first
---@field pos integer Entry shown, 0 for the draft
---@field draft string[] What was typed before browsing
---@field text string Text the browsing put in the box

---@type table<integer, KcrewBrowse>
local browsing = {}

---@param slug string
---@return string
function M.uri(slug)
	return "kcrew://bot/" .. slug .. "/input"
end

---@param buf integer
---@return string
local function draft(buf)
	return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

---@class KcrewIdentity
---@field kind "bot"|"chat"
---@field key string Slug of a bot, or slot key of a conversation

---The chat an input buffer belongs to: the one authority for where its message goes.
---@param buf integer
---@return KcrewIdentity?
function M.identity(buf)
	if not vim.api.nvim_buf_is_valid(buf) then
		return nil
	end
	local ok, id = pcall(vim.api.nvim_buf_get_var, buf, "kcrew_chat")
	return ok and id or nil
end

---@param buf integer
local function paint_mentions(buf)
	vim.api.nvim_buf_clear_namespace(buf, M.MENTIONS, 0, -1)
	for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
		for _, mention in ipairs(refs.mentions(line)) do
			vim.api.nvim_buf_set_extmark(buf, M.MENTIONS, row - 1, mention.col, {
				end_col = mention.end_col,
				hl_group = "KcrewFileRef",
				priority = 200,
			})
		end
	end
end

---@return integer Most lines the message box may take
local function max_height()
	local wanted = require("kcrew.config").get().input.max_height
	return math.max(M.HEIGHT, math.min(wanted, math.floor(vim.o.lines * 0.6)))
end

---@return boolean Whether the box floats over its chat window (`input.layout`)
local function floats()
	return require("kcrew.config").get().input.layout == "float"
end

---Sizes every window that shows the box to its text, between the normal height and `input.max_height`. A split box
---takes or gives room to the chat above; a floating box covers the bottom of its chat window, which keeps the room.
---@param buf integer
function M.fit(buf)
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		local box = float.is_float(win)
		if not box and (vim.api.nvim_win_get_config(win).relative ~= "" or not vim.w[win].kcrew_chat_win) then
			-- A window opened from the box (a float like lazygit, :tabnew) shows the box buffer during its WinNew.
			goto continue
		end
		if box then
			float.place(win, vim.api.nvim_win_get_height(win))
		end
		local text = vim.api.nvim_win_text_height(win, {}).all
		local height = math.max(M.HEIGHT, math.min(text, max_height()))
		if box then
			float.place(win, height)
			local chat_win = vim.w[win].kcrew_chat_win
			if chat_win and vim.api.nvim_win_is_valid(chat_win) then
				float.pad(vim.api.nvim_win_get_buf(chat_win))
			end
		elseif height ~= vim.api.nvim_win_get_height(win) then
			vim.api.nvim_win_set_height(win, height)
		end
		::continue::
	end
end

---Repaints what depends on the text: the hint of an empty box, the file references, the height of the window.
---@param buf integer
local function refresh(buf)
	paint_mentions(buf)
	M.fit(buf)
	vim.api.nvim_buf_clear_namespace(buf, M.NAMESPACE, 0, -1)
	local id = M.identity(buf)
	if id and draft(buf) == "" then
		vim.api.nvim_buf_set_extmark(buf, M.NAMESPACE, 0, 0, {
			virt_text = {
				{
					"Message to "
						.. require("kcrew.ui.chat").title(id.key)
						.. "  ·  <CR> sends  ·  <S-CR> or <M-CR> new line  ·  q closes",
					"Comment",
				},
			},
			virt_text_pos = "overlay",
		})
	end
end

---@param win integer Window showing an input buffer
---@return string? Why the message must not go out from this window
local function mismatch(win)
	local id = M.identity(vim.api.nvim_win_get_buf(win))
	local chat_win = vim.w[win].kcrew_chat_win
	if not chat_win or not vim.api.nvim_win_is_valid(chat_win) then
		return "its chat window is gone"
	end
	local shown = require("kcrew.ui.chat").identity(vim.api.nvim_win_get_buf(chat_win))
	if not id or not shown or shown.key ~= id.key then
		return "the chat beside it shows another conversation"
	end
end

---@param buf integer
function M.send(buf)
	local id = M.identity(buf)
	if not id then
		return notify("Chat", "This box is not linked to a chat.", vim.log.levels.ERROR)
	end
	local text = vim.trim(draft(buf))
	if text == "" then
		return notify("Chat", "Nothing to send.", vim.log.levels.INFO)
	end
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		local reason = mismatch(win)
		if reason then
			return notify(
				"Chat",
				"Not sent: this box is for " .. require("kcrew.ui.chat").title(id.key) .. " but " .. reason .. ".",
				vim.log.levels.ERROR
			)
		end
	end
	local slug = id.key
	local original = draft(buf)
	browsing[buf] = nil
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
	refresh(buf)
	chats.send(slug, text, function(ok, message)
		if ok then
			return images.mark_sent(text)
		end
		if vim.api.nvim_buf_is_valid(buf) then
			local typed = draft(buf)
			local lines = vim.split(original, "\n", { plain = true })
			if typed ~= "" then
				vim.list_extend(lines, { "" })
				vim.list_extend(lines, vim.split(typed, "\n", { plain = true }))
			end
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
			refresh(buf)
		end
		notify("Chat", (message or "the message was not sent") .. " Your draft is back in the box.", vim.log.levels.WARN)
	end)
	require("kcrew.ui.chat").scroll_to_bottom(slug)
end

---@type table<string, string>
local DIRECTIONS = { h = "left", j = "down", k = "up", l = "right" }

---@param key "h"|"j"|"k"|"l"
local function wincmd(key)
	local ok, splits = pcall(require, "smart-splits")
	local go = ok and type(splits) == "table" and splits["move_cursor_" .. DIRECTIONS[key]]
	if go then
		return go()
	end
	vim.cmd.wincmd(key)
end

---Moves like `<C-w>` does from the chat window under a floating box, through smart-splits when installed. `<C-k>`
---goes to the chat window; when there is no window in that direction, the cursor goes back to `origin`.
---@param box integer? Floating box
---@param key "h"|"j"|"k"|"l"
---@param origin integer? Window to come back to (the box, or its bar)
function M.move_from(box, key, origin)
	origin = origin or vim.api.nvim_get_current_win()
	local chat_win = box and float.is_float(box) and vim.w[box].kcrew_chat_win
	if not chat_win or not vim.api.nvim_win_is_valid(chat_win) then
		return wincmd(key)
	end
	vim.api.nvim_set_current_win(chat_win)
	if key ~= "k" then
		wincmd(key)
		if vim.api.nvim_get_current_win() == chat_win and vim.api.nvim_win_is_valid(origin) then
			vim.api.nvim_set_current_win(origin)
		end
	end
end

---Leaves insert mode (the neighbour may be a read-only chat), then moves. A floating box is part of its chat
---window: `<C-k>` goes to the chat, `<C-j>` to the bar of waiting bots when it is shown, the keys move from the chat.
---@param key "h"|"j"|"k"|"l"
local function move(key)
	vim.cmd.stopinsert()
	local box = vim.api.nvim_get_current_win()
	if key == "j" and float.is_float(box) and require("kcrew.ui.input.bar").enter(box) then
		return
	end
	M.move_from(box, key, box)
end

---Runs what a Normal-mode key does outside Kcrew buffers (a global mapping, else the native key).
---@param lhs string
---@param native fun()
local function global_key(lhs, native)
	for _, global in ipairs(vim.api.nvim_get_keymap("n")) do
		if global.lhs:lower() == lhs:lower() then
			if global.callback then
				return global.callback()
			end
			if global.rhs and global.rhs ~= "" then
				return vim.api.nvim_feedkeys(vim.keycode(global.rhs), global.noremap == 1 and "n" or "m", false)
			end
		end
	end
	native()
end

---`<C-j>` in a chat window: the box under it when it is open, else the usual move to the window below.
function M.down_from_chat()
	local box = float.of_chat(vim.api.nvim_get_current_win())
	if box then
		return vim.api.nvim_set_current_win(box)
	end
	global_key("<C-j>", function()
		wincmd("j")
	end)
end

---@param buf integer
---@param insert boolean
---@return integer mark Extmark where a paste of the clipboard goes: before the cursor in Insert mode, after it in Normal mode
local function mark_cursor(buf, insert)
	local row, col = unpack(vim.api.nvim_win_get_cursor(0))
	local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
	col = insert and col or math.min(col + 1, #line)
	return vim.api.nvim_buf_set_extmark(buf, PASTE, row - 1, col, { right_gravity = false })
end

---Pastes the clipboard: an image becomes an `@path` reference to a PNG file, anything else a normal paste.
---@param buf integer
---@param insert boolean Insert mode (`<C-v>`) or Normal mode (`p`)
---@param register string Register of a Normal-mode paste
---@param count integer
local function paste(buf, insert, register, count)
	local mark = mark_cursor(buf, insert)
	images.grab(function(path)
		if not vim.api.nvim_buf_is_valid(buf) then
			return
		end
		local pos = vim.api.nvim_buf_get_extmark_by_id(buf, PASTE, mark, {})
		vim.api.nvim_buf_del_extmark(buf, PASTE, mark)
		if path and pos[1] then
			local text = "@" .. path .. " "
			vim.api.nvim_buf_set_text(buf, pos[1], pos[2], pos[1], pos[2], { text })
			if vim.api.nvim_get_current_buf() == buf then
				vim.api.nvim_win_set_cursor(0, { pos[1] + 1, pos[2] + #text - (insert and 0 or 1) })
			end
			return
		end
		if path or vim.api.nvim_get_current_buf() ~= buf then
			return
		end
		if insert then
			vim.api.nvim_paste(table.concat(vim.fn.getreg("+", 1, true) --[[@as string[] ]], "\n"), true, -1)
		else
			pcall(vim.cmd.normal, { count .. '"' .. register .. "p", bang = true })
		end
	end)
end

---@param register string
---@return boolean Whether a Normal-mode paste from this register reads the system clipboard
local function from_clipboard(register)
	if register == "+" or register == "*" then
		return true
	end
	return register == '"' and vim.o.clipboard:find("unnamed") ~= nil
end

---@param buf integer
---@return string[] User messages of the chat the box belongs to, newest first, without consecutive repeats
local function history(buf)
	local id = M.identity(buf)
	local list = {}
	if not id then
		return list
	end
	local messages = chats.display(chats.get(id.key))
	for position = #messages, 1, -1 do
		local message = messages[position]
		if message.role == "user" and message.text ~= "" and message.text ~= list[#list] then
			table.insert(list, message.text)
		end
	end
	return list
end

---@param buf integer
---@param text string
local function show(buf, text)
	local lines = vim.split(text, "\n", { plain = true })
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.api.nvim_win_set_cursor(0, { #lines, #lines[#lines] })
	refresh(buf)
end

---Walks the sent messages of the chat from the first or the last line of the box, like the input of kiro-cli.
---@param buf integer
---@param step 1|-1 1 for an older message, -1 for a newer one
local function browse(buf, step)
	local state = browsing[buf]
	if not state then
		if step < 0 then
			return
		end
		local entries = history(buf)
		if #entries == 0 then
			return
		end
		state = { entries = entries, pos = 0, draft = vim.api.nvim_buf_get_lines(buf, 0, -1, false), text = "" }
		browsing[buf] = state
	end
	local pos = math.max(0, math.min(state.pos + step, #state.entries))
	if pos == state.pos then
		return
	end
	state.pos = pos
	if pos == 0 then
		browsing[buf] = nil
		return show(buf, table.concat(state.draft, "\n"))
	end
	state.text = state.entries[pos]
	show(buf, state.text)
end

---@param buf integer
---@param step 1|-1
---@param edge fun(row: integer, last: integer): boolean Whether the cursor is on the line where browsing starts
local function arrow(buf, step, edge)
	if edge(vim.fn.line("."), vim.fn.line("$")) then
		return browse(buf, step)
	end
	vim.cmd.normal({ vim.v.count1 .. (step > 0 and "k" or "j"), bang = true })
end

---Scrolls the chat an input window answers by 8 lines, the cursor of the input staying where it is. Scrolling up
---takes the cursor of the chat off its last line, where the chat follows new messages (a redraw would scroll it
---back); scrolling back down to the end puts it there again.
---@param win integer Input window
---@param direction 1|-1 1 scrolls down, -1 up
local function scroll_chat(win, direction)
	local chat_win = vim.api.nvim_win_is_valid(win) and vim.w[win].kcrew_chat_win
	if not chat_win or not vim.api.nvim_win_is_valid(chat_win) then
		return
	end
	vim.api.nvim_win_call(chat_win, function()
		pcall(vim.cmd.normal, { args = { vim.keycode(direction == 1 and "8<C-e>" or "8<C-y>") }, bang = true })
		local last = vim.fn.line("$")
		local cursor = vim.fn.line(".")
		if direction == -1 and cursor >= last then
			vim.api.nvim_win_set_cursor(0, { math.max(vim.fn.line("w0"), last - 8, 1), 0 })
		elseif direction == 1 and vim.fn.line("w$") >= last then
			vim.api.nvim_win_set_cursor(0, { last, 0 })
		end
	end)
end

---Shows the next (or previous) bot in the chat window of the box or bar you are in, and goes back to the box, now
---writing to that bot. Not `:bnext` in the box window, which Neovim maps to `]b` by default.
---@param kind "next"|"prev"
function M.switch(kind)
	local origin = vim.api.nvim_get_current_win()
	local box = require("kcrew.ui.input.bar").box_of(origin) or origin
	local chat_win = vim.w[box].kcrew_chat_win
	if not chat_win or not vim.api.nvim_win_is_valid(chat_win) then
		return
	end
	vim.cmd.stopinsert()
	vim.api.nvim_set_current_win(chat_win)
	require("kcrew.ui.chat").go(kind, function(slug)
		M.open(slug)
	end, function()
		if vim.api.nvim_win_is_valid(origin) then
			vim.api.nvim_set_current_win(origin)
		end
	end)
end

local function keymaps(buf)
	local function map(modes, lhs, fn, desc)
		vim.keymap.set(modes, lhs, fn, { buffer = buf, silent = true, noremap = true, desc = "Kcrew: " .. desc })
	end
	map("n", "]b", function()
		M.switch("next")
	end, "next bot, chat and box together")
	map("n", "[b", function()
		M.switch("prev")
	end, "previous bot, chat and box together")
	local function send()
		M.send(buf)
	end
	if require("kcrew.config").get().input.window_keys then
		for key, name in pairs(DIRECTIONS) do
			map({ "n", "i" }, "<C-" .. key .. ">", function()
				move(key)
			end, "move to the " .. name .. " window")
		end
	end
	for lhs, direction in pairs({ ["<PageDown>"] = 1, ["<PageUp>"] = -1 }) do
		vim.keymap.set({ "n", "i" }, lhs, function()
			if vim.fn.pumvisible() == 1 then
				return lhs
			end
			local win = vim.api.nvim_get_current_win()
			vim.schedule(function()
				scroll_chat(win, direction)
			end)
			return ""
		end, {
			buffer = buf,
			silent = true,
			expr = true,
			noremap = true,
			desc = "Kcrew: scroll the chat, the cursor staying here",
		})
	end
	map({ "n", "i" }, "<C-CR>", send, "send the message")
	map({ "n", "i" }, "<C-s>", send, "send the message")
	map("n", "<CR>", function()
		local id = M.identity(buf)
		if id then
			require("kcrew.ui.chat").open_menu(id.key)
		end
	end, "open the menu of the chat")
	vim.keymap.set("i", "<CR>", function()
		if vim.fn.pumvisible() == 1 then
			return "<C-y>"
		end
		vim.schedule(send)
		return ""
	end, { buffer = buf, silent = true, expr = true, desc = "Kcrew: send the message (accepts a completion first)" })
	for _, lhs in ipairs({ "<S-CR>", "<M-CR>" }) do
		vim.keymap.set("i", lhs, function()
			return "<CR>"
		end, { buffer = buf, silent = true, expr = true, noremap = true, desc = "Kcrew: new line" })
	end
	map("i", "<C-v>", function()
		paste(buf, true, "+", 1)
	end, "paste (an image of the clipboard becomes an @path)")
	vim.keymap.set("n", "p", function()
		local register, count = vim.v.register, vim.v.count1
		if not from_clipboard(register) then
			return "p"
		end
		paste(buf, false, register, count)
		return ""
	end, {
		buffer = buf,
		silent = true,
		expr = true,
		noremap = true,
		desc = "Kcrew: paste (an image of the clipboard becomes an @path)",
	})
	vim.keymap.set(
		"i",
		"<C-f>",
		"<C-x><C-u>",
		{ buffer = buf, silent = true, desc = "Kcrew: complete a project file (@path)" }
	)
	vim.keymap.set("i", "<Tab>", function()
		return vim.fn.pumvisible() == 1 and "<C-y>" or "<Tab>"
	end, { buffer = buf, silent = true, expr = true, desc = "Kcrew: accept the completion" })
	map("n", "<C-c>", function()
		local id = M.identity(buf)
		if id then
			require("kcrew.ui.chat").stop(id.key)
		end
	end, "stop the turn")
	map("n", "<Up>", function()
		arrow(buf, 1, function(row)
			return row == 1
		end)
	end, "older message (on the first line)")
	map("n", "<Down>", function()
		arrow(buf, -1, function(row, last)
			return row == last
		end)
	end, "newer message (on the last line)")
	map("n", "q", function()
		local win = vim.api.nvim_get_current_win()
		local chat_win = float.is_float(win) and vim.w[win].kcrew_chat_win
		if chat_win and vim.api.nvim_win_is_valid(chat_win) then
			vim.api.nvim_set_current_win(chat_win)
			return vim.api.nvim_win_close(win, true)
		end
		if #vim.api.nvim_tabpage_list_wins(0) > 1 then
			vim.cmd.close()
		end
	end, "close (the draft is kept)")
end

---@param line string Text before the cursor
---@return integer? start 0-based column of the `@`
---@return string? query Text typed after it
local function at_reference(line)
	local start = line:find("@[^%s@]*$")
	if not start or (start > 1 and not line:sub(start - 1, start - 1):match("%s")) then
		return nil
	end
	return start - 1, line:sub(start + 1)
end

---`completefunc` of the message box: `@` followed by the start of a path completes project files.
---@param findstart integer
---@param base string
---@return integer|table[]
function M.complete(findstart, base)
	if findstart == 1 then
		local start = at_reference(vim.api.nvim_get_current_line():sub(1, vim.fn.col(".") - 1))
		return start or -3
	end
	return files.items((base:gsub("^@", "")))
end

---@type table<integer, boolean> Boxes that wait for the list of files to open their menu
local waiting_files = {}

---Opens the file menu while an `@` and the first characters of a path are typed. While the files are being read
---the menu opens when they arrive, if the same path is still being typed.
---@param buf integer
local function auto_complete(buf)
	if vim.api.nvim_get_current_buf() ~= buf then
		return
	end
	local col = vim.api.nvim_win_get_cursor(0)[2]
	local start, query = at_reference(vim.api.nvim_get_current_line():sub(1, col))
	if not start or not query or query == "" then
		return
	end
	if not files.ready() then
		if not waiting_files[buf] then
			waiting_files[buf] = true
			files.when_ready(function()
				waiting_files[buf] = nil
				if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
					auto_complete(buf)
				end
			end)
		end
		return
	end
	vim.fn.complete(start + 1, files.items(query))
end

---@param slug string
---@return integer
local function buffer_for(slug)
	local existing = buffers[slug]
	if existing and vim.api.nvim_buf_is_valid(existing) then
		return existing
	end
	local buf = vim.api.nvim_create_buf(false, false)
	vim.api.nvim_buf_set_name(buf, M.uri(slug))
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].filetype = "kcrewinput"
	vim.bo[buf].completefunc = "v:lua.require'kcrew.ui.input'.complete"
	vim.b[buf].completion = false
	vim.bo[buf].complete = ""
	pcall(function()
		vim.bo[buf].autocomplete = false
	end)
	vim.bo[buf].completeopt = "menu,menuone,noinsert"
	vim.b[buf].kcrew_chat = require("kcrew.ui.chat").identity_of(slug)
	buffers[slug] = buf
	keymaps(buf)
	local group = vim.api.nvim_create_augroup("kcrew_input_" .. buf, { clear = true })
	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
		group = group,
		buffer = buf,
		callback = function()
			if browsing[buf] and draft(buf) ~= browsing[buf].text then
				browsing[buf] = nil
			end
			refresh(buf)
		end,
	})
	vim.api.nvim_create_autocmd("BufLeave", {
		group = group,
		buffer = buf,
		callback = function()
			browsing[buf] = nil
		end,
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = group,
		buffer = buf,
		callback = function()
			if require("kcrew.ui.focus").is_restoring() or vim.api.nvim_get_mode().mode:sub(1, 1) == "i" then
				return
			end
			local line = vim.api.nvim_get_current_line()
			vim.cmd(vim.api.nvim_win_get_cursor(0)[2] >= #line and "startinsert!" or "startinsert")
		end,
	})
	vim.api.nvim_create_autocmd({ "TextChangedI", "TextChangedP" }, {
		group = group,
		buffer = buf,
		callback = function()
			auto_complete(buf)
		end,
	})
	vim.api.nvim_create_autocmd("InsertEnter", {
		group = group,
		buffer = buf,
		callback = function()
			vim.schedule(function()
				if vim.api.nvim_buf_is_valid(buf) then
					keymaps(buf)
				end
			end)
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = group,
		buffer = buf,
		callback = function()
			if buffers[slug] == buf then
				buffers[slug] = nil
			end
			vim.schedule(M.sync)
		end,
	})
	refresh(buf)
	return buf
end

---@param win integer
---@param slug string
local function decorate(win, slug)
	if float.is_float(win) then
		return float.title(win, require("kcrew.ui.chat").title(slug))
	end
	local title = require("kcrew.ui.chat").title(slug):gsub("%%", "%%%%")
	require("kcrew.ui.window").apply(win, { winbar = "%#KcrewHeader# Message to " .. title })
end

---@param win integer Input window
---@param chat_win integer? Window of the chat it answers
local function link(win, chat_win)
	vim.w[win].kcrew_chat_win = chat_win
	if chat_win then
		vim.b[vim.api.nvim_win_get_buf(chat_win)].kcrew_input = { buf = vim.api.nvim_win_get_buf(win), win = win }
	end
end

---@param slug string
---@param tab integer
---@return integer? Window of the tab that shows the chat
local function window_of_chat(slug, tab)
	local chat = require("kcrew.ui.chat")
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
		local id = chat.identity(vim.api.nvim_win_get_buf(win))
		if id and id.key == slug then
			return win
		end
	end
end

---Keeps every input window beside the chat it answers: follows the chat window to another chat,
---moves to another window of the same chat, or closes when that chat is no longer shown.
function M.sync()
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		local id = vim.api.nvim_win_is_valid(win) and M.identity(vim.api.nvim_win_get_buf(win))
		if id then
			local tab = vim.api.nvim_win_get_tabpage(win)
			local chat_win = vim.w[win].kcrew_chat_win
			local shown = chat_win
				and vim.api.nvim_win_is_valid(chat_win)
				and require("kcrew.ui.chat").identity(vim.api.nvim_win_get_buf(chat_win))
			if not shown then
				chat_win = window_of_chat(id.key, tab)
				if not chat_win and float.is_float(win) then
					pcall(vim.api.nvim_win_close, win, true)
				elseif not chat_win and #vim.api.nvim_tabpage_list_wins(tab) == 1 then
					require("kcrew.ui.window").restore(win)
					vim.api.nvim_win_call(win, function()
						require("kcrew.ui.chat").open(id.key)
					end)
				elseif not chat_win then
					pcall(vim.api.nvim_win_close, win, true)
				else
					link(win, chat_win)
				end
			elseif shown.key ~= id.key then
				local buf = buffer_for(shown.key)
				vim.api.nvim_win_set_buf(win, buf)
				M.fit(buf)
				decorate(win, shown.key)
				link(win, chat_win)
			else
				link(win, chat_win)
			end
			if float.is_float(win) then
				M.fit(vim.api.nvim_win_get_buf(win))
			end
		end
	end
	require("kcrew.ui.chat").each_window(function(_, win)
		float.pad(vim.api.nvim_win_get_buf(win))
	end)
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		local ok, pair = pcall(vim.api.nvim_buf_get_var, buf, "kcrew_input")
		if ok and not (vim.api.nvim_win_is_valid(pair.win) and vim.api.nvim_win_get_buf(pair.win) == pair.buf) then
			vim.api.nvim_buf_del_var(buf, "kcrew_input")
		end
	end
end

---Drops the box of a chat that no longer exists.
---@param slug string
function M.release(slug)
	local buf = buffers[slug]
	if buf and vim.api.nvim_buf_is_valid(buf) then
		pcall(vim.api.nvim_buf_delete, buf, { force = true })
	end
	buffers[slug] = nil
end

local function fit_chats()
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		local buf = vim.api.nvim_win_get_buf(win)
		if M.identity(buf) then
			M.fit(buf)
		end
	end
end

vim.api.nvim_create_autocmd({ "WinResized", "VimResized", "WinNew", "TabEnter" }, {
	group = vim.api.nvim_create_augroup("kcrew_input_fit", { clear = true }),
	callback = fit_chats,
})

local scroll_fit_waits = false

---Scrolling does not change a size: the boxes are fitted once for a burst of scrolls, after it.
vim.api.nvim_create_autocmd("WinScrolled", {
	group = vim.api.nvim_create_augroup("kcrew_input_fit_scroll", { clear = true }),
	callback = function()
		if scroll_fit_waits then
			return
		end
		scroll_fit_waits = true
		vim.schedule(function()
			scroll_fit_waits = false
			fit_chats()
		end)
	end,
})

local cursor_clear_waits = false

---A cursor moved into the rows the box covers scrolls the view, once for a burst of moves, after it.
vim.api.nvim_create_autocmd("CursorMoved", {
	group = vim.api.nvim_create_augroup("kcrew_input_clear_cursor", { clear = true }),
	callback = function()
		local win = vim.api.nvim_get_current_win()
		if cursor_clear_waits or not float.of_chat(win) then
			return
		end
		cursor_clear_waits = true
		vim.schedule(function()
			cursor_clear_waits = false
			float.clear_cursor(win)
		end)
	end,
})

vim.api.nvim_create_autocmd({ "BufWinEnter", "WinClosed" }, {
	group = vim.api.nvim_create_augroup("kcrew_input_sync", { clear = true }),
	callback = function()
		vim.schedule(M.sync)
	end,
})

---@param slug string
---@param opts { draft: string? }? `draft` is added to what is already typed, for the user to read, complete and send
function M.open(slug, opts)
	images.cleanup()
	files.load()
	M.sync()
	local chat = require("kcrew.ui.chat")
	local chat_win = chat.window_for(slug)
	if not chat_win then
		chat.open(slug)
		chat_win = vim.api.nvim_get_current_win()
	end
	local buf = buffer_for(slug)
	if opts and opts.draft then
		local current = draft(buf)
		local lines = vim.split(opts.draft, "\n", { plain = true })
		if current ~= "" then
			table.insert(lines, 1, "")
			vim.api.nvim_buf_set_lines(buf, -1, -1, false, lines)
		else
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		end
		refresh(buf)
	end
	local win
	if floats() then
		win = float.of_chat(chat_win)
		if not win then
			win = float.open(chat_win, buf)
		end
	else
		for _, found in ipairs(vim.fn.win_findbuf(buf)) do
			if vim.api.nvim_win_get_tabpage(found) == vim.api.nvim_get_current_tabpage() then
				win = found
			end
		end
	end
	if win then
		vim.api.nvim_set_current_win(win)
	else
		vim.api.nvim_set_current_win(chat_win)
		vim.cmd(string.format("belowright %dsplit", M.HEIGHT))
		win = vim.api.nvim_get_current_win()
		vim.api.nvim_win_set_buf(win, buf)
		require("kcrew.ui.window").apply(win, {
			wrap = true,
			linebreak = true,
			number = false,
			relativenumber = false,
			signcolumn = require("kcrew.config").get().chat.signs and "yes:1" or "no",
			winfixheight = true,
		})
	end
	link(win, chat_win)
	decorate(win, slug)
	M.fit(buf)
	local last = vim.api.nvim_buf_line_count(buf)
	vim.api.nvim_win_set_cursor(0, { last, #(vim.api.nvim_buf_get_lines(buf, last - 1, last, false)[1] or "") })
	vim.cmd.startinsert({ bang = true })
end

function M.reset()
	buffers = {}
	browsing = {}
	require("kcrew.ui.input.bar").reset()
end

return M
