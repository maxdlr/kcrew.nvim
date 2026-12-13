local api = require("kcrew.api.dashboard")
local bus = require("kcrew.core.bus")
local cards = require("kcrew.core.cards")
local chats = require("kcrew.core.chats")
local connection = require("kcrew.core.connection")
local inspect_api = require("kcrew.api.inspect")

local M = {}

---@class KcrewDashboardData
---@field goals KcrewGoals?
---@field goals_error string?
---@field board KcrewBoard? Nothing when the chat of the bot keeps no work ledger
---@field board_error string?
---@field activity KcrewActivityEntry[]
---@field loaded_at integer

---@class KcrewWaiting
---@field approval KcrewApproval?
---@field question KcrewQuestionCard?
---@field cards KcrewCard[] Cards of the chat of the bot that wait for a decision

---Everything that waits for the person, from what is already in memory: no request.
---@param bot KcrewBot
---@return KcrewWaiting
function M.waiting(bot)
	local chat = chats.get(bot.slug)
	local slot_key = bot.slot_key or chat.slot_key
	local pending = {}
	for _, card in pairs(cards.all()) do
		if card.status == "pending" and slot_key and card.slot_key == slot_key then
			table.insert(pending, card)
		end
	end
	table.sort(pending, function(a, b)
		return a.id < b.id
	end)
	return { approval = chat.approval, question = chat.question, cards = pending }
end

---@alias KcrewOutcomeTone "done"|"rejected"|"dropped"|"progress"|"blocked"

---@class KcrewOutcome
---@field word string Plain word shown for the item
---@field tone KcrewOutcomeTone
---@field delivered boolean Closed with its work delivered (counts in the progress bar)

---Last report of the worker: the newest `report` event, else the status the ledger keeps.
---@param item KcrewBoardItem
---@return string
local function last_report(item)
	local status = item.status
	for _, event in ipairs(item.events) do
		if event.kind == "report" and event.status ~= "" then
			status = event.status
		end
	end
	return status
end

---Plain words for the fields of an item. An item closed as `abandoned` whose worker reported `done`
---was delivered: the ledger was only tidied up.
---@param item KcrewBoardItem
---@return KcrewOutcome
function M.outcome(item)
	if item.state == "accepted" then
		return { word = "accepted", tone = "done", delivered = true }
	end
	if item.state == "rejected" then
		return { word = "rejected", tone = "rejected", delivered = false }
	end
	if item.state == "abandoned" then
		if last_report(item) == "done" then
			return { word = "delivered", tone = "done", delivered = true }
		end
		return { word = "dropped", tone = "dropped", delivered = false }
	end
	local status = last_report(item)
	if item.awaits_person or status == "question" then
		return { word = "needs you", tone = "blocked", delivered = false }
	end
	if status == "blocked" then
		return { word = "blocked", tone = "blocked", delivered = false }
	end
	return { word = "in progress", tone = "progress", delivered = false }
end

---@param item KcrewBoardItem
---@return integer? ts Time of the newest event
function M.last_ts(item)
	local newest
	for _, event in ipairs(item.events) do
		if event.ts and (not newest or event.ts > newest) then
			newest = event.ts
		end
	end
	return newest
end

---Newest first; an item without event keeps its place in the ledger, which lists the oldest first.
---@param items KcrewBoardItem[]
---@return KcrewBoardItem[]
function M.newest_first(items)
	local order = {}
	for index, item in ipairs(items) do
		table.insert(order, { item = item, ts = M.last_ts(item) or 0, index = index })
	end
	table.sort(order, function(a, b)
		if a.ts ~= b.ts then
			return a.ts > b.ts
		end
		return a.index > b.index
	end)
	return vim.tbl_map(function(entry)
		return entry.item
	end, order)
end

---@param items KcrewBoardItem[]
---@return integer delivered
---@return integer total
function M.closed(items)
	local delivered = 0
	for _, item in ipairs(items) do
		if M.outcome(item).delivered then
			delivered = delivered + 1
		end
	end
	return delivered, #items
end

---Reads what the Goals tab and the work board of the app show, in three requests that do not wait for each other.
---@param bot KcrewBot
---@param cb fun(data: KcrewDashboardData?, message: string?)
function M.load(bot, cb)
	connection.ensure(function(ok, reason)
		if not ok then
			return cb(nil, reason)
		end
		local data = { activity = {}, loaded_at = os.time() }
		local left = 3
		local function done()
			left = left - 1
			if left == 0 then
				cb(data, nil)
			end
		end
		inspect_api.read("goals", bot, function(goals, err)
			data.goals, data.goals_error = goals, err and err.message or nil
			done()
		end)
		inspect_api.read("activity", bot, function(entries)
			data.activity = entries or {}
			done()
		end)
		local conductor = bot.slot_key or chats.get(bot.slug).slot_key
		if not conductor then
			return done()
		end
		api.board(conductor, function(board, err)
			data.board, data.board_error = board, err and err.message or nil
			done()
		end)
	end)
end

---Tells the buffer to redraw when something that waits for the person changes, and to read again when a turn ends.
---@param slug string
---@param on_waiting fun()
---@param on_turn_end fun()
---@return fun() stop
function M.follow(slug, on_waiting, on_turn_end)
	local stops = {
		bus.on("cards:updated", on_waiting),
		bus.on("chat:updated", function(updated)
			if updated == slug then
				on_waiting()
			end
		end),
		bus.on("chat:done", function(done)
			if done == slug then
				on_turn_end()
			end
		end),
	}
	return function()
		for _, stop in ipairs(stops) do
			stop()
		end
	end
end

return M
