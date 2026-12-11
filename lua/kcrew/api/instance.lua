local auth = require("kcrew.gateway.auth")
local client = require("kcrew.gateway.client")
local endpoint = require("kcrew.gateway.endpoint")
local errors = require("kcrew.gateway.errors")

local M = {}

---@class KcrewInstance
---@field version string
---@field edition string
---@field id string

M.PROBE_TIMEOUT_S = 3

---@return integer
function M.port()
	return endpoint.port()
end

---@return string
function M.address()
	return endpoint.address()
end

---@param cb fun(instance: KcrewInstance?, err: KcrewGatewayError?)
function M.probe(cb)
	client.request(
		{ method = "GET", path = "/api/health", auth = "none", timeout_s = M.PROBE_TIMEOUT_S },
		function(response, err)
			if err then
				return cb(nil, err)
			end
			local body = response.json
			if
				response.status ~= 200
				or type(body) ~= "table"
				or body.app ~= "kirocrew"
				or type(body.version) ~= "string"
			then
				return cb(nil, errors.new("E_PROTOCOL", "Gateway", "the answer is not from a Kiro Crew gateway"))
			end
			cb({
				version = body.version,
				edition = type(body.edition) == "string" and body.edition or "",
				id = type(body.gateway_id) == "string" and body.gateway_id or "",
			}, nil)
		end
	)
end

---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.verify(cb)
	client.request({ method = "GET", path = "/api/version", auth = "cookie" }, function(response, err)
		if err then
			return cb(nil, err)
		end
		if response.status == 200 and type(response.json) == "table" and type(response.json.version) == "string" then
			return cb(true, nil)
		end
		if response.status == 401 or response.status == 403 then
			return cb(nil, errors.new("E_AUTH", "Auth", "the gateway rejected the token"))
		end
		cb(
			nil,
			errors.new(
				"E_PROTOCOL",
				"Gateway",
				string.format("unexpected answer to the token check (HTTP %d)", response.status)
			)
		)
	end)
end

---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.authenticate(cb)
	auth.ensure(function(_, auth_err)
		if auth_err then
			return cb(nil, auth_err)
		end
		M.verify(function(ok, verify_err)
			if verify_err and verify_err.code == "E_AUTH" then
				auth.invalidate()
			end
			cb(ok, verify_err)
		end)
	end)
end

return M
