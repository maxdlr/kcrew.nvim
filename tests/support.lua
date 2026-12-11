local M = {}

M.VERSION = "0.15.0"

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")

---@param name string
---@return string
function M.read_fixture(name)
	return table.concat(vim.fn.readfile(root .. "/fixtures/" .. M.VERSION .. "/" .. name), "\n")
end

---@param name string
---@return any
function M.json_fixture(name)
	return vim.json.decode(M.read_fixture(name))
end

---@param predicate fun(): boolean
---@param timeout_ms integer?
function M.wait(predicate, timeout_ms)
	assert(vim.wait(timeout_ms or 3000, predicate, 10), "timed out while waiting for the condition")
end

---@param code KcrewErrorCode
---@param message string?
---@return KcrewGatewayError
function M.err(code, message)
	return require("kcrew.gateway.errors").new(code, "Test", message or code)
end

return M
