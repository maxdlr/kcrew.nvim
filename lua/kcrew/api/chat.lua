local client = require("kcrew.gateway.client")
local errors = require("kcrew.gateway.errors")
local iso = require("kcrew.api.iso")
local log = require("kcrew.log")

local M = {}

---@alias KcrewRole "user"|"assistant"|"tool"|"notice"|"system"|"card"|"permission"|"error"|"unknown"

---@class KcrewToolCall
---@field title string
---@field input string Raw JSON as sent by the bot
---@field output string
---@field kind string
---@field done boolean
---@field call_id string

---@class KcrewTurnStats
---@field elapsed_ms integer?
---@field credits number?
---@field model string?

---@class KcrewCardRef What the transcript row of a card says about it (the full card comes from the card list)
---@field id string
---@field surface string
---@field kind string
---@field status string
---@field title string
---@field risk string
---@field summary string

---@class KcrewStop
---@field state string
---@field outcome string

---@class KcrewMessage
---@field id string Stable identity (`meta.mid`)
---@field role KcrewRole
---@field raw_role string Role exactly as received
---@field text string
---@field ts integer? Epoch seconds
---@field tool KcrewToolCall?
---@field stats KcrewTurnStats?
---@field stop KcrewStop?
---@field card KcrewCardRef?
---@field streaming boolean? Partial answer of a turn still running
---@field via string? Set when the message comes from another client
---@field pending string? Local message the gateway has not confirmed yet: what is happening to it (`sending…`, `queued`, or empty once it is on its way)

---@class KcrewHistoryPage
---@field messages KcrewMessage[] In the order the gateway sent them
---@field skipped integer Rows that could not be read
---@field total integer
---@field has_more boolean
---@field next_before integer
---@field running boolean
---@field etag string?

local ROLES = {
	user = true,
	assistant = true,
	tool = true,
	notice = true,
	system = true,
	card = true,
	permission = true,
	error = true,
}
local TOOL_PREFIX = "^Tool:%s*"

---@param value any
---@return string
local function text(value)
	return type(value) == "string" and value or ""
end

---@param value string
---@return string
local function encode(value)
	return (value:gsub("[^%w%-%._~]", function(char)
		return string.format("%%%02X", char:byte())
	end))
end

---@param meta table
---@param content string
---@return KcrewToolCall
local function decode_tool(meta, content)
	return {
		title = (content:gsub(TOOL_PREFIX, "")),
		input = text(meta.input),
		output = text(meta.output),
		kind = text(meta.kind),
		done = meta.done == true,
		call_id = text(meta.tool_call_id),
	}
end

---@param meta table
---@return KcrewTurnStats?
local function decode_stats(meta)
	local stats = meta.turn_stats
	if type(stats) ~= "table" then
		return nil
	end
	return {
		elapsed_ms = type(stats.elapsed_ms) == "number" and stats.elapsed_ms or nil,
		credits = type(stats.credits) == "number" and stats.credits or nil,
		model = type(stats.model) == "string" and stats.model or nil,
	}
end

---@param meta table
---@return KcrewCardRef?
local function decode_card_ref(meta)
	local card = meta.card
	if type(card) ~= "table" or type(card.id) ~= "string" or card.id == "" then
		return nil
	end
	return {
		id = card.id,
		surface = text(card.surface),
		kind = text(card.kind),
		status = text(card.status),
		title = text(card.title),
		risk = text(card.risk),
		summary = text(card.summary),
	}
end

---@param content string
---@return KcrewStop?
local function decode_stop(content)
	if content:sub(1, 1) ~= "{" then
		return nil
	end
	local ok, data = pcall(vim.json.decode, content)
	if not ok or type(data) ~= "table" or data.kind ~= "stop_event" then
		return nil
	end
	return { state = text(data.state), outcome = text(data.outcome) }
end

---@param role string
---@param ts integer?
---@param content string
---@return string
local function fallback_id(role, ts, content)
	return string.format("%s|%s|%d|%s", role, tostring(ts), #content, content:sub(1, 48))
end

---@param row any
---@return KcrewMessage?
function M.decode_message(row)
	if type(row) ~= "table" then
		return nil
	end
	local meta = type(row.meta) == "table" and row.meta or {}
	local raw_role = text(row.role)
	local streaming = raw_role == "streaming"
	local role = streaming and "assistant" or (ROLES[raw_role] and raw_role or "unknown")
	local content = text(row.content)
	local ts = iso.parse(row.ts)
	local id = text(meta.mid)
	if id == "" then
		id = text(meta.id)
	end
	if id == "" then
		id = fallback_id(raw_role, ts, content)
	end
	local message = { id = id, role = role, raw_role = raw_role, text = content, ts = ts, streaming = streaming or nil }
	if role == "tool" then
		message.tool = decode_tool(meta, content)
	elseif role == "assistant" then
		message.stats = decode_stats(meta)
	elseif role == "system" then
		message.stop = decode_stop(content)
	elseif role == "card" then
		message.card = decode_card_ref(meta)
	end
	return message
end

---@param payload any Body of `GET /api/chat/slots/{slot}`
---@param etag string?
---@return KcrewHistoryPage? page
---@return KcrewGatewayError? err
function M.decode_history(payload, etag)
	if type(payload) ~= "table" or type(payload.messages) ~= "table" then
		return nil, errors.new("E_PROTOCOL", "Chat", "unexpected answer to the chat history")
	end
	local messages, skipped = {}, 0
	for _, row in ipairs(payload.messages) do
		local message = M.decode_message(row)
		if message then
			table.insert(messages, message)
		else
			skipped = skipped + 1
		end
	end
	if skipped > 0 then
		log.warn("chat", string.format("%d history row(s) ignored: unreadable", skipped))
	end
	return {
		messages = messages,
		skipped = skipped,
		total = type(payload.total) == "number" and payload.total or #messages,
		has_more = payload.has_more == true,
		next_before = type(payload.next_before) == "number" and payload.next_before or 0,
		running = payload.running == true,
		etag = etag,
	},
		nil
end

---@param slug string
---@param cb fun(slot_key: string?, err: KcrewGatewayError?)
function M.open_thread(slug, cb)
	client.request({
		method = "POST",
		path = "/api/members/" .. encode(slug) .. "/thread",
		auth = "cookie",
		json = {},
	}, function(response, err)
		if err then
			return cb(nil, err)
		end
		local key = response and response.status == 200 and type(response.json) == "table" and response.json.slot_key
		if type(key) ~= "string" or key == "" then
			return cb(
				nil,
				errors.new(
					"E_PROTOCOL",
					"Chat",
					"the gateway could not open this bot's chat (HTTP " .. tostring(response and response.status) .. ")"
				)
			)
		end
		cb(key, nil)
	end)
end

---@class KcrewHistoryOpts
---@field limit integer?
---@field before integer?
---@field etag string?

---@param slot_key string
---@param opts KcrewHistoryOpts
---@param cb fun(page: KcrewHistoryPage?, err: KcrewGatewayError?, not_modified: boolean?)
function M.history(slot_key, opts, cb)
	local query = { "limit=" .. tostring(opts.limit or 100) }
	if opts.before then
		table.insert(query, "before=" .. tostring(opts.before))
	end
	client.request({
		method = "GET",
		path = "/api/chat/slots/" .. encode(slot_key) .. "?" .. table.concat(query, "&"),
		auth = "cookie",
		headers = opts.etag and { ["If-None-Match"] = opts.etag } or nil,
	}, function(response, err)
		if err then
			return cb(nil, err)
		end
		if response and response.status == 304 then
			return cb(nil, nil, true)
		end
		if not response or response.status ~= 200 then
			return cb(
				nil,
				errors.new("E_PROTOCOL", "Chat", "the chat history answered HTTP " .. tostring(response and response.status))
			)
		end
		local page, decode_err = M.decode_history(response.json, response.headers.etag)
		cb(page, decode_err, false)
	end)
end

---@alias KcrewReceiptKind "started"|"queued"|"steered"|"accepted"

---@class KcrewReceipt
---@field kind KcrewReceiptKind
---@field queue_id any?

---@param response KcrewHttpResponse
---@param what string
---@return KcrewGatewayError
local function refusal(response, what)
	local code = type(response.json) == "table" and type(response.json.code) == "string" and response.json.code or nil
	local detail = code and (" (" .. code:sub(1, 60) .. ")") or ""
	return errors.new(
		"E_PROTOCOL",
		"Chat",
		string.format("%s: the gateway answered HTTP %d%s", what, response.status, detail)
	)
end

---@param response KcrewHttpResponse
---@return KcrewReceipt? receipt
---@return KcrewGatewayError? err
function M.decode_send(response)
	if response.streaming then
		return { kind = "started" }, nil
	end
	local body = response.json
	if (response.status == 200 or response.status == 202) and type(body) == "table" and body.ok ~= false then
		if body.steered == true then
			return { kind = "steered" }, nil
		end
		if body.queued == true then
			return { kind = "queued", queue_id = body.queue_id }, nil
		end
		return { kind = "accepted" }, nil
	end
	return nil, refusal(response, "the message was not sent")
end

---@param slot_key string
---@param text string
---@param cb fun(receipt: KcrewReceipt?, err: KcrewGatewayError?)
function M.send(slot_key, text, cb)
	client.request({
		method = "POST",
		path = "/api/chat",
		auth = "cookie",
		json = { message = text, slot = slot_key },
		detached = true,
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		local receipt, decode_err = M.decode_send(response)
		cb(receipt, decode_err)
	end)
end

---@param slot_key string
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.stop(slot_key, cb)
	client.request({
		method = "POST",
		path = "/api/chat/slots/" .. encode(slot_key) .. "/stop",
		auth = "cookie",
		json = {},
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 or type(response.json) ~= "table" or response.json.ok ~= true then
			return cb(nil, refusal(response, "the turn was not stopped"))
		end
		cb(true, nil)
	end)
end

---@param slug string
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.fresh_start(slug, cb)
	client.request({
		method = "POST",
		path = "/api/members/" .. encode(slug) .. "/fresh-start",
		auth = "cookie",
		json = {},
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			return cb(nil, refusal(response, "the conversation was not cleared"))
		end
		cb(true, nil)
	end)
end

return M
