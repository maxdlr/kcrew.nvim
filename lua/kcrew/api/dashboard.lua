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

---@class KcrewPage What the page of a bot in the app is made of
---@field fields table<string, any> Current value of each field
---@field order string[] Names of the fields, sorted
---@field labels table<string, string> Label of a field in the model of the page
---@field agentic table<string, boolean> Fields the bot writes itself
---@field missing table<string, boolean> Fields with no current value
---@field written table<string, integer> Epoch seconds of the last write of an agentic field

local ISLAND = "kirocrew-dashboard-data"
local MAX_ISLAND = 262144

---@param value string
---@return string
local function unescape(value)
	local named = { quot = '"', lt = "<", gt = ">", apos = "'", amp = "&" }
	local out = value
		:gsub("&#x(%x+);", function(code)
			return vim.fn.nr2char(tonumber(code, 16) or 63)
		end)
		:gsub("&#(%d+);", function(code)
			return vim.fn.nr2char(tonumber(code) or 63)
		end)
		:gsub("&(%a+);", function(name)
			return named[name] or ("&" .. name .. ";")
		end)
	return out
end

---The JSON of the data island of a page, found without touching the rest of the document. The document
---may be the page itself or its escaped `srcdoc`.
---@param html string
---@return any? island
---@return string? problem
local function read_island(html)
	local at = html:find(ISLAND, 1, true)
	if not at then
		return nil, nil
	end
	local function first(...)
		local best
		for _, needle in ipairs({ ... }) do
			local from, to = html:find(needle, at, true)
			if from and (not best or from < best[1]) then
				best = { from, to }
			end
		end
		return best
	end
	local open = first(">", "&gt;")
	local close = open and first("</script>", "&lt;/script&gt;")
	if not open or not close or close[1] <= open[2] then
		return nil, "the data of the page is cut"
	end
	if close[1] - open[2] > MAX_ISLAND then
		return nil, "the data of the page is too large"
	end
	local body = html:sub(open[2] + 1, close[1] - 1)
	if body:find("&quot;", 1, true) then
		body = unescape(body)
	end
	local ok, island = pcall(vim.json.decode, body, { luanil = { object = true, array = true } })
	if not ok or type(island) ~= "table" then
		return nil, "the data of the page is not JSON"
	end
	return island, nil
end

---@param list any
---@return table<string, boolean>
local function name_set(list)
	local set = {}
	for _, name in ipairs(type(list) == "table" and list or {}) do
		if type(name) == "string" then
			set[name] = true
		end
	end
	return set
end

---@param payload any Body of `GET /api/members/{slug}/dashboard`
---@return KcrewPage? page Nothing when the bot has no page of its own (state `empty`)
---@return KcrewGatewayError?
function M.decode_page(payload)
	if type(payload) ~= "table" then
		return nil, errors.new("E_PROTOCOL", "Dashboard", "unexpected answer to the page")
	end
	if payload.state == "empty" or type(payload.rendered_html) ~= "string" then
		return nil, nil
	end
	local island, problem = read_island(payload.rendered_html)
	if not island then
		return nil, problem and errors.new("E_PROTOCOL", "Dashboard", problem) or nil
	end
	local fields = type(island.fields) == "table" and island.fields or {}
	local page = {
		fields = fields,
		order = {},
		labels = {},
		agentic = name_set(island.agentic),
		missing = name_set(island.missing),
		written = {},
	}
	local seen = {}
	for name in pairs(fields) do
		seen[name] = true
	end
	for name in pairs(page.missing) do
		seen[name] = true
	end
	for name in pairs(seen) do
		table.insert(page.order, name)
	end
	table.sort(page.order)
	for name, stamp in pairs(type(island.written_at) == "table" and island.written_at or {}) do
		page.written[name] = artifacts.parse_time(stamp)
	end
	local types = type(payload.manifest) == "table" and payload.manifest.types
	for name, spec in pairs(type(types) == "table" and types or {}) do
		local label = type(spec) == "table" and (text(spec.label) ~= "" and spec.label or spec.title)
		if type(label) == "string" and label ~= "" then
			page.labels[name] = label
		end
	end
	return page, nil
end

---Reads the page of a bot as its Dashboard tab does: the same owner-only route, which arms the live page of the
---app. Nothing comes back, and no error, for a bot without page of its own (HTTP 404).
---@param bot KcrewBot
---@param cb fun(page: KcrewPage?, err: KcrewGatewayError?)
function M.page(bot, cb)
	client.request({
		method = "GET",
		path = string.format("/api/members/%s/dashboard?member=%s", encode(bot.slug), encode(bot.name)),
		auth = "cookie",
	}, function(response, err)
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
			return cb(nil, errors.new("E_PROTOCOL", "Dashboard", "the page answered HTTP " .. response.status .. code))
		end
		cb(M.decode_page(response.json))
	end)
end

return M
