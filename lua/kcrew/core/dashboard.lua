local api = require("kcrew.api.dashboard")
local artifacts = require("kcrew.api.artifacts")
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
---@field page KcrewPage? The fields of the page of the bot in the app; nothing when it has none
---@field page_error string?
---@field page_loading boolean? The page is still being read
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

---@class KcrewPageList
---@field key string
---@field text string Items joined, or the count of a nested array

---@class KcrewPageRow
---@field title string
---@field id string? `#1576`, `repo#1576` or the id of the row
---@field tags string[] Up to four short status words
---@field bar string? Tiny bar of a percentage
---@field ts integer? Time of the last change
---@field group string?
---@field order number?
---@field url string?
---@field lists KcrewPageList[] Nested arrays: short lists of strings (`failing`) or a count
---@field raw table

local TITLE_KEYS = { "title", "name", "label", "key", "text", "task", "subject" }
local ID_KEYS = { "number", "id", "key" }
local STATUS_KEYS = { "state", "status", "enabled", "review", "ci", "merge", "env", "draft", "size", "author", "owner" }
local ON_OFF = { enabled = true, active = true, on = true, live = true, public = true }
local SKIPPED = { group = true, order = true, repo = true }
local PERCENT_KEYS = { "pct", "percent", "rollout", "progress" }
local WORD_MAX = 16
local MAX_TAGS = 4
local BAR_CELLS = 6

---`my_prs` -> `My prs`
---@param name string
---@return string
function M.humanize(name)
	local words = name:gsub("[_%-]+", " ")
	return (words:gsub("^%l", string.upper))
end

---@param value any
---@return string?
local function scalar(value)
	if type(value) == "string" and value ~= "" then
		return value
	end
	if type(value) == "number" then
		return tostring(value)
	end
	return nil
end

---@param value any
---@return boolean
local function is_object(value)
	return type(value) == "table" and next(value) ~= nil and not vim.islist(value)
end

---@param value any
---@return boolean
local function is_web(value)
	return type(value) == "string" and value:match("^https?://%S+$") ~= nil
end

---@param key string
---@return boolean
local function is_url_key(key)
	return key:lower():find("url", 1, true) ~= nil or key == "link" or key == "href"
end

---@param key string
---@return boolean
local function is_time_key(key)
	local lower = key:lower()
	return lower:match("_at$") ~= nil
		or lower == "at"
		or lower:find("updated", 1, true) ~= nil
		or lower:find("created", 1, true) ~= nil
		or lower:match("time$") ~= nil
end

---@param key string
---@return boolean
local function is_percent_key(key)
	local lower = key:lower()
	for _, word in ipairs(PERCENT_KEYS) do
		if lower:find(word, 1, true) then
			return true
		end
	end
	return false
end

---@param value any
---@return integer? Epoch seconds, from an ISO string or an epoch number (seconds or milliseconds)
local function time_of(value)
	if type(value) == "number" and value > 1e9 then
		return math.floor(value > 1e11 and value / 1000 or value)
	end
	return artifacts.parse_time(value)
end

---@param key string
---@param value any
---@return number? percent 0..100
local function percent_of(key, value)
	if not is_percent_key(key) then
		return nil
	end
	local number = type(value) == "number" and value
		or (type(value) == "string" and tonumber(value:match("^%s*(%d+%.?%d*)%s*%%?%s*$")))
	if not number or number < 0 or number > 100 then
		return nil
	end
	return (number > 0 and number < 1) and number * 100 or number
end

---@param percent number
---@return string
local function bar_of(percent)
	local filled = math.floor(percent / 100 * BAR_CELLS + 0.5)
	return string.format(
		"[%s%s] %d%%",
		string.rep("#", filled),
		string.rep("-", BAR_CELLS - filled),
		math.floor(percent + 0.5)
	)
end

---@param keys string[]
---@param first string[] Keys that come first, in that order
---@return string[]
local function prioritized(keys, first)
	local present, out = {}, {}
	for _, key in ipairs(keys) do
		present[key] = true
	end
	for _, key in ipairs(first) do
		if present[key] then
			table.insert(out, key)
			present[key] = nil
		end
	end
	table.sort(keys)
	for _, key in ipairs(keys) do
		if present[key] then
			table.insert(out, key)
		end
	end
	return out
end

---Reads one object of an array, or of a map, the way the page shows it: a title, an id, small status tags, a bar,
---an age. Nothing here knows a kind of bot: the keys only decide by their name and the shape of their value.
---@param row table
---@param key string? Key of the row in a map: its title when the row names none
---@return KcrewPageRow
function M.page_row(row, key)
	local keys = vim.tbl_keys(row)
	table.sort(keys)
	local title_key, title
	for _, candidate in ipairs(TITLE_KEYS) do
		if not title and type(row[candidate]) == "string" and row[candidate] ~= "" then
			title_key, title = candidate, row[candidate]
		end
	end
	if not title and key then
		title = key
	end
	if not title then
		for _, candidate in ipairs(keys) do
			local value = row[candidate]
			if
				type(value) == "string"
				and value ~= ""
				and vim.fn.strchars(value) <= 60
				and not is_web(value)
				and not is_time_key(candidate)
			then
				title_key, title = candidate, value
				break
			end
		end
	end
	local id
	local number = scalar(row.number)
	if number then
		id = (scalar(row.repo) or "") .. "#" .. number
	else
		for _, candidate in ipairs(ID_KEYS) do
			if not id and candidate ~= title_key then
				id = scalar(row[candidate])
			end
		end
	end
	if not id and key and title ~= key then
		id = key
	end
	local ts_key, ts
	for _, candidate in
		ipairs(prioritized(vim.tbl_filter(is_time_key, keys), { "updated", "updated_at", "at", "created", "created_at" }))
	do
		local found = time_of(row[candidate])
		if found and not ts then
			ts_key, ts = candidate, found
		end
	end
	local bar
	local tags, lists = {}, {}
	local skip = { [title_key or ""] = true, [ts_key or ""] = true, number = true, id = true, key = true }
	for _, candidate in ipairs(prioritized(keys, STATUS_KEYS)) do
		local value = row[candidate]
		local percent = percent_of(candidate, value)
		if type(value) == "table" and vim.islist(value) and #value > 0 then
			local items = vim.tbl_filter(function(item)
				return scalar(item) ~= nil
			end, value)
			table.insert(lists, {
				key = candidate,
				text = #items == #value and table.concat(vim.tbl_map(scalar, items), ", ") or (#value .. " items"),
			})
		elseif percent then
			bar = bar or bar_of(percent)
		elseif not (skip[candidate] or SKIPPED[candidate] or is_url_key(candidate)) and #tags < MAX_TAGS then
			local tag
			if type(value) == "boolean" then
				if ON_OFF[candidate] then
					tag = value and "on" or "off"
				elseif value then
					tag = candidate
				end
			elseif type(value) == "string" then
				if value ~= "" and vim.fn.strchars(value) <= WORD_MAX and not value:find("%s") and not is_web(value) then
					tag = value
				end
			elseif type(value) == "number" and value % 1 == 0 and math.abs(value) < 1000 and #candidate <= 6 then
				tag = candidate .. " " .. value
			end
			if tag then
				table.insert(tags, tag)
			end
		end
	end
	local url
	for _, candidate in ipairs(prioritized(keys, { "url" })) do
		if not url and is_url_key(candidate) and is_web(row[candidate]) then
			url = row[candidate]
		end
	end
	return {
		title = title or scalar(row.repo) or "(no title)",
		id = id,
		tags = tags,
		bar = bar,
		ts = ts,
		group = scalar(row.group),
		order = type(row.order) == "number" and row.order or nil,
		url = url,
		lists = lists,
		raw = row,
	}
end

---What the page shows of one field.
---@alias KcrewPageKind "empty"|"scalar"|"object"|"map"|"rows"|"list"

---@param value any
---@return KcrewPageKind
function M.page_kind(value)
	if value == nil or (type(value) == "table" and next(value) == nil) then
		return "empty"
	end
	if type(value) ~= "table" then
		return "scalar"
	end
	if is_object(value) then
		for _, item in pairs(value) do
			if not is_object(item) then
				return "object"
			end
		end
		return "map"
	end
	for _, item in ipairs(value) do
		if is_object(item) then
			return "rows"
		end
	end
	return "list"
end

---Rows of an array, or one per key of a map, grouped by their `group` in order of first appearance, those with
---none first; the rows of a group follow their `order` when they all have one.
---@param values table
---@return { group: string?, rows: KcrewPageRow[] }[]
function M.page_groups(values)
	local groups, by_name = {}, {}
	local function add(row)
		local name = row.group or ""
		if not by_name[name] then
			by_name[name] = { group = row.group, rows = {} }
			table.insert(groups, by_name[name])
		end
		table.insert(by_name[name].rows, row)
	end
	if vim.islist(values) then
		for _, value in ipairs(values) do
			if is_object(value) then
				add(M.page_row(value))
			end
		end
	else
		local keys = vim.tbl_keys(values)
		table.sort(keys)
		for _, key in ipairs(keys) do
			add(M.page_row(values[key], key))
		end
	end
	if by_name[""] and groups[1] ~= by_name[""] then
		groups = vim.list_extend(
			{ by_name[""] },
			vim.tbl_filter(function(group)
				return group ~= by_name[""]
			end, groups)
		)
	end
	for _, group in ipairs(groups) do
		if vim.iter(group.rows):all(function(row)
			return row.order ~= nil
		end) then
			table.sort(group.rows, function(a, b)
				return a.order < b.order
			end)
		end
	end
	return groups
end

---Reads what the Goals tab and the work board of the app show, in three requests that do not wait for each other.
---The page of the bot is a fourth one that never holds the others back: `cb` is called once the three are in,
---with `page_loading` set, and again when the page has come.
---@param bot KcrewBot
---@param cb fun(data: KcrewDashboardData?, message: string?)
function M.load(bot, cb)
	connection.ensure(function(ok, reason)
		if not ok then
			return cb(nil, reason)
		end
		local data = { activity = {}, loaded_at = os.time(), page_loading = true }
		local left, delivered = 3, false
		local function done()
			left = left - 1
			if left == 0 then
				delivered = true
				cb(data, nil)
			end
		end
		api.page(bot, function(page, err)
			data.page, data.page_error, data.page_loading = page, err and err.message or nil, nil
			if delivered then
				cb(data, nil)
			end
		end)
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
