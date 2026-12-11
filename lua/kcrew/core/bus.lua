local log = require("kcrew.log")

local M = {}

---@type table<string, fun(...)[]>
local handlers = {}

---@param event string
---@param fn fun(...)
---@return fun() unsubscribe
function M.on(event, fn)
	handlers[event] = handlers[event] or {}
	table.insert(handlers[event], fn)
	return function()
		M.off(event, fn)
	end
end

---@param event string
---@param fn fun(...)
function M.off(event, fn)
	local list = handlers[event] or {}
	for index, candidate in ipairs(list) do
		if candidate == fn then
			table.remove(list, index)
			return
		end
	end
end

---@param event string
---@param ... any
function M.emit(event, ...)
	for _, fn in ipairs(vim.list_slice(handlers[event] or {})) do
		local ok, err = pcall(fn, ...)
		if not ok then
			log.error("bus", string.format("handler for %s failed: %s", event, tostring(err)))
		end
	end
end

function M.reset()
	handlers = {}
end

return M
