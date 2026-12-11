local config = require("kcrew.config")
local endpoint = require("kcrew.gateway.endpoint")
local errors = require("kcrew.gateway.errors")
local log = require("kcrew.log")

local M = {}

M.system = vim.system
M.exepath = vim.fn.exepath

local TOKEN_PATTERN = "^[%w%-%._~%+/=]+$"
local MIN_TOKEN_LENGTH = 16

---@type { token: string?, waiting: fun(ok: boolean?, err: KcrewGatewayError?)[]? }
local state = { token = nil, waiting = nil }

---@param ok boolean?
---@param err KcrewGatewayError?
local function finish(ok, err)
	local waiting = state.waiting or {}
	state.waiting = nil
	for _, callback in ipairs(waiting) do
		callback(ok, err)
	end
end

---@param result vim.SystemCompleted
local function on_exit(result)
	vim.schedule(function()
		if result.code ~= 0 then
			local first = vim.trim((result.stderr or ""):match("[^\r\n]+") or "")
			return finish(
				nil,
				errors.new(
					"E_CLI",
					"Auth",
					string.format("`kirocrew token` failed (exit %d): %s", result.code, first:sub(1, 160))
				)
			)
		end
		local token = vim.trim((result.stdout or ""):match("[^\r\n]+") or "")
		if token == "" then
			return finish(nil, errors.new("E_CLI", "Auth", "`kirocrew token` printed nothing"))
		end
		if #token < MIN_TOKEN_LENGTH or not token:match(TOKEN_PATTERN) then
			return finish(nil, errors.new("E_PROTOCOL", "Auth", "`kirocrew token` printed an unexpected format"))
		end
		state.token = token
		log.add_secret(token)
		finish(true, nil)
	end)
end

---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.mint(cb)
	if state.waiting then
		table.insert(state.waiting, cb)
		return
	end
	local bin = config.get().kirocrew_bin
	local path = M.exepath(bin)
	if path == "" then
		return vim.schedule(function()
			cb(nil, errors.new("E_CLI", "Auth", string.format("`%s` not found in PATH; set `kirocrew_bin` in setup()", bin)))
		end)
	end
	state.waiting = { cb }
	local started, start_err = pcall(M.system, { path, "token", "--bearer" }, { text = true }, on_exit)
	if not started then
		finish(nil, errors.new("E_CLI", "Auth", "`kirocrew` could not be started: " .. tostring(start_err)))
	end
end

---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.ensure(cb)
	if state.token then
		return vim.schedule(function()
			cb(true, nil)
		end)
	end
	M.mint(cb)
end

function M.invalidate()
	state.token = nil
end

---@return boolean
function M.has_token()
	return state.token ~= nil
end

---@param kind "cookie"|"bearer"|"none"
---@return table<string, string>?
function M.headers(kind)
	if kind == "none" or not state.token then
		return nil
	end
	if kind == "cookie" then
		return { Cookie = string.format("%s=%s", endpoint.cookie_name(), state.token) }
	end
	return { Authorization = "Bearer " .. state.token }
end

function M.reset()
	state = { token = nil, waiting = nil }
	log.clear_secrets()
end

return M
