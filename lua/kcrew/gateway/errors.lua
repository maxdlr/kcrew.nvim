local log = require("kcrew.log")

local M = {}

---@alias KcrewErrorCode "E_OFFLINE"|"E_TIMEOUT"|"E_AUTH"|"E_NOT_FOUND"|"E_PROTOCOL"|"E_UNSUPPORTED"|"E_SERVER"|"E_CLI"

---@class KcrewGatewayError: KcrewError
---@field code KcrewErrorCode

---@param code KcrewErrorCode
---@param category string
---@param message string Redacted on the way in: it can never carry a token
---@return KcrewGatewayError
function M.new(code, category, message)
	return { code = code, category = category, message = log.redact(message) }
end

return M
