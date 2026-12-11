local client = require("kcrew.gateway.client")
local errors = require("kcrew.gateway.errors")

local M = {}

---@class KcrewQuestionOption
---@field label string
---@field description string

---@class KcrewQuestionItem
---@field question string
---@field header string
---@field options KcrewQuestionOption[]
---@field multi boolean

---@class KcrewQuestionCard
---@field ask_id string
---@field slot string
---@field questions KcrewQuestionItem[]

---@param value any
---@return string
local function text(value)
	return type(value) == "string" and value or ""
end

---@param card any `question_card` frame data, or one entry of `GET …/question`
---@return KcrewQuestionCard?
function M.decode(card)
	if type(card) ~= "table" or type(card.ask_id) ~= "string" or card.ask_id == "" or type(card.questions) ~= "table" then
		return nil
	end
	local items = {}
	for _, raw in ipairs(card.questions) do
		if type(raw) == "table" and type(raw.question) == "string" then
			local options = {}
			for _, option in ipairs(type(raw.options) == "table" and raw.options or {}) do
				if type(option) == "table" and type(option.label) == "string" then
					table.insert(options, { label = option.label, description = text(option.description) })
				end
			end
			table.insert(
				items,
				{ question = raw.question, header = text(raw.header), options = options, multi = raw.multiSelect == true }
			)
		end
	end
	if #items == 0 then
		return nil
	end
	return { ask_id = card.ask_id, slot = text(card.slot), questions = items }
end

---@param slot_key string
---@return string
local function path(slot_key, suffix)
	local encoded = slot_key:gsub("[^%w%-%._~]", function(char)
		return string.format("%%%02X", char:byte())
	end)
	return "/api/chat/slots/" .. encoded .. suffix
end

---@param slot_key string
---@param cb fun(card: KcrewQuestionCard?, err: KcrewGatewayError?)
function M.pending(slot_key, cb)
	client.request({ path = path(slot_key, "/question"), auth = "cookie" }, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 or type(response.json) ~= "table" then
			return cb(
				nil,
				errors.new("E_PROTOCOL", "Question", "the pending question could not be read (HTTP " .. response.status .. ")")
			)
		end
		local list = response.json.pending
		cb(type(list) == "table" and M.decode(list[1]) or nil, nil)
	end)
end

---@param response KcrewHttpResponse
---@return boolean
local function accepted(response)
	return response.status == 200 and type(response.json) == "table" and response.json.ok == true
end

---@param slot_key string
---@param ask_id string
---@param answers table<string, string> Answer (a label, or free text) by question
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.answer(slot_key, ask_id, answers, cb)
	client.request({
		method = "POST",
		path = path(slot_key, "/question/answer"),
		auth = "cookie",
		json = { ask_id = ask_id, answers = answers },
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if not accepted(response) then
			return cb(nil, errors.new("E_PROTOCOL", "Question", "the answer was refused: HTTP " .. response.status))
		end
		cb(true, nil)
	end)
end

---@param slot_key string
---@param ask_id string
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.dismiss(slot_key, ask_id, cb)
	client.request({
		method = "POST",
		path = path(slot_key, "/question/answer"),
		auth = "cookie",
		json = { ask_id = ask_id, dismissed = true },
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if not accepted(response) then
			return cb(nil, errors.new("E_PROTOCOL", "Question", "the question was not dismissed: HTTP " .. response.status))
		end
		cb(true, nil)
	end)
end

return M
