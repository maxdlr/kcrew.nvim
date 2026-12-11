local client = require("kcrew.gateway.client")
local errors = require("kcrew.gateway.errors")

local M = {}

---@class KcrewApproval
---@field tool string Title of the tool call, or its command
---@field input string Raw JSON of the arguments
---@field kind string
---@field request_id string
---@field request_mid string
---@field origin string

---@param value any
---@return string
local function text(value)
	return type(value) == "string" and value or ""
end

---@param row any `pending_approval_info` of a slot row
---@return KcrewApproval?
function M.decode(row)
	if type(row) ~= "table" then
		return nil
	end
	local request_id = row.request_id
	if type(request_id) == "number" then
		request_id = tostring(request_id)
	end
	if type(request_id) ~= "string" or request_id == "" then
		return nil
	end
	return {
		tool = text(row.tool),
		input = text(row.tool_input),
		kind = text(row.tool_kind),
		request_id = request_id,
		request_mid = text(row.request_mid),
		origin = text(row.origin),
	}
end

---@param approval KcrewApproval
---@return string Text a command or a title is matched against
function M.subject(approval)
	local ok, data = pcall(vim.json.decode, approval.input)
	if ok and type(data) == "table" and type(data.command) == "string" then
		return data.command
	end
	return approval.tool .. " " .. approval.input
end

---@param approval KcrewApproval
---@param patterns string[]
---@return boolean True when the command looks destructive and needs a second confirmation
function M.is_destructive(approval, patterns)
	local subject = M.subject(approval)
	for _, pattern in ipairs(patterns) do
		local ok, found = pcall(string.find, subject, pattern)
		if ok and found then
			return true
		end
	end
	return false
end

---@param slot_key string
---@param request_id string
---@param action "approved"|"rejected"
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.decide(slot_key, request_id, action, cb)
	local encoded = slot_key:gsub("[^%w%-%._~]", function(char)
		return string.format("%%%02X", char:byte())
	end)
	client.request({
		method = "POST",
		path = "/api/chat/slots/" .. encoded .. "/approve",
		auth = "cookie",
		json = { action = action, request_id = request_id },
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		local body = response.json
		if response.status ~= 200 or type(body) ~= "table" or body.ok ~= true then
			local code = type(body) == "table" and type(body.code) == "string" and (" (" .. body.code:sub(1, 60) .. ")") or ""
			return cb(nil, errors.new("E_PROTOCOL", "Approval", "the decision was refused: HTTP " .. response.status .. code))
		end
		cb(true, nil)
	end)
end

return M
