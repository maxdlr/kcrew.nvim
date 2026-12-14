local client = require("kcrew.gateway.client")
local approvals = require("kcrew.api.approvals")
local errors = require("kcrew.gateway.errors")
local log = require("kcrew.log")
local sessions = require("kcrew.api.sessions")

local M = {}

---@alias KcrewBotState "idle"|"busy"|"approval"|"question"

---@class KcrewBot
---@field slug string Used in routes
---@field name string
---@field display string `display_name` when set, else `name`
---@field slot_key string? Nil until the bot's chat has been opened once
---@field state KcrewBotState
---@field running boolean
---@field unread boolean
---@field has_dm boolean
---@field last_message string
---@field last_active integer? Epoch seconds
---@field model string
---@field description string

---@class KcrewSlotState
---@field running boolean
---@field dm boolean True for the pinned chat of a bot, false for a conversation of its own
---@field pending_approval boolean
---@field needs_input boolean
---@field unread boolean
---@field approval KcrewApproval? Tool call waiting for a decision
---@field title string Title of the conversation, empty when unknown
---@field started integer? Epoch seconds the running turn began, when the gateway stamps it
---@field created_by string Key of the conversation that created this one (a bot's DM for its workers), "" for none

---@param value any
---@return string
local function text(value)
	return type(value) == "string" and value or ""
end

---@param row any
---@return KcrewBot?
local function decode_member(row)
	if type(row) ~= "table" or type(row.slug) ~= "string" or row.slug == "" then
		return nil
	end
	local name = text(row.name)
	if name == "" then
		name = row.slug
	end
	local display = text(row.display_name)
	if display == "" then
		display = name
	end
	local slot_key = text(row.slot_key)
	local active = type(row.last_active_ts) == "number" and row.last_active_ts > 0 and math.floor(row.last_active_ts)
		or nil
	return {
		slug = row.slug,
		name = name,
		display = display,
		slot_key = slot_key ~= "" and slot_key or nil,
		state = "idle",
		running = row.running == true,
		unread = false,
		has_dm = row.has_dm_message == true,
		last_message = text(row.last_message),
		last_active = active,
		model = text(row.model),
		description = text(row.description),
	}
end

---@param payload any Body of `GET /api/members`
---@return KcrewBot[]? bots
---@return integer? skipped Rows that could not be read
---@return KcrewGatewayError? err
function M.decode_members(payload)
	if type(payload) ~= "table" or type(payload.members) ~= "table" then
		return nil, nil, errors.new("E_PROTOCOL", "Bots", "unexpected answer to the bot roster")
	end
	local bots, skipped = {}, 0
	for _, row in ipairs(payload.members) do
		local bot = decode_member(row)
		if bot then
			table.insert(bots, bot)
		else
			skipped = skipped + 1
		end
	end
	return bots, skipped, nil
end

---@param payload any Body of `GET /api/chat/slots`
---@return table<string, KcrewSlotState>
function M.decode_slots(payload)
	local slots = {}
	if type(payload) ~= "table" then
		return slots
	end
	for _, row in ipairs(payload) do
		if type(row) == "table" and type(row.key) == "string" and row.key ~= "" then
			slots[row.key] = {
				running = row.running == true,
				dm = sessions.is_dm(row),
				pending_approval = row.pending_approval == true,
				needs_input = row.needs_input == true,
				unread = text(row.unread_ts) ~= "",
				title = text(row.title),
				started = row.running == true
						and type(row.run_started_ts) == "number"
						and row.run_started_ts > 0
						and math.floor(row.run_started_ts)
					or nil,
				approval = row.pending_approval == true and approvals.decode(row.pending_approval_info) or nil,
				created_by = text(row.created_by),
			}
		end
	end
	return slots
end

---@param bots KcrewBot[]
---@param slots table<string, KcrewSlotState>
---@return KcrewBot[]
function M.join(bots, slots)
	for _, bot in ipairs(bots) do
		local slot = bot.slot_key and slots[bot.slot_key] or nil
		bot.state = "idle"
		if slot then
			bot.unread = slot.unread
			if slot.pending_approval then
				bot.state = "approval"
			elseif slot.needs_input then
				bot.state = "question"
			elseif slot.running or bot.running then
				bot.state = "busy"
			end
		elseif bot.running then
			bot.state = "busy"
		end
	end
	return bots
end

---@class KcrewBotsMeta
---@field skipped integer Roster rows that could not be read
---@field partial boolean True when the slot states were unavailable

---@param cb fun(bots: KcrewBot[]?, err: KcrewGatewayError?, meta: KcrewBotsMeta?)
function M.list(cb)
	local pending = 2
	local roster, roster_err, slots, slots_err

	local function settle()
		pending = pending - 1
		if pending > 0 then
			return
		end
		if roster_err or not roster then
			return cb(nil, roster_err or errors.new("E_PROTOCOL", "Bots", "no answer to the bot roster"))
		end
		local bots, skipped, decode_err = M.decode_members(roster.json)
		if not bots or not skipped then
			return cb(nil, decode_err)
		end
		if skipped > 0 then
			log.warn("members", string.format("%d roster row(s) ignored: unreadable", skipped))
		end
		if slots_err or not slots then
			log.warn("members", "slot states unavailable: showing the roster only")
		end
		M.join(bots, M.decode_slots(slots and slots.json))
		cb(bots, nil, { skipped = skipped, partial = slots_err ~= nil or slots == nil })
	end

	client.request({ method = "GET", path = "/api/members", auth = "cookie" }, function(response, err)
		roster, roster_err = response, err
		if response and response.status ~= 200 then
			roster, roster_err = nil, errors.new("E_PROTOCOL", "Bots", "the bot roster answered HTTP " .. response.status)
		end
		settle()
	end)
	client.request({ method = "GET", path = "/api/chat/slots", auth = "cookie" }, function(response, err)
		slots, slots_err = response, err
		if response and response.status ~= 200 then
			slots, slots_err = nil, errors.new("E_PROTOCOL", "Bots", "the slot list answered HTTP " .. response.status)
		end
		settle()
	end)
end

---@param response KcrewHttpResponse
---@param fallback string
---@return KcrewGatewayError err Carries the message of the gateway
---@return string? code Machine code of the gateway (`agent_exists`, ...)
local function refusal(response, fallback)
	local body = type(response.json) == "table" and response.json or {}
	local message = type(body.error) == "string" and body.error ~= "" and body.error
		or (fallback .. ": HTTP " .. response.status)
	local code = type(body.code) == "string" and body.code or nil
	local kind = (response.status == 401 or response.status == 403) and "E_AUTH" or "E_PROTOCOL"
	return errors.new(kind, "Bots", message), code
end

---@class KcrewNewBot
---@field name string Config key of the bot: what `member` carries in the routes of its goals
---@field member_id string
---@field warnings string[]

---Creates a bot on the built-in `kirocrew` agent (`POST /api/agents`, owner only).
---@param opts { name: string, workspace: string?, request_id: string? } Without a workspace the bot gets one of its own
---@param cb fun(bot: KcrewNewBot?, err: KcrewGatewayError?, code: string?)
function M.create(opts, cb)
	local body = { name = opts.name, kiro_agent = "kirocrew", request_id = opts.request_id }
	if opts.workspace and opts.workspace ~= "" then
		body.workspace = opts.workspace
	end
	client.request({ method = "POST", path = "/api/agents", auth = "cookie", json = body }, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		local json = response.json
		if response.status ~= 200 then
			local failure, code = refusal(response, "the bot was not created")
			return cb(nil, failure, code)
		end
		if type(json) ~= "table" or type(json.name) ~= "string" or json.name == "" then
			return cb(nil, errors.new("E_PROTOCOL", "Bots", "the gateway did not name the new bot"))
		end
		local warnings = {}
		for _, warning in ipairs(type(json.warnings) == "table" and json.warnings or {}) do
			if type(warning) == "string" then
				table.insert(warnings, warning)
			end
		end
		cb({ name = json.name, member_id = text(json.member_id), warnings = warnings }, nil)
	end)
end

---Adds a goal to a bot (`PUT /api/members/{slug}/goals/long-term`, owner only: the route of the Goals tab).
---@param bot { slug: string, name: string }
---@param goal string
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.set_goal(bot, goal, cb)
	client.request({
		method = "PUT",
		path = "/api/members/" .. bot.slug:gsub("[^%w%-%._~]", function(char)
			return string.format("%%%02X", char:byte())
		end) .. "/goals/long-term",
		auth = "cookie",
		json = { member = bot.name, long_term = goal },
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			return cb(nil, (refusal(response, "the goal was not saved")))
		end
		cb(true, nil)
	end)
end

---@param cb fun(slots: table<string, KcrewSlotState>?, err: KcrewGatewayError?)
function M.slots(cb)
	client.request({ method = "GET", path = "/api/chat/slots", auth = "cookie" }, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			return cb(nil, errors.new("E_PROTOCOL", "Bots", "the slot list answered HTTP " .. response.status))
		end
		cb(M.decode_slots(response.json), nil)
	end)
end

return M
