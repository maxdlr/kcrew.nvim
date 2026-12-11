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
