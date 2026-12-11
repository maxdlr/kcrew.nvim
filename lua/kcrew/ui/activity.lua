local bus = require("kcrew.core.bus")
local chats = require("kcrew.core.chats")
local config = require("kcrew.config")
local format = require("kcrew.ui.format")

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_activity")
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

---@class KcrewIndicator
---@field buf integer
---@field win integer Float window

---@type table<integer, KcrewIndicator> Indicator by chat window
local indicators = {}
local timer = nil
local started = false
local step = 0

---@param phase KcrewPhase
---@return string text
---@return string group
function M.text(phase, tick)
	local icons = FRAMES[config.get().style.icons] or FRAMES.nerd
	local frame = icons[tick % #icons + 1]
	local elapsed = phase.elapsed and (" · " .. format.elapsed(phase.elapsed)) or ""
	return string.format(" %s %s%s ", frame, format.truncate(phase.label, 50), elapsed),
		GROUPS[phase.kind] or "KcrewActivity"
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
	end
end

---@param win integer Chat window
---@param text string
---@param group string
local function show(win, text, group)
	local width = vim.fn.strdisplaywidth(text)
	local height = vim.api.nvim_win_get_height(win)
	local available = vim.api.nvim_win_get_width(win)
	if height < 3 or available < width + 2 then
		return close(win)
	end
	local indicator = indicators[win]
	if not indicator or not vim.api.nvim_win_is_valid(indicator.win) or not vim.api.nvim_buf_is_valid(indicator.buf) then
		close(win)
		local buf = vim.api.nvim_create_buf(false, true)
		vim.bo[buf].bufhidden = "wipe"
		local float = vim.api.nvim_open_win(buf, false, {
			relative = "win",
			win = win,
			row = height - 1,
			col = available - width - 1,
			width = width,
			height = 1,
			style = "minimal",
			focusable = false,
			zindex = 40,
			noautocmd = true,
		})
		indicator = { buf = buf, win = float }
		indicators[win] = indicator
	end
	vim.api.nvim_win_set_config(indicator.win, {
		relative = "win",
		win = win,
		row = height - 1,
		col = available - width - 1,
		width = width,
		height = 1,
	})
	vim.api.nvim_buf_set_lines(indicator.buf, 0, -1, false, { text })
	vim.api.nvim_buf_clear_namespace(indicator.buf, M.NAMESPACE, 0, -1)
	vim.api.nvim_buf_set_extmark(indicator.buf, M.NAMESPACE, 0, 0, { end_col = #text, hl_group = group })
end

---@return boolean True when at least one chat shows an indicator
function M.paint()
	step = step + 1
	local seen, busy = {}, false
	require("kcrew.ui.chat").each_window(function(slug, win)
		local phase = chats.phase(chats.get(slug))
		if phase then
			busy = true
			seen[win] = true
			local text, group = M.text(phase, step)
			show(win, text, group)
		end
	end)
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
	for _, event in ipairs({ "chat:phase", "chat:receipt", "chat:updated" }) do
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
	started, step = false, 0
end

return M
