local client = require("kcrew.gateway.client")
local errors = require("kcrew.gateway.errors")
local iso = require("kcrew.api.iso")
local log = require("kcrew.log")

local M = {}

M.DM_PREFIX = "member-"

---@alias KcrewSessionState "idle"|"busy"|"approval"|"question"

---@class KcrewSession
---@field key string Slot key (`chat-<n>-<ts>`), used in routes
---@field title string
---@field agent string
---@field agent_kind string `member`, `template` or empty
---@field model string
---@field state KcrewSessionState
---@field unread boolean
---@field last_message string
---@field last_active integer? Epoch seconds
---@field history_key string Key to reopen the conversation once closed
---@field forked_from string

---@class KcrewModel
---@field name string Value to send to the gateway
---@field display string
---@field description string

---@class KcrewAgent
---@field name string
---@field display string
---@field description string
---@field kind "member"|"template"
---@field is_default boolean

---@class KcrewSearchHit
---@field index integer
---@field role string
---@field id string? Message identity (`mid`)
---@field ts integer?
---@field snippet string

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

---@param key string
---@return string
local function slot_path(key)
	return "/api/chat/slots/" .. encode(key)
end

---@param row table
---@return boolean True for the pinned chat of a bot, which is not a conversation of its own
function M.is_dm(row)
	return row.mode == "member" or text(row.key):sub(1, #M.DM_PREFIX) == M.DM_PREFIX
end

---@param value string `2026-12-11T12:25:48.398427+00:00`, as the gateway writes them (UTC)
---@return number? seconds To compare two stamps of the gateway
local function stamp(value)
	local year, month, day, hour, min, sec, frac = value:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)(%.?%d*)")
	if not year then
		return nil
	end
	local seconds = os.time({
		year = tonumber(year) --[[@as integer]],
		month = tonumber(month) --[[@as integer]],
		day = tonumber(day) --[[@as integer]],
		hour = tonumber(hour),
		min = tonumber(min),
		sec = tonumber(sec),
	})
	return seconds + (tonumber("0" .. frac) or 0)
end

---The gateway gives the newest row that would badge the chat (`unread_ts`) and the last read written for it
---(`last_read_ts`): the chat is unread only when that row is newer than the read, as the app decides.
---@param row table
---@return boolean
function M.is_unread(row)
	local unread = text(row.unread_ts)
	if unread == "" then
		return false
	end
	local read = text(row.last_read_ts)
	if read == "" then
		return true
	end
	local unread_at, read_at = stamp(unread), stamp(read)
	if not unread_at or not read_at then
		return unread > read
	end
	return unread_at > read_at
end

---@param row any One row of `GET /api/chat/slots`
---@return KcrewSession? session Nil for a bot's DM or an unreadable row
function M.decode_session(row)
	if type(row) ~= "table" or type(row.key) ~= "string" or row.key == "" or M.is_dm(row) then
		return nil
	end
	local state = "idle"
	if row.pending_approval == true then
		state = "approval"
	elseif row.needs_input == true then
		state = "question"
	elseif row.running == true then
		state = "busy"
	end
	local title = text(row.title)
	return {
		key = row.key,
		title = title ~= "" and title or row.key,
		agent = text(row.agent),
		agent_kind = text(row.agent_kind),
		model = text(row.model),
		state = state,
		unread = M.is_unread(row),
		last_message = text(row.last_message),
		last_active = iso.parse(row.last_activity_ts) or iso.parse(row.last_ts),
		history_key = text(row.history_key) ~= "" and text(row.history_key) or ("dashboard:" .. row.key),
		forked_from = text(row.forked_from),
	}
end

---@param payload any Body of `GET /api/chat/slots`
---@return KcrewSession[]? sessions In the order the gateway sent them
---@return integer? skipped Rows that could not be read (bots' DMs are not counted)
---@return KcrewGatewayError? err
function M.decode_sessions(payload)
	if type(payload) ~= "table" then
		return nil, nil, errors.new("E_PROTOCOL", "Chats", "unexpected answer to the conversation list")
	end
	local sessions, skipped = {}, 0
	for _, row in ipairs(payload) do
		local session = M.decode_session(row)
		if session then
			table.insert(sessions, session)
		elseif type(row) ~= "table" or type(row.key) ~= "string" or row.key == "" then
			skipped = skipped + 1
		end
	end
	return sessions, skipped, nil
end

---@param payload any Body of `GET /api/models`
---@return KcrewModel[]
function M.decode_models(payload)
	local models = {}
	if type(payload) ~= "table" then
		return models
	end
	for _, row in ipairs(payload) do
		if type(row) == "table" and type(row.model_name) == "string" and row.model_name ~= "" then
			local display = text(row.display_name)
			table.insert(models, {
				name = row.model_name,
				display = display ~= "" and display or row.model_name,
				description = text(row.description),
			})
		end
	end
	return models
end

---@param payload any Body of `GET /api/agents`
---@return KcrewAgent[]
function M.decode_agents(payload)
	local agents = {}
	if type(payload) ~= "table" or type(payload.agents) ~= "table" then
		return agents
	end
	local default = text(payload.default_agent)
	for _, row in ipairs(payload.agents) do
		if type(row) == "table" and type(row.name) == "string" and row.name ~= "" then
			local display = text(row.display_name)
			table.insert(agents, {
				name = row.name,
				display = display ~= "" and display or row.name,
				description = text(row.description),
				kind = row.owns_mate_file == true and "member" or "template",
				is_default = row.name == default,
			})
		end
	end
	return agents
end

---@param payload any Body of `…/history/search`
---@return KcrewSearchHit[]
---@return boolean has_more
function M.decode_hits(payload)
	local hits = {}
	if type(payload) ~= "table" or type(payload.hits) ~= "table" then
		return hits, false
	end
	for _, row in ipairs(payload.hits) do
		if type(row) == "table" and type(row.index) == "number" then
			table.insert(hits, {
				index = row.index,
				role = text(row.role),
				id = text(row.mid) ~= "" and row.mid or nil,
				ts = iso.parse(row.ts),
				snippet = text(row.snippet),
			})
		end
	end
	return hits, type(payload.next_before) == "number"
end

---@param response KcrewHttpResponse
---@param what string
---@return KcrewGatewayError
local function refusal(response, what)
	local json = type(response.json) == "table" and response.json or {}
	local code = type(json.code) == "string" and (" (" .. json.code:sub(1, 60) .. ")") or ""
	return errors.new("E_PROTOCOL", "Chats", string.format("%s: HTTP %d%s", what, response.status, code))
end

---@param request table Options of `client.request`
---@param what string
---@param on_ok fun(response: KcrewHttpResponse): any, KcrewGatewayError? Decodes a 200 answer
---@param cb fun(value: any, err: KcrewGatewayError?)
local function call(request, what, on_ok, cb)
	request.auth = "cookie"
	client.request(request, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			return cb(nil, refusal(response, what))
		end
		cb(on_ok(response))
	end)
end

---@param cb fun(sessions: KcrewSession[]?, err: KcrewGatewayError?)
function M.list(cb)
	call({ method = "GET", path = "/api/chat/slots" }, "the conversation list is unavailable", function(response)
		local sessions, skipped, err = M.decode_sessions(response.json)
		if skipped and skipped > 0 then
			log.warn("sessions", string.format("%d conversation row(s) ignored: unreadable", skipped))
		end
		return sessions, err
	end, cb)
end

---@class KcrewCreateOpts
---@field title string?
---@field agent string? Empty or nil: the gateway's default agent
---@field agent_kind "member"|"template"?
---@field model string?

---@param opts KcrewCreateOpts
---@param cb fun(session: KcrewSession?, err: KcrewGatewayError?)
function M.create(opts, cb)
	local body = {}
	if opts.title and opts.title ~= "" then
		body.title = opts.title
	end
	if opts.agent and opts.agent ~= "" then
		body.agent = opts.agent
		body.agent_kind = opts.agent_kind
	end
	if opts.model and opts.model ~= "" then
		body.model = opts.model
	end
	call(
		{ method = "POST", path = "/api/chat/slots", json = body },
		"the conversation was not created",
		function(response)
			return M.decode_session(response.json)
		end,
		function(session, err)
			if err then
				return cb(nil, err)
			end
			if not session then
				return cb(nil, errors.new("E_PROTOCOL", "Chats", "the gateway did not describe the new conversation"))
			end
			cb(session, nil)
		end
	)
end

---@param key string
---@param title string
---@param cb fun(title: string?, err: KcrewGatewayError?)
function M.rename(key, title, cb)
	call(
		{ method = "PATCH", path = slot_path(key) .. "/title", json = { title = title } },
		"the conversation was not renamed",
		function(response)
			return type(response.json) == "table" and response.json.ok == true and text(response.json.title) or nil
		end,
		function(value, err)
			if err then
				return cb(nil, err)
			end
			cb(value or title, nil)
		end
	)
end

---@param cb fun(models: KcrewModel[]?, err: KcrewGatewayError?)
function M.models(cb)
	call({ method = "GET", path = "/api/models" }, "the model list is unavailable", function(response)
		return M.decode_models(response.json)
	end, cb)
end

---@param cb fun(agents: KcrewAgent[]?, err: KcrewGatewayError?)
function M.agents(cb)
	call({ method = "GET", path = "/api/agents" }, "the agent list is unavailable", function(response)
		return M.decode_agents(response.json)
	end, cb)
end

---@param key string
---@param model string Never empty: `""` would reset to the default, and the route without a key changes every conversation
---@param cb fun(deferred: boolean?, err: KcrewGatewayError?)
function M.set_model(key, model, cb)
	if type(key) ~= "string" or key == "" then
		return vim.schedule(function()
			cb(nil, errors.new("E_PROTOCOL", "Chats", "no conversation to change the model of"))
		end)
	end
	call(
		{ method = "POST", path = slot_path(key) .. "/model", json = { model = model } },
		"the model was not changed",
		function(response)
			return type(response.json) == "table" and response.json.deferred == true
		end,
		cb
	)
end

---@class KcrewFork
---@field key string
---@field title string
---@field messages integer

---@param key string
---@param message_id string? Message to fork at; nil forks the whole conversation
---@param cb fun(fork: KcrewFork?, err: KcrewGatewayError?)
function M.fork(key, message_id, cb)
	local body = message_id and { at_message_id = message_id } or {}
	call(
		{ method = "POST", path = slot_path(key) .. "/fork", json = body },
		"the conversation was not forked",
		function(response)
			local json = response.json
			if type(json) ~= "table" or json.ok ~= true or type(json.key) ~= "string" then
				return nil
			end
			return {
				key = json.key,
				title = text(json.title),
				messages = type(json.messages) == "number" and json.messages or 0,
			}
		end,
		function(fork, err)
			if err then
				return cb(nil, err)
			end
			if not fork then
				return cb(nil, errors.new("E_PROTOCOL", "Chats", "the gateway did not describe the fork"))
			end
			cb(fork, nil)
		end
	)
end

---@param key string
---@param cb fun(workers: integer?, err: KcrewGatewayError?)
function M.close_preview(key, cb)
	call(
		{ method = "GET", path = slot_path(key) .. "/close-preview" },
		"the close preview is unavailable",
		function(response)
			return type(response.json) == "table" and type(response.json.workers) == "number" and response.json.workers or 0
		end,
		cb
	)
end

---Closes a conversation. The history stays on the gateway and `resume` reopens it. Never for a bot's DM.
---@param key string
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.close(key, cb)
	if type(key) ~= "string" or key == "" or key:sub(1, #M.DM_PREFIX) == M.DM_PREFIX then
		return vim.schedule(function()
			cb(nil, errors.new("E_PROTOCOL", "Chats", "a bot's chat is not closed from here"))
		end)
	end
	call({ method = "DELETE", path = slot_path(key) }, "the conversation was not closed", function(response)
		return (type(response.json) == "table" and response.json.ok == true) or nil
	end, cb)
end

---@param key string
---@param history_key string
---@param title string?
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.resume(key, history_key, title, cb)
	call(
		{ method = "POST", path = slot_path(key) .. "/resume", json = { key = history_key, title = title } },
		"the conversation was not reopened",
		function(response)
			return (type(response.json) == "table" and response.json.ok == true) or nil
		end,
		cb
	)
end

---@param key string
---@param query string
---@param before integer?
---@param cb fun(hits: KcrewSearchHit[]?, err: KcrewGatewayError?, next_before: integer?)
function M.search(key, query, before, cb)
	local params = { "q=" .. encode(query), "limit=30" }
	if before then
		table.insert(params, "before=" .. before)
	end
	client.request({
		method = "GET",
		path = slot_path(key) .. "/history/search?" .. table.concat(params, "&"),
		auth = "cookie",
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			return cb(nil, refusal(response, "the search failed"))
		end
		local hits = M.decode_hits(response.json)
		local next_before = type(response.json) == "table"
				and type(response.json.next_before) == "number"
				and response.json.next_before
			or nil
		cb(hits, nil, next_before)
	end)
end

return M
