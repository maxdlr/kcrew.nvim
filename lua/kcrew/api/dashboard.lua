local artifacts = require("kcrew.api.artifacts")
local client = require("kcrew.gateway.client")
local errors = require("kcrew.gateway.errors")

local M = {}

---@class KcrewBoardEvent
---@field ts integer?
---@field kind string
---@field status string
---@field text string

---@class KcrewBoardItem
---@field id string
---@field title string
---@field state string `open`, `accepted`, `rejected` or `abandoned`
---@field status string Last report of the worker: `progress`, `done`, `blocked`, `question` or `reply`
---@field summary string
---@field pr integer?
---@field pr_url string?
---@field artifacts { name: string, value: string }[]
---@field awaits_person boolean
---@field alive string
---@field terminal boolean
---@field ask string? What the conductor asks the person, while that question is current
---@field events KcrewBoardEvent[]

---@class KcrewBoard
---@field goal string
---@field items KcrewBoardItem[]

---@param value any
---@return string
local function text(value)
	return type(value) == "string" and value or ""
end

---@param row any
---@param pr_facts table
---@return KcrewBoardItem?
local function decode_item(row, pr_facts)
	if type(row) ~= "table" or type(row.item_id) ~= "string" then
		return nil
	end
	local links = {}
	if type(row.artifacts) == "table" then
		for name, value in pairs(row.artifacts) do
			if type(name) == "string" and type(value) == "string" then
				table.insert(links, { name = name, value = value })
			end
		end
	end
	table.sort(links, function(a, b)
		return a.name < b.name
	end)
	local events = {}
	for _, event in ipairs(type(row.events) == "table" and row.events or {}) do
		if type(event) == "table" then
			table.insert(events, {
				ts = artifacts.parse_time(event.ts),
				kind = text(event.kind),
				status = text(event.status),
				text = text(event.text),
			})
		end
	end
	local facts = type(pr_facts) == "table" and pr_facts[row.item_id] or nil
	return {
		id = row.item_id,
		title = text(row.title) ~= "" and row.title or row.item_id,
		state = text(row.state) ~= "" and row.state or "open",
		status = text(row.status),
		summary = text(row.summary),
		pr = type(row.pr) == "number" and row.pr or nil,
		pr_url = type(facts) == "table" and text(facts.url) ~= "" and facts.url or nil,
		artifacts = links,
		awaits_person = row.awaits_person == true,
		alive = text(row.alive),
		terminal = row.terminal == true,
		ask = type(row.ask) == "table" and text(row.ask.what) ~= "" and row.ask.what or nil,
		events = events,
	}
end

---@param payload any Body of `GET /api/crew-board`
---@return KcrewBoard?
---@return KcrewGatewayError?
function M.decode_board(payload)
	if type(payload) ~= "table" or type(payload.items) ~= "table" then
		return nil, errors.new("E_PROTOCOL", "Dashboard", "unexpected answer to the work board")
	end
	local items = {}
	for _, row in ipairs(payload.items) do
		local item = decode_item(row, payload.pr_facts)
		if item then
			table.insert(items, item)
		end
	end
	local conductor = type(payload.conductor) == "table" and payload.conductor or {}
	return { goal = text(conductor.goal), items = items }, nil
end

---@param value string
---@return string
local function encode(value)
	return (value:gsub("[^%w%-%._~]", function(char)
		return string.format("%%%02X", char:byte())
	end))
end

---Reads the work ledger a bot's own chat keeps, as the Crew page does. Never writes.
---Nothing comes back, and no error, when the chat owns no ledger (HTTP 404).
---@param conductor string Slot key of the chat that conducts the work
---@param cb fun(board: KcrewBoard?, err: KcrewGatewayError?)
function M.board(conductor, cb)
	client.request(
		{ method = "GET", path = "/api/crew-board?conductor=" .. encode(conductor), auth = "cookie" },
		function(response, err)
			if err or not response then
				return cb(nil, err)
			end
			if response.status == 404 then
				return cb(nil, nil)
			end
			if response.status ~= 200 then
				local code = type(response.json) == "table"
						and type(response.json.code) == "string"
						and (" (" .. response.json.code:sub(1, 60) .. ")")
					or ""
				return cb(
					nil,
					errors.new("E_PROTOCOL", "Dashboard", "the work board answered HTTP " .. response.status .. code)
				)
			end
			cb(M.decode_board(response.json))
		end
	)
end

return M
