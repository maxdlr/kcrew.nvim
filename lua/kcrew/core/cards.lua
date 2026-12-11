local bus = require("kcrew.core.bus")
local cards_api = require("kcrew.api.cards")
local connection = require("kcrew.core.connection")

local M = {}

---@type table<string, KcrewCard>
local by_id = {}

---@return table<string, KcrewCard>
function M.all()
	return by_id
end

---@param id string
---@return KcrewCard?
function M.get(id)
	return by_id[id]
end

---@param cb fun(message: string?)?
function M.refresh(cb)
	local function finish(message)
		if cb then
			cb(message)
		end
	end
	connection.ensure(function(ok, reason)
		if not ok then
			return finish(reason)
		end
		cards_api.pending(function(cards, err)
			if err or not cards then
				return finish(err and err.message or "the card list is unavailable")
			end
			by_id = cards
			bus.emit("cards:updated")
			finish(nil)
		end)
	end)
end

---Declines a card that still waits for a decision. Applies nothing.
---@param card KcrewCard
---@param cb fun(ok: boolean, message: string?)
function M.decline(card, cb)
	if card.status ~= "pending" then
		return cb(false, "This card is no longer waiting for a decision.")
	end
	if connection.state() == "online_readonly" then
		return cb(false, "this gateway version is read-only for kcrew: nothing was declined")
	end
	cards_api.decline(card, function(ok, err)
		if not ok then
			return cb(false, err and err.message or "the card was not declined")
		end
		M.refresh(function() end)
		cb(true, nil)
	end)
end

function M.reset()
	by_id = {}
end

return M
