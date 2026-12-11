local log = require("kcrew.log")

local M = {}

---@class KcrewError
---@field category string
---@field message string

---@param category string
---@param message string
---@param level integer vim.log.levels.*
---@param opts table? Extra vim.notify options, e.g. `id` to replace a previous toast
function M.notify(category, message, level, opts)
	vim.notify(log.redact(message), level, vim.tbl_extend("force", opts or {}, { title = "Kcrew · " .. category }))
end

---@param err KcrewError
function M.error(err)
	M.notify(err.category, err.message, vim.log.levels.ERROR)
end

return M
