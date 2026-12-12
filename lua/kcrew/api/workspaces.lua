local client = require("kcrew.gateway.client")
local errors = require("kcrew.gateway.errors")

local M = {}

---@class KcrewWorkspace
---@field name string
---@field path string Directory as the gateway stores it: absolute, or relative to its data home
---@field is_default boolean

---@param payload any Body of `GET /api/workspaces`
---@return KcrewWorkspace[]? list
---@return KcrewGatewayError? err
function M.decode(payload)
	if type(payload) ~= "table" or type(payload.workspaces) ~= "table" then
		return nil, errors.new("E_PROTOCOL", "Workspaces", "unexpected answer to the workspace list")
	end
	local list = {}
	for _, row in ipairs(payload.workspaces) do
		if type(row) == "table" and type(row.name) == "string" and row.name ~= "" then
			table.insert(list, {
				name = row.name,
				path = type(row.path) == "string" and row.path or "",
				is_default = row.is_default == true,
			})
		end
	end
	return list, nil
end

---@param cb fun(list: KcrewWorkspace[]?, err: KcrewGatewayError?)
function M.list(cb)
	client.request({ method = "GET", path = "/api/workspaces", auth = "cookie" }, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			return cb(nil, errors.new("E_PROTOCOL", "Workspaces", "the workspace list answered HTTP " .. response.status))
		end
		cb(M.decode(response.json))
	end)
end

---Registers a workspace on a directory (owner only on the gateway).
---@param name string
---@param dir string Absolute path
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.create(name, dir, cb)
	client.request({
		method = "POST",
		path = "/api/workspaces",
		auth = "cookie",
		json = { name = name, dir = dir },
	}, function(response, err)
		if err or not response then
			return cb(nil, err)
		end
		if response.status ~= 200 then
			local message = type(response.json) == "table" and type(response.json.error) == "string" and response.json.error
				or ("the workspace was not created: HTTP " .. response.status)
			return cb(nil, errors.new("E_PROTOCOL", "Workspaces", message))
		end
		cb(true, nil)
	end)
end

return M
