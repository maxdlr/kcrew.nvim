local errors = require("kcrew.gateway.errors")

local M = {}

M.open_url = vim.ui.open

---@param value string
---@return string
local function encode(value)
	return (value:gsub("[^%w%-%._~]", function(char)
		return string.format("%%%02X", char:byte())
	end))
end

---@param name string `name` of the bot as `GET /api/members` lists it (not its display name)
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.open_member(name, cb)
	if type(name) ~= "string" or name == "" then
		return vim.schedule(function()
			cb(nil, errors.new("E_PROTOCOL", "App", "no bot to open"))
		end)
	end
	local started, handle, open_err = pcall(M.open_url, "kirocrew://members?member=" .. encode(name))
	vim.schedule(function()
		if not started or not handle then
			local reason = started and open_err or handle
			return cb(nil, errors.new("E_CLI", "App", "the app could not be opened: " .. tostring(reason)))
		end
		cb(true, nil)
	end)
end

return M
