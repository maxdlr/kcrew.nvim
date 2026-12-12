local errors = require("kcrew.gateway.errors")

local M = {}

M.BUNDLE_ID = "com.amazon.kiro.crew"
M.SCHEME_URL = "kirocrew://"

M.open_url = vim.ui.open
M.system = vim.system

---@return string
function M.sysname()
	return vim.uv.os_uname().sysname
end

---@param value string
---@return string
local function encode(value)
	return (value:gsub("[^%w%-%._~]", function(char)
		return string.format("%%%02X", char:byte())
	end))
end

---@param url string
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
local function open_url(url, cb)
	local started, handle, open_err = pcall(M.open_url, url)
	vim.schedule(function()
		if not started or not handle then
			local reason = started and open_err or handle
			return cb(nil, errors.new("E_CLI", "App", "the app could not be opened: " .. tostring(reason)))
		end
		cb(true, nil)
	end)
end

---@param name string `name` of the bot as `GET /api/members` lists it (not its display name)
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.open_member(name, cb)
	if type(name) ~= "string" or name == "" then
		return vim.schedule(function()
			cb(nil, errors.new("E_PROTOCOL", "App", "no bot to open"))
		end)
	end
	open_url("kirocrew://members?member=" .. encode(name), cb)
end

---@param key string Slot key of a chat: letters, digits, `.`, `_`, `:` and `-`, as the app accepts it
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.open_session(key, cb)
	if type(key) ~= "string" or #key > 200 or not key:match("^%w[%w%._:%-]*$") then
		return vim.schedule(function()
			cb(nil, errors.new("E_PROTOCOL", "App", "no chat to open"))
		end)
	end
	open_url("kirocrew://chat?sid=" .. encode(key), cb)
end

---Starts the app without waiting for its gateway. macOS opens it by bundle id; elsewhere the URL scheme does.
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.launch(cb)
	if M.sysname() ~= "Darwin" then
		return open_url(M.SCHEME_URL, cb)
	end
	local started, reason = pcall(M.system, { "open", "-b", M.BUNDLE_ID }, { text = true }, function(result)
		vim.schedule(function()
			if result.code == 0 then
				return cb(true, nil)
			end
			local detail = vim.trim(result.stderr or "")
			cb(nil, errors.new("E_CLI", "App", "the app could not be started" .. (detail ~= "" and (": " .. detail) or "")))
		end)
	end)
	if not started then
		vim.schedule(function()
			cb(nil, errors.new("E_CLI", "App", "the app could not be started: " .. tostring(reason)))
		end)
	end
end

return M
