local config = require("kcrew.config")

local M = {}

M.getenv = function(name)
	return vim.env[name]
end

---@return integer
function M.port()
	local from_env = tonumber(M.getenv("KIROCREW_PORT"))
	if from_env and from_env % 1 == 0 and from_env >= 1 and from_env <= 65535 then
		return from_env
	end
	return config.get().gateway.port
end

---@param path string Starts with "/"
---@return string
function M.url(path)
	return string.format("http://127.0.0.1:%d%s", M.port(), path)
end

---@return string
function M.address()
	return string.format("127.0.0.1:%d", M.port())
end

---@return string
function M.cookie_name()
	return "mc_token_" .. M.port()
end

return M
