local bots = require("kcrew.core.bots")
local bus = require("kcrew.core.bus")
local chats = require("kcrew.core.chats")
local config = require("kcrew.config")
local connection = require("kcrew.core.connection")
local notify = require("kcrew.notify").notify

local M = {}

M.now = os.time
M.SPAM_WINDOW_S = 10

---@type table<string, KcrewBotState>
local previous = {}
---@type table<string, integer>
local last_sent = {}
local muted_until = 0
local started = false
local snapshot_taken = false

---@return boolean
function M.muted()
	return config.get().notify.mute or M.now() < muted_until
end

---@param seconds integer? Nil or 0 lifts the mute
function M.mute(seconds)
	muted_until = seconds and seconds > 0 and (M.now() + seconds) or 0
end

---@return integer? Seconds left, when muted by a duration
function M.mute_left()
	local left = muted_until - M.now()
	return left > 0 and left or nil
end

---@param text string `30s`, `10m`, `2h` or `off`
---@return integer? seconds
---@return string? err
function M.parse_duration(text)
	if text == "off" then
		return 0, nil
	end
	local amount, unit = text:match("^(%d+)([smh])$")
	if not amount then
		return nil, "expected a duration such as 30m, 2h, 45s, or `off`"
	end
	local factor = ({ s = 1, m = 60, h = 3600 })[unit]
	return tonumber(amount) * factor, nil
end

---@class KcrewPresenceCounts
---@field busy integer
---@field approval integer
---@field question integer
---@field unread integer

---@return KcrewPresenceCounts
function M.counts()
	local counts = { busy = 0, approval = 0, question = 0, unread = 0 }
	for _, bot in ipairs(bots.list()) do
		if bot.state == "busy" then
			counts.busy = counts.busy + 1
		elseif bot.state == "approval" then
			counts.approval = counts.approval + 1
		elseif bot.state == "question" then
			counts.question = counts.question + 1
		end
		if bot.unread then
			counts.unread = counts.unread + 1
		end
	end
	return counts
end

---@return string Text for a statusline: empty when everything is calm
function M.statusline()
	if connection.state() == "offline" then
		return "kcrew ✗"
	end
	local counts = M.counts()
	local parts = {}
	if counts.busy > 0 then
		table.insert(parts, string.format("● %d busy", counts.busy))
	end
	if counts.approval > 0 then
		table.insert(parts, string.format("! %d", counts.approval))
	end
	if counts.question > 0 then
		table.insert(parts, string.format("? %d", counts.question))
	end
	if counts.unread > 0 then
		table.insert(parts, string.format("✉ %d", counts.unread))
	end
	if #parts == 0 then
		return ""
	end
	return "kcrew " .. table.concat(parts, " ")
end

---@param slug string
---@return string
local function display(slug)
	for _, bot in ipairs(bots.list()) do
		if bot.slug == slug then
			return bot.display
		end
	end
	return slug
end

---@param slug string
---@param kind string
---@param flag boolean Whether the user wants this kind of notification
---@param text string Never message content
---@param level integer
local function toast(slug, kind, flag, text, level)
	if not flag or M.muted() then
		return
	end
	local key = slug .. ":" .. kind
	local now = M.now()
	if last_sent[key] and now - last_sent[key] < M.SPAM_WINDOW_S then
		return
	end
	last_sent[key] = now
	notify("Bots", text, level)
end

---@param list KcrewBot[]
local function on_bots(list)
	local options = config.get().notify
	for _, bot in ipairs(list) do
		local before = previous[bot.slug]
		if snapshot_taken and before ~= bot.state then
			if bot.state == "approval" then
				toast(
					bot.slug,
					"approval",
					options.approval,
					bot.display .. " is waiting for your approval.",
					vim.log.levels.WARN
				)
			elseif bot.state == "question" then
				toast(bot.slug, "question", options.question, bot.display .. " has a question for you.", vim.log.levels.WARN)
			end
		end
		previous[bot.slug] = bot.state
	end
	snapshot_taken = true
	vim.schedule(function()
		pcall(vim.cmd.redrawstatus)
	end)
end

---@param slug string
local function on_done(slug)
	local chat = chats.get(slug)
	if chat.visible and chat.visible() then
		return
	end
	toast(slug, "reply", config.get().notify.reply, display(slug) .. " replied.", vim.log.levels.INFO)
end

---@param state KcrewLiveState
---@param before KcrewLiveState
local function on_live(state, before)
	if state == "degraded" and before ~= "degraded" then
		toast(
			"live",
			"down",
			true,
			"Live updates are down: reading by polling until the gateway is back.",
			vim.log.levels.WARN
		)
	elseif state == "open" and before == "degraded" then
		toast("live", "up", true, "Live updates are back.", vim.log.levels.INFO)
	end
end

---Subscribes to the events. Safe to call again.
function M.start()
	if started then
		return
	end
	started = true
	bus.on("bots:updated", on_bots)
	bus.on("chat:done", on_done)
	bus.on("live:state", on_live)
end

function M.reset()
	previous, last_sent, muted_until = {}, {}, 0
	started, snapshot_taken = false, false
	M.now = os.time
end

return M
