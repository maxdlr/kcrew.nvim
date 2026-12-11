local client = require("kcrew.gateway.client")
local errors = require("kcrew.gateway.errors")

local M = {}

---@class KcrewCardChange
---@field label string
---@field before string?
---@field after string?
---@field add string[]
---@field remove string[]

---@class KcrewCard
---@field id string
---@field slot_key string
---@field kind string
---@field status string `pending`, `applying`, `applied`, `undone`, `partial`, `failed`, `cancelled`, `expired`
---@field revision integer
---@field title string
---@field risk string
---@field reason string
---@field changes KcrewCardChange[]
---@field expires_at integer? Epoch seconds

M.FINAL = { applied = true, undone = true, cancelled = true, expired = true, failed = true, partial = true }

---@param value any
---@return string
local function text(value)
	return type(value) == "string" and value or ""
end

---@param value any
---@return string?
local function scalar(value)
	if value == nil or value == vim.NIL then
		return nil
	end
	if type(value) == "string" then
		return value
	end
	if type(value) == "number" or type(value) == "boolean" then
		return tostring(value)
	end
	local ok, encoded = pcall(vim.json.encode, value)
	return ok and encoded or "?"
end

---@param value any
---@return string[]
local function strings(value)
	local list = {}
	if type(value) == "table" then
		for _, item in ipairs(value) do
			table.insert(list, scalar(item) or "")
		end
	end
	return list
end

---@param row any
---@return KcrewCardChange?
local function decode_change(row)
	if type(row) ~= "table" then
		return nil
	end
	return {
		label = text(row.label) ~= "" and row.label or text(row.field),
		before = scalar(row.before),
		after = scalar(row.after),
		add = strings(row.add),
		remove = strings(row.remove),
	}
end

---@param row any One card as `GET /api/cards/pending` lists it
---@return KcrewCard?
function M.decode_card(row)
	if type(row) ~= "table" or type(row.id) ~= "string" or row.id == "" then
		return nil
	end
	local changes = {}
	for _, change in ipairs(type(row.changes) == "table" and row.changes or {}) do
		table.insert(changes, decode_change(change))
	end
	return {
		id = row.id,
		slot_key = text(row.slot_key),
		kind = text(row.kind),
		status = text(row.status) ~= "" and row.status or "unknown",
		revision = type(row.revision) == "number" and row.revision or 0,
		title = text(row.title),
		risk = text(row.risk),
		reason = text(row.reason),
		changes = changes,
		expires_at = type(row.expires_at) == "number" and math.floor(row.expires_at) or nil,
	}
end

---@param payload any Body of `GET /api/cards/pending`
---@return table<string, KcrewCard>?
---@return KcrewGatewayError?
function M.decode_pending(payload)
	if type(payload) ~= "table" or type(payload.cards) ~= "table" then
		return nil, errors.new("E_PROTOCOL", "Cards", "unexpected answer to the card list")
	end
	local cards = {}
	for _, row in ipairs(payload.cards) do
		local card = M.decode_card(row)
		if card then
			cards[card.id] = card
		end
	end
	return cards, nil
end

---@param cb fun(cards: table<string, KcrewCard>?, err: KcrewGatewayError?)
function M.pending(cb)
	client.request({ method = "GET", path = "/api/cards/pending", auth = "cookie" }, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			return cb(nil, errors.new("E_PROTOCOL", "Cards", "the card list answered HTTP " .. response.status))
		end
		cb(M.decode_pending(response.json))
	end)
end

---Declines a card that waits for a decision; this applies nothing. The bot is told.
---@param card KcrewCard
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.decline(card, cb)
	client.request({
		method = "POST",
		path = "/api/cards/" .. card.id:gsub("[^%w%-%._~]", function(char)
			return string.format("%%%02X", char:byte())
		end) .. "/cancel",
		auth = "cookie",
		json = { revision = card.revision },
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			local code = type(response.json) == "table"
					and type(response.json.code) == "string"
					and (" (" .. response.json.code:sub(1, 60) .. ")")
				or ""
			return cb(nil, errors.new("E_PROTOCOL", "Cards", "the card was not declined: HTTP " .. response.status .. code))
		end
		cb(true, nil)
	end)
end

return M
