local client = require("kcrew.gateway.client")
local errors = require("kcrew.gateway.errors")

local M = {}

---@alias KcrewInspectKind "briefing"|"rules"|"goals"|"activity"

M.KINDS = { "briefing", "rules", "goals", "activity" }

---@class KcrewBriefing
---@field text string
---@field updated integer? Epoch seconds
---@field redacted boolean A secret was replaced by a placeholder
---@field truncated boolean The tail past the cap is not shown
---@field supported boolean False on a platform that cannot read the file safely

---@class KcrewRules
---@field text string
---@field max_chars integer

---@class KcrewGoal
---@field number integer
---@field text string
---@field updated_by string

---@class KcrewGoals
---@field goals KcrewGoal[]
---@field key_results any[] Rows as the gateway sends them (their shape is not known yet)
---@field reports any[] Same
---@field schedules table<string, any>
---@field credits number?

---@class KcrewActivityEntry
---@field ts integer
---@field via string
---@field project string

---@param value any
---@return string
local function text(value)
	return type(value) == "string" and value or ""
end

---@param value any
---@return integer?
local function seconds(value)
	return type(value) == "number" and value > 0 and math.floor(value) or nil
end

---@param payload any Body of `GET /api/members/{slug}/briefing`
---@return KcrewBriefing?
---@return KcrewGatewayError?
function M.decode_briefing(payload)
	if type(payload) ~= "table" or type(payload.text) ~= "string" then
		return nil, errors.new("E_PROTOCOL", "Inspect", "unexpected answer to the briefing")
	end
	return {
		text = payload.text,
		updated = seconds(payload.updated_ts),
		redacted = payload.redacted == true,
		truncated = payload.truncated == true,
		supported = payload.supported ~= false,
	},
		nil
end

---@param payload any Body of `GET /api/members/{slug}/rules`
---@return KcrewRules?
---@return KcrewGatewayError?
function M.decode_rules(payload)
	if type(payload) ~= "table" or type(payload.rules) ~= "string" then
		return nil, errors.new("E_PROTOCOL", "Inspect", "unexpected answer to the rules")
	end
	return { text = payload.rules, max_chars = type(payload.max_chars) == "number" and payload.max_chars or 0 }, nil
end

---@param payload any Body of `GET /api/members/{slug}/goals`
---@return KcrewGoals?
---@return KcrewGatewayError?
function M.decode_goals(payload)
	if type(payload) ~= "table" or type(payload.goals) ~= "table" then
		return nil, errors.new("E_PROTOCOL", "Inspect", "unexpected answer to the goals")
	end
	local goals = {}
	for position, row in ipairs(payload.goals) do
		if type(row) == "table" and type(row.text) == "string" then
			table.insert(goals, {
				number = type(row.number) == "number" and row.number or position,
				text = row.text,
				updated_by = text(row.updated_by),
			})
		end
	end
	local spend = type(payload.spend) == "table" and payload.spend or {}
	return {
		goals = goals,
		key_results = type(payload.key_results) == "table" and payload.key_results or {},
		reports = type(payload.reports) == "table" and payload.reports or {},
		schedules = type(payload.schedules) == "table" and payload.schedules or {},
		credits = type(spend.credits) == "number" and spend.credits or nil,
	},
		nil
end

---@param payload any Body of `GET /api/members/{slug}/activity`
---@return KcrewActivityEntry[]?
---@return KcrewGatewayError?
function M.decode_activity(payload)
	if type(payload) ~= "table" or type(payload.entries) ~= "table" then
		return nil, errors.new("E_PROTOCOL", "Inspect", "unexpected answer to the activity")
	end
	local entries = {}
	for _, row in ipairs(payload.entries) do
		if type(row) == "table" and seconds(row.ts) then
			table.insert(entries, { ts = seconds(row.ts), via = text(row.via), project = text(row.project) })
		end
	end
	return entries, nil
end

---@class KcrewKeyResult
---@field text string
---@field target string
---@field current string Latest reading, empty when none
---@field updated integer?

---@param row any A row of `key_results`
---@return KcrewKeyResult?
function M.decode_key_result(row)
	if type(row) ~= "table" or type(row.text) ~= "string" then
		return nil
	end
	return { text = row.text, target = text(row.target), current = text(row.current), updated = seconds(row.updated_at) }
end

---@class KcrewGoalReport
---@field kind string `weekly` or `monthly`
---@field slug string Slug of the artifact that holds it
---@field title string
---@field at integer?

---@param row any A row of `reports`
---@return KcrewGoalReport?
function M.decode_report(row)
	if type(row) ~= "table" or type(row.slug) ~= "string" or row.slug == "" then
		return nil
	end
	return { kind = text(row.kind), slug = row.slug, title = text(row.title), at = seconds(row.at) }
end

---@type table<KcrewInspectKind, fun(payload: any): any, KcrewGatewayError?>
local DECODERS = {
	briefing = M.decode_briefing,
	rules = M.decode_rules,
	goals = M.decode_goals,
	activity = M.decode_activity,
}

---@param value string
---@return string
local function encode(value)
	return (value:gsub("[^%w%-%._~]", function(char)
		return string.format("%%%02X", char:byte())
	end))
end

---Reads one facet of a bot, never writes. The routes answer 400 without the exact `name` of the bot.
---@param kind KcrewInspectKind
---@param bot { slug: string, name: string }
---@param cb fun(data: any, err: KcrewGatewayError?)
function M.read(kind, bot, cb)
	local decode = DECODERS[kind]
	if not decode then
		return vim.schedule(function()
			cb(nil, errors.new("E_PROTOCOL", "Inspect", "unknown facet `" .. tostring(kind) .. "`"))
		end)
	end
	client.request({
		method = "GET",
		path = string.format("/api/members/%s/%s?member=%s", encode(bot.slug), kind, encode(bot.name)),
		auth = "cookie",
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			local code = type(response.json) == "table"
					and type(response.json.code) == "string"
					and (" (" .. response.json.code:sub(1, 60) .. ")")
				or ""
			return cb(
				nil,
				errors.new("E_PROTOCOL", "Inspect", string.format("the %s answered HTTP %d%s", kind, response.status, code))
			)
		end
		cb(decode(response.json))
	end)
end

return M
