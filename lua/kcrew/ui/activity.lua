local bus = require("kcrew.core.bus")
local chats = require("kcrew.core.chats")
local config = require("kcrew.config")
local format = require("kcrew.ui.format")
local sessions = require("kcrew.core.sessions")

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_activity")
M.INLINE_NAMESPACE = vim.api.nvim_create_namespace("kcrew_activity_inline")
M.TICK_MS = 100

local FRAMES = {
	nerd = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" },
	ascii = { "|", "/", "-", "\\" },
}

---@type table<KcrewPhaseKind, string>
local GROUPS = {
	sending = "KcrewActivity",
	waiting = "KcrewActivity",
	thinking = "KcrewActivity",
	writing = "KcrewActivityWriting",
	tool = "KcrewActivityTool",
	approval = "KcrewActivityAttention",
	question = "KcrewActivityAttention",
	stopping = "KcrewActivityAttention",
}

---Phases whose loading state is drawn in the conversation, where the answer will appear.
---@type table<KcrewPhaseKind, boolean>
local INLINE = { sending = true, waiting = true, thinking = true, tool = true }

---@class KcrewIndicator
---@field buf integer
---@field win integer Float window
---@field rows integer? Lines it shows

---@type table<integer, KcrewIndicator> Indicator by chat window
local indicators = {}
local timer = nil
local started = false
local step = 0
local shown_running = 0

---@param tick integer
---@return string
local function frame_at(tick)
	local icons = FRAMES[config.get().style.icons] or FRAMES.nerd
	return icons[tick % #icons + 1]
end

---@param count integer
---@return string `2 running`
local function running_label(count)
	return string.format("%d running", count)
end

---@param seconds integer
---@return string `20s`, `1m12s`
local function clock_text(seconds)
	if seconds < 60 then
		return string.format("%ds", seconds)
	end
	return string.format("%dm%02ds", math.floor(seconds / 60), seconds % 60)
end

---@param item KcrewRunningItem
---@param opts { elapsed: boolean, title: integer }
---@return string? Empty of information (only the count is known): nil
local function entry(item, opts)
	local title = item.title ~= "" and format.truncate(item.title, opts.title) or nil
	local step = item.step and format.truncate(item.step, opts.title + 10) or nil
	local elapsed = opts.elapsed and item.started and clock_text(math.max(0, os.time() - item.started)) or nil
	local what = title and step and (title .. ": " .. step) or title or step
	if what and elapsed then
		return what .. " " .. elapsed
	end
	return what
end

---Short form, for the statusline and the title: spinner, count and the step of the first conversation.
---@return string Empty when none runs
function M.running_short()
	local items = sessions.running_items()
	if #items == 0 then
		return ""
	end
	local text = frame_at(step) .. " " .. running_label(#items)
	local first = items[1].step
	return first and (text .. ": " .. format.truncate(first, 24)) or text
end

---@param phase KcrewPhase
---@param tick integer
---@param running integer? Conversations running in the background
---@return string text
---@return string group
function M.text(phase, tick, running)
	local elapsed = phase.elapsed and (" · " .. format.elapsed(phase.elapsed)) or ""
	local background = running and running > 0 and (" · " .. running_label(running)) or ""
	return string.format(" %s %s%s%s ", frame_at(tick), format.truncate(phase.label, 50), elapsed, background),
		GROUPS[phase.kind] or "KcrewActivity"
end

---Draws the loading states in the chat itself: a spinner beside the message that is being sent, and in the place
---of the answer. Returns whether the place of the answer is drawn, which makes the floating indicator useless.
---@param buf integer
---@param slug string
---@param phase KcrewPhase?
---@param tick integer
---@return boolean
local function paint_inline(buf, slug, phase, tick)
	vim.api.nvim_buf_clear_namespace(buf, M.INLINE_NAMESPACE, 0, -1)
	local rendered = phase and require("kcrew.ui.chat").rendered(slug)
	if not phase or not rendered then
		return false
	end
	local icons = FRAMES[config.get().style.icons] or FRAMES.nerd
	local frame = icons[tick % #icons + 1]
	local drawn = false
	for _, span in ipairs(rendered.index) do
		if span.placeholder and INLINE[phase.kind] then
			local elapsed = phase.elapsed and (" · " .. format.elapsed(phase.elapsed)) or ""
			vim.api.nvim_buf_set_extmark(buf, M.INLINE_NAMESPACE, span.last - 1, 0, {
				virt_text = { { frame .. " " .. format.truncate(phase.label, 50) .. elapsed, GROUPS[phase.kind] } },
				virt_text_pos = "overlay",
				virt_text_win_col = 2,
			})
			drawn = true
		elseif span.pending and span.pending ~= "" then
			local waiting = span.pending == "sending…"
			vim.api.nvim_buf_set_extmark(buf, M.INLINE_NAMESPACE, span.first - 1, 0, {
				virt_text = {
					{ (waiting and (frame .. " ") or "") .. span.pending, waiting and "KcrewActivity" or "KcrewNotice" },
				},
				virt_text_pos = "eol",
			})
		end
	end
	return drawn
end

---@param win integer
local function close(win)
	local indicator = indicators[win]
	indicators[win] = nil
	if indicator then
		if vim.api.nvim_win_is_valid(indicator.win) then
			pcall(vim.api.nvim_win_close, indicator.win, true)
		end
		if vim.api.nvim_buf_is_valid(indicator.buf) then
			pcall(vim.api.nvim_buf_delete, indicator.buf, { force = true })
		end
		M.reserve(win)
	end
end

---@param win integer Chat window
---@return boolean Whether a strip of the chat window is drawn: the message box leaves room for it
function M.shown(win)
	return indicators[win] ~= nil
end

---@param win integer Chat window
---@return integer Rows of the strip of the chat window, none when it shows none
function M.rows(win)
	local indicator = indicators[win]
	return indicator and indicator.rows or 0
end

---Lines of the strip, at most this many: one per conversation, the last one `+N more` when they do not fit.
M.MAX_LINES = 5

---@param owner string? Key of the chat whose conversations are listed (its workers); nil for all
---@param width integer Display columns of a line
---@param room integer Lines left for them
---@return string[] One line per running conversation, the oldest turn first; empty when none runs
function M.running_lines(owner, width, room)
	local items = sessions.running_items(owner)
	if #items == 0 or room < 1 then
		return {}
	end
	local shown = #items > room and room - 1 or #items
	local lines = {}
	for index = 1, shown do
		local text = entry(items[index], { elapsed = true, title = 40 }) or "running"
		table.insert(lines, " " .. format.truncate(frame_at(step) .. " " .. text, width - 1))
	end
	if #items > shown then
		table.insert(
			lines,
			" " .. format.truncate(string.format("%s +%d more running", frame_at(step), #items - shown), width - 1)
		)
	end
	return lines
end

---Tells the message box that floats over a chat window to leave (or give back) the row of the indicator.
---@param win integer Chat window
function M.reserve(win)
	if vim.api.nvim_win_is_valid(win) then
		require("kcrew.ui.input.float").pad(vim.api.nvim_win_get_buf(win))
	end
end

---@param win integer Chat window
---@return integer Rows between the indicator and the bottom of the chat window: those the message box covers
local function lift_of(win)
	local box = require("kcrew.ui.input.float").of_chat(win)
	return box and (vim.api.nvim_win_get_height(box) + 1 + require("kcrew.ui.input.bar").rows(box)) or 0
end

---Draws the strip above the message box, as wide as the chat window, one line per entry.
---@param win integer Chat window
---@param lines { text: string, group: string }[]
local function show(win, lines)
	local lift = lift_of(win)
	local height = vim.api.nvim_win_get_height(win)
	local available = vim.api.nvim_win_get_width(win)
	if #lines == 0 or height < 2 + lift + #lines or available < 10 then
		return close(win)
	end
	local config = {
		relative = "win",
		win = win,
		row = height - lift - #lines,
		col = 0,
		width = available,
		height = #lines,
	}
	local indicator = indicators[win]
	local created = false
	if not indicator or not vim.api.nvim_win_is_valid(indicator.win) or not vim.api.nvim_buf_is_valid(indicator.buf) then
		close(win)
		local buf = vim.api.nvim_create_buf(false, true)
		vim.bo[buf].bufhidden = "wipe"
		local float = vim.api.nvim_open_win(
			buf,
			false,
			vim.tbl_extend("force", config, {
				style = "minimal",
				focusable = false,
				zindex = require("kcrew.ui.input.float").zindex(win),
				noautocmd = true,
			})
		)
		indicator = { buf = buf, win = float }
		indicators[win] = indicator
		created = true
	end
	vim.api.nvim_win_set_config(indicator.win, config)
	local texts = vim.tbl_map(function(line)
		return line.text
	end, lines)
	vim.api.nvim_buf_set_lines(indicator.buf, 0, -1, false, texts)
	vim.api.nvim_buf_clear_namespace(indicator.buf, M.NAMESPACE, 0, -1)
	for row, line in ipairs(lines) do
		vim.api.nvim_buf_set_extmark(indicator.buf, M.NAMESPACE, row - 1, 0, {
			end_col = #line.text,
			hl_group = line.group,
		})
	end
	local grew = indicator.rows ~= #lines
	indicator.rows = #lines
	if created or grew then
		M.reserve(win)
	end
end

---@return boolean True when at least one chat shows an indicator
function M.paint()
	step = step + 1
	local seen = {}
	local running = sessions.running_count()
	local busy = running > 0
	require("kcrew.ui.chat").each_window(function(slug, win)
		local chat = chats.get(slug)
		local phase = chats.phase(chat)
		local inline = paint_inline(vim.api.nvim_win_get_buf(win), slug, phase, step)
		busy = busy or phase ~= nil
		local lines = {}
		if phase and not inline then
			local text, group = M.text(phase, step)
			table.insert(lines, { text = text, group = group })
		end
		local width = vim.api.nvim_win_get_width(win) - 1
		local owner = chat.slot_key or slug
		for _, text in ipairs(M.running_lines(owner, width, M.MAX_LINES - #lines)) do
			table.insert(lines, { text = text, group = "KcrewRunning" })
		end
		if #lines > 0 then
			seen[win] = true
			show(win, lines)
		end
	end)
	if running > 0 or shown_running > 0 then
		pcall(vim.cmd.redrawstatus)
	end
	shown_running = running
	for win in pairs(vim.deepcopy(indicators)) do
		if not seen[win] then
			close(win)
		end
	end
	return busy
end

local function stop_timer()
	if timer then
		timer:stop()
		timer:close()
		timer = nil
	end
end

---Starts the animation if a chat is busy; it stops by itself when nothing is going on.
function M.refresh()
	if timer then
		return
	end
	if not M.paint() then
		return
	end
	timer = assert(vim.uv.new_timer())
	timer:start(
		M.TICK_MS,
		M.TICK_MS,
		vim.schedule_wrap(function()
			if not M.paint() then
				stop_timer()
			end
		end)
	)
end

---Listens to the events that can start an activity. Safe to call again.
function M.start()
	if started then
		return
	end
	started = true
	for _, event in ipairs({ "chat:phase", "chat:receipt", "chat:updated", "sessions:running" }) do
		bus.on(event, function()
			M.refresh()
		end)
	end
end

function M.reset()
	stop_timer()
	for win in pairs(vim.deepcopy(indicators)) do
		close(win)
	end
	started, step, shown_running = false, 0, 0
end

return M
