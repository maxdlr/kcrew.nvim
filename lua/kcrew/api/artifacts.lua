local client = require("kcrew.gateway.client")
local errors = require("kcrew.gateway.errors")

local M = {}

---@class KcrewArtifact
---@field slug string
---@field name string
---@field kind string `widget`, `html`, `markdown`, `svg`, `json`, `text`, `image`, `webapp`, `dashboard`, `canvas`
---@field version integer
---@field pinned boolean
---@field updated integer? Epoch seconds
---@field tags string[]
---@field session_key string Chat that saved it, empty when none
---@field session_title string

---@class KcrewArtifactBody
---@field slug string
---@field kind string
---@field content string?
---@field redacted boolean A secret was replaced by a placeholder

---@param value any
---@return string
local function text(value)
	return type(value) == "string" and value or ""
end

---@param year integer
---@param month integer
---@param day integer
---@return integer Days since 1970-01-01 (proleptic Gregorian)
local function days_from_civil(year, month, day)
	year = month <= 2 and year - 1 or year
	local era = math.floor(year / 400)
	local yoe = year - era * 400
	local doy = math.floor((153 * (month + (month > 2 and -3 or 9)) + 2) / 5) + day - 1
	local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
	return era * 146097 + doe - 719468
end

---@param digits string
---@return integer
local function whole(digits)
	return math.floor(tonumber(digits) or 0)
end

---@param iso any `2026-12-12T09:15:00.123456+00:00`, as the store writes it
---@return integer? Epoch seconds
function M.parse_time(iso)
	if type(iso) ~= "string" then
		return nil
	end
	local year, month, day, hour, minute, second, rest =
		iso:match("^(%d%d%d%d)-(%d%d)-(%d%d)[T ](%d%d):(%d%d):(%d%d)(.*)$")
	if not year then
		return nil
	end
	local epoch = days_from_civil(whole(year), whole(month), whole(day)) * 86400
		+ whole(hour) * 3600
		+ whole(minute) * 60
		+ whole(second)
	local sign, offset_hour, offset_minute = rest:match("([%+%-])(%d%d):?(%d%d)$")
	if sign then
		local offset = whole(offset_hour) * 3600 + whole(offset_minute) * 60
		epoch = epoch + (sign == "+" and -offset or offset)
	end
	return epoch
end

---@param row any One artifact as `GET /api/artifacts` lists it
---@return KcrewArtifact?
function M.decode_row(row)
	if type(row) ~= "table" or type(row.slug) ~= "string" or row.slug == "" then
		return nil
	end
	local tags = {}
	for _, tag in ipairs(type(row.tags) == "table" and row.tags or {}) do
		if type(tag) == "string" then
			table.insert(tags, tag)
		end
	end
	return {
		slug = row.slug,
		name = text(row.name) ~= "" and row.name or row.slug,
		kind = text(row.kind) ~= "" and row.kind or "widget",
		version = type(row.version) == "number" and row.version or 1,
		pinned = row.pinned == true,
		updated = M.parse_time(row.updated_at),
		tags = tags,
		session_key = text(row.session_key),
		session_title = text(row.session_title),
	}
end

---@param payload any Body of `GET /api/artifacts`
---@return KcrewArtifact[]?
---@return KcrewGatewayError?
function M.decode_list(payload)
	if type(payload) ~= "table" or type(payload.artifacts) ~= "table" then
		return nil, errors.new("E_PROTOCOL", "Artifacts", "unexpected answer to the artifact list")
	end
	local list = {}
	for _, row in ipairs(payload.artifacts) do
		local artifact = M.decode_row(row)
		if artifact then
			table.insert(list, artifact)
		end
	end
	return list, nil
end

---@param payload any Body of `GET /api/artifacts/{slug}`
---@return KcrewArtifactBody?
---@return KcrewGatewayError?
function M.decode_body(payload)
	if type(payload) ~= "table" or type(payload.slug) ~= "string" then
		return nil, errors.new("E_PROTOCOL", "Artifacts", "unexpected answer to the artifact")
	end
	return {
		slug = payload.slug,
		kind = text(payload.kind),
		content = type(payload.content) == "string" and payload.content or nil,
		redacted = payload.content_redacted == true,
	},
		nil
end

---@param value string
---@return string
local function encode(value)
	return (value:gsub("[^%w%-%._~]", function(char)
		return string.format("%%%02X", char:byte())
	end))
end

---@param response KcrewHttpResponse
---@param what string
---@return KcrewGatewayError
local function refusal(response, what)
	local code = type(response.json) == "table"
			and type(response.json.code) == "string"
			and (" (" .. response.json.code:sub(1, 60) .. ")")
		or ""
	return errors.new("E_PROTOCOL", "Artifacts", string.format("%s answered HTTP %d%s", what, response.status, code))
end

---Lists the library, newest first as the gateway sends it. Never writes.
---@param cb fun(list: KcrewArtifact[]?, err: KcrewGatewayError?)
function M.list(cb)
	client.request({ method = "GET", path = "/api/artifacts", auth = "cookie" }, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			return cb(nil, refusal(response, "the artifact list"))
		end
		cb(M.decode_list(response.json))
	end)
end

---Reads the current version of one artifact, content included. Never writes.
---@param slug string
---@param cb fun(body: KcrewArtifactBody?, err: KcrewGatewayError?)
function M.get(slug, cb)
	if slug == "" or slug:find("/", 1, true) or slug == "." or slug == ".." then
		return vim.schedule(function()
			cb(nil, errors.new("E_PROTOCOL", "Artifacts", "invalid artifact name"))
		end)
	end
	client.request({ method = "GET", path = "/api/artifacts/" .. encode(slug), auth = "cookie" }, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			return cb(nil, refusal(response, "the artifact"))
		end
		cb(M.decode_body(response.json))
	end)
end

return M
