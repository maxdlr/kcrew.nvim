local app = require("kcrew.api.app")
local bus = require("kcrew.core.bus")
local connection = require("kcrew.core.connection")
local members = require("kcrew.api.members")

local M = {}

---@type { list: KcrewBot[], loaded_at: integer? }
local state = { list = {}, loaded_at = nil }

---@return KcrewBot[]
function M.list()
	return state.list
end

---@return integer?
function M.loaded_at()
	return state.loaded_at
end

---@param cb fun(bots: KcrewBot[]?, message: string?)
function M.refresh(cb)
	local function load()
		members.list(function(bots, err)
			if err or not bots then
				return cb(nil, err and err.message or "the bot list is unavailable")
			end
			state.list = bots
			state.loaded_at = os.time()
			bus.emit("bots:updated", bots)
			cb(bots, nil)
		end)
	end

	local current = connection.state()
	if current == "online" or current == "online_readonly" then
		return load()
	end
	connection.connect(function(snapshot)
		if snapshot.state == "online" or snapshot.state == "online_readonly" then
			return load()
		end
		cb(nil, connection.describe())
	end, { silent = true })
end

---@param slots table<string, KcrewSlotState> Decoded `slots` frame
function M.apply_slots(slots)
	if #state.list == 0 then
		return
	end
	members.join(state.list, slots)
	bus.emit("bots:updated", state.list)
end

---@param slug string
function M.mark_read(slug)
	for _, bot in ipairs(state.list) do
		if bot.slug == slug and bot.unread then
			bot.unread = false
			bus.emit("bots:updated", state.list)
		end
	end
end

---@param slug string
---@param bot_state KcrewBotState
function M.mark(slug, bot_state)
	for _, bot in ipairs(state.list) do
		if bot.slug == slug then
			bot.state = bot_state
			bus.emit("bots:updated", state.list)
		end
	end
end

---@return KcrewBot[] Stable order for navigation: by display name
function M.ordered()
	local sorted = vim.list_slice(M.list())
	table.sort(sorted, function(a, b)
		return a.display:lower() < b.display:lower()
	end)
	return sorted
end

---@param bot KcrewBot
---@return boolean
local function waiting(bot)
	return bot.state == "approval" or bot.state == "question" or bot.unread
end

---@param slug string?
---@param direction 1|-1
---@return KcrewBot? The bot after (or before) `slug`, wrapping around; nil when there is no other bot
function M.neighbor(slug, direction)
	local list = M.ordered()
	if #list == 0 or (#list == 1 and list[1].slug == slug) then
		return nil
	end
	local position
	for index, bot in ipairs(list) do
		if bot.slug == slug then
			position = index
		end
	end
	if not position then
		return direction > 0 and list[1] or list[#list]
	end
	return list[(position - 1 + direction) % #list + 1]
end

---@param slug string?
---@return KcrewBot? The next bot, after `slug` in navigation order, that needs attention (approval, question, unread)
function M.next_waiting(slug)
	local list = M.ordered()
	local start = 0
	for index, bot in ipairs(list) do
		if bot.slug == slug then
			start = index
		end
	end
	for offset = 1, #list do
		local bot = list[(start + offset - 1) % #list + 1]
		if bot.slug ~= slug and waiting(bot) then
			return bot
		end
	end
	return nil
end

---@param bot KcrewBot
---@param cb fun(ok: boolean?, message: string?)
function M.open_in_app(bot, cb)
	app.open_member(bot.name, function(ok, err)
		cb(ok, err and err.message or nil)
	end)
end

function M.reset()
	state = { list = {}, loaded_at = nil }
end

return M
