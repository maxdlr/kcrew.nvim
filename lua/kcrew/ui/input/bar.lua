local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_input_bar")

---Top border only, like the box: it carries the title.
local BORDER = { "", "─", "", "", "", "", "", "" }

---Rows the bar takes under the box: its border and its line.
M.ROWS = 2

---@type table<string, integer> Order of the reasons, most urgent first
local URGENCY = { approval = 1, question = 2, unread = 3 }

---@type table<string, string>

---@class KcrewBarItem
---@field slug string
---@field first integer 0-based first byte of the chip
---@field last integer 0-based byte after the chip

---@class KcrewBar
---@field win integer
---@field buf integer
---@field items KcrewBarItem[]

---@type table<integer, KcrewBar> Bar of each box window
local bars = {}

---@param bot KcrewBot
---@return string? reason
local function reason_of(bot)
	if bot.state == "approval" or bot.state == "question" then
		return bot.state
	end
	return bot.unread and "unread" or nil
end

---@param box integer
---@return string? slug Bot or conversation the box writes to
local function slug_of(box)
	local id = require("kcrew.ui.input").identity(vim.api.nvim_win_get_buf(box))
	return id and id.key or nil
end

---@param except string? Bot left out: the one the box writes to, already in front of you
---@return { bot: KcrewBot, reason: string }[] The bots that wait for you, most urgent first
function M.waiting(except)
	local list = {}
	for _, bot in ipairs(require("kcrew.core.bots").ordered()) do
		local reason = reason_of(bot)
		if reason and bot.slug ~= except then
			table.insert(list, { bot = bot, reason = reason })
		end
	end
	table.sort(list, function(a, b)
		return URGENCY[a.reason] < URGENCY[b.reason]
	end)
	return list
end

---@param box integer
---@return integer Rows the bar takes under this box: none when it is off or no other bot waits
function M.rows(box)
	if not require("kcrew.config").get().input.bots_bar then
		return 0
	end
	return #M.waiting(slug_of(box)) > 0 and M.ROWS or 0
end

---@param count integer
---@param word string
---@return string
local function plural(count, word)
	return string.format("%d %s%s", count, word, count == 1 and "" or "s")
end

---@param waiting { bot: KcrewBot, reason: string }[]
---@param width integer
---@return string line
---@return KcrewBarItem[] items
---@return { first: integer, last: integer, group: string }[] marks
function M.layout(waiting, width)
	local line, items, marks = "", {}, {}
	for position, entry in ipairs(waiting) do
		local chip = string.format("[ %s - %s ]", entry.bot.display, entry.reason)
		local rest = #waiting - position
		local more = rest > 0 and string.format("  +%d", rest) or ""
		local start = line == "" and 1 or #line + 2
		if vim.api.nvim_strwidth(line) + 2 + vim.api.nvim_strwidth(chip) + #more > width and line ~= "" then
			line = line .. string.format("  +%d", #waiting - position + 1)
			break
		end
		line = (line == "" and " " or line .. "  ") .. chip
		table.insert(items, { slug = entry.bot.slug, first = start, last = #line })
		table.insert(marks, { first = start, last = #line, group = require("kcrew.ui.highlights").for_bot(entry.bot.slug) })
	end
	return line, items, marks
end

---@param waiting integer
---@return string
local function title(waiting)
	local parts = { " Bots", plural(waiting, "bot") .. " waiting" }
	local running = require("kcrew.core.sessions").running_count()
	if running > 0 then
		table.insert(parts, plural(running, "session") .. " running")
	end
	return table.concat(parts, " - ") .. " "
end

---@param box integer
function M.close(box)
	local bar = bars[box]
	bars[box] = nil
	if bar and vim.api.nvim_win_is_valid(bar.win) then
		pcall(vim.api.nvim_win_close, bar.win, true)
	end
end

---@param box integer
---@return integer? The window of the bar under this box
function M.of_box(box)
	local bar = bars[box]
	return bar and vim.api.nvim_win_is_valid(bar.win) and bar.win or nil
end

---@param win integer
---@return integer? box The box whose bar this window is
function M.box_of(win)
	for box, bar in pairs(bars) do
		if bar.win == win then
			return box
		end
	end
end

---@param win integer Bar window
---@return KcrewBarItem? item Chip under the cursor
local function item_at(win)
	local box = M.box_of(win)
	local col = vim.api.nvim_win_get_cursor(win)[2]
	for _, item in ipairs(box and bars[box].items or {}) do
		if col >= item.first and col < item.last then
			return item
		end
	end
end

---@param win integer Bar window
---@param direction 1|-1
local function step(win, direction)
	local box = M.box_of(win)
	local items = box and bars[box].items or {}
	if #items == 0 then
		return
	end
	local current = item_at(win)
	local position = 1
	for index, item in ipairs(items) do
		if item == current then
			position = (index - 1 + direction) % #items + 1
		end
	end
	vim.api.nvim_win_set_cursor(win, { 1, items[position].first })
end

---@param win integer Bar window
local function open_item(win)
	local box = M.box_of(win)
	local item = item_at(win)
	local chat_win = box and vim.w[box].kcrew_chat_win
	if not item or not chat_win or not vim.api.nvim_win_is_valid(chat_win) then
		return
	end
	vim.api.nvim_set_current_win(chat_win)
	require("kcrew.ui.chat").open(item.slug)
	require("kcrew.ui.input").open(item.slug)
end

---@param win integer Bar window
local function back_to_box(win)
	local box = M.box_of(win)
	if box and vim.api.nvim_win_is_valid(box) then
		vim.api.nvim_set_current_win(box)
	end
end

---@param buf integer
local function keymaps(buf)
	local function map(lhs, fn, desc)
		vim.keymap.set("n", lhs, function()
			fn(vim.api.nvim_get_current_win())
		end, { buffer = buf, nowait = true, silent = true, desc = "Kcrew bar: " .. desc })
	end
	for _, lhs in ipairs({ "<Tab>", "l", "<Right>", "w", "e" }) do
		map(lhs, function(win)
			step(win, 1)
		end, "next bot")
	end
	for _, lhs in ipairs({ "<S-Tab>", "h", "<Left>", "b", "ge" }) do
		map(lhs, function(win)
			step(win, -1)
		end, "previous bot")
	end
	map("<CR>", open_item, "open this bot")
	map("B", function()
		require("kcrew").bots()
	end, "list of the bots")
	map("]b", function()
		require("kcrew.ui.input").switch("next")
	end, "next bot")
	map("[b", function()
		require("kcrew.ui.input").switch("prev")
	end, "previous bot")
	for _, lhs in ipairs({ "q", "<Esc>", "<C-k>" }) do
		map(lhs, back_to_box, "back to the message box")
	end
	for _, key in ipairs({ "h", "j", "l" }) do
		map("<C-" .. key .. ">", function(win)
			local box = M.box_of(win)
			require("kcrew.ui.input").move_from(box, key, win)
		end, "move to the window " .. ({ h = "left", j = "below", l = "right" })[key])
	end
end

---@param box integer
---@return KcrewBar
local function create(box)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].filetype = "kcrewbar"
	keymaps(buf)
	local win = vim.api.nvim_open_win(buf, false, {
		relative = "editor",
		row = 0,
		col = 0,
		width = 1,
		height = 1,
		style = "minimal",
		border = BORDER,
		focusable = true,
		noautocmd = true,
	})
	require("kcrew.ui.window").apply(win, { wrap = false, cursorline = false })
	local bar = { win = win, buf = buf, items = {} }
	bars[box] = bar
	return bar
end

---Draws the bar under a box, or closes it when no other bot waits. Never moves the cursor out of the bar.
---@param box integer
function M.place(box)
	local chat_win = vim.api.nvim_win_is_valid(box) and vim.w[box].kcrew_chat_win
	if not chat_win or not vim.api.nvim_win_is_valid(chat_win) or M.rows(box) == 0 then
		return M.close(box)
	end
	local waiting = M.waiting(slug_of(box))
	local bar = bars[box]
	if not bar or not vim.api.nvim_win_is_valid(bar.win) or not vim.api.nvim_buf_is_valid(bar.buf) then
		M.close(box)
		bar = create(box)
	end
	local width = math.max(1, vim.api.nvim_win_get_width(chat_win))
	local line, items, marks = M.layout(waiting, width)
	bar.items = items
	vim.bo[bar.buf].modifiable = true
	vim.api.nvim_buf_set_lines(bar.buf, 0, -1, false, { line })
	vim.bo[bar.buf].modifiable = false
	vim.api.nvim_buf_clear_namespace(bar.buf, M.NAMESPACE, 0, -1)
	for _, mark in ipairs(marks) do
		vim.api.nvim_buf_set_extmark(bar.buf, M.NAMESPACE, 0, mark.first, { end_col = mark.last, hl_group = mark.group })
	end
	vim.api.nvim_win_set_config(bar.win, {
		relative = "win",
		win = chat_win,
		row = math.max(0, vim.api.nvim_win_get_height(chat_win) - M.ROWS),
		col = 0,
		width = width,
		height = 1,
		zindex = require("kcrew.ui.input.float").zindex(chat_win),
		title = { { title(#waiting), "FloatTitle" } },
		title_pos = "left",
	})
	local border = require("honcho.highlight").border(require("kcrew.ui.menus").border_color())
	if border then
		require("kcrew.ui.window").apply(bar.win, { winhighlight = border })
	end
	if vim.api.nvim_get_current_win() == bar.win and not item_at(bar.win) and items[1] then
		vim.api.nvim_win_set_cursor(bar.win, { 1, items[1].first })
	end
end

---@param box integer
---@return boolean Whether the box has a bar it can enter
function M.enter(box)
	local win = M.of_box(box)
	if not win then
		return false
	end
	vim.cmd.stopinsert()
	vim.api.nvim_set_current_win(win)
	if not item_at(win) and bars[box].items[1] then
		vim.api.nvim_win_set_cursor(win, { 1, bars[box].items[1].first })
	end
	return true
end

---Fits every box again: the bar appears, changes or goes away, and the box moves above it.
local function refresh()
	local input = require("kcrew.ui.input")
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		if require("kcrew.ui.input.float").is_float(win) then
			input.fit(vim.api.nvim_win_get_buf(win))
		end
	end
	for box in pairs(vim.deepcopy(bars)) do
		if not vim.api.nvim_win_is_valid(box) then
			M.close(box)
		end
	end
end

---Subscribes to the bot and session events. Safe to call again.
function M.start()
	if M.started then
		return
	end
	M.started = true
	local bus = require("kcrew.core.bus")
	for _, event in ipairs({ "bots:updated", "sessions:updated", "sessions:running" }) do
		bus.on(event, function()
			vim.schedule(refresh)
		end)
	end
	vim.api.nvim_create_autocmd("WinClosed", {
		group = vim.api.nvim_create_augroup("kcrew_input_bar", { clear = true }),
		callback = function(args)
			local closed = tonumber(args.match)
			if closed and bars[closed] then
				vim.schedule(function()
					M.close(closed)
				end)
			end
		end,
	})
end

function M.reset()
	for box in pairs(vim.deepcopy(bars)) do
		M.close(box)
	end
	M.started = false
end

M.refresh = refresh

return M
