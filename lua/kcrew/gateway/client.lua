local auth = require("kcrew.gateway.auth")
local endpoint = require("kcrew.gateway.endpoint")
local errors = require("kcrew.gateway.errors")
local http = require("kcrew.gateway.http")

local M = {}

---@class KcrewClientRequest
---@field method string?
---@field path string
---@field auth "cookie"|"bearer"|"none"
---@field headers table<string, string>?
---@field json table|string?
---@field timeout_s integer?
---@field detached boolean? Cut an event-stream answer after its headers

---@param response KcrewHttpResponse
---@return boolean
local function needs_new_token(response)
	return (response.status == 401 or response.status == 403) and response.headers["x-auth-required"] == "true"
end

---@param opts KcrewClientRequest
---@param cb fun(response: KcrewHttpResponse?, err: KcrewGatewayError?)
function M.request(opts, cb)
	local function credentials()
		return auth.headers(opts.auth) or {}
	end

	local function send(replayed)
		local headers = vim.tbl_extend("force", opts.headers or {}, credentials())
		local transport = opts.detached and http.request_detached or http.request
		transport({
			method = opts.method,
			url = endpoint.url(opts.path),
			headers = headers,
			json = opts.json,
			timeout_s = opts.timeout_s,
		}, function(response, err)
			if err then
				return cb(nil, err)
			end
			if opts.auth == "none" or not needs_new_token(response) then
				return cb(response, nil)
			end
			if replayed then
				return cb(nil, errors.new("E_AUTH", "Auth", "the gateway rejected a freshly issued token"))
			end
			auth.invalidate()
			auth.mint(function(_, mint_err)
				if mint_err then
					return cb(nil, mint_err)
				end
				send(true)
			end)
		end)
	end

	if opts.auth == "none" then
		return send(false)
	end
	auth.ensure(function(_, err)
		if err then
			return cb(nil, err)
		end
		send(false)
	end)
end

return M
