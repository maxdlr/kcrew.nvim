local config = require("kcrew.config")
local errors = require("kcrew.gateway.errors")

local M = {}

M.system = vim.system
M.exepath = vim.fn.exepath

---@param slot_key string?
---@param cb fun(ok: boolean?, err: KcrewGatewayError?)
function M.open(slot_key, cb)
	if type(slot_key) ~= "string" or slot_key == "" then
		return vim.schedule(function()
			cb(nil, errors.new("E_PROTOCOL", "App", "this bot has no chat yet: open it once in the app first"))
		end)
	end
	local bin = config.get().kirocrew_bin
	local path = M.exepath(bin)
	if path == "" then
		return vim.schedule(function()
			cb(nil, errors.new("E_CLI", "App", string.format("`%s` not found in PATH; set `kirocrew_bin` in setup()", bin)))
		end)
	end
	local started, start_err = pcall(M.system, { path, "open", slot_key }, { text = true }, function(result)
		vim.schedule(function()
			if result.code ~= 0 then
				local first = vim.trim((result.stderr or ""):match("[^\r\n]+") or "")
				return cb(
					nil,
					errors.new(
						"E_CLI",
						"App",
						string.format("`kirocrew open` failed (exit %d): %s", result.code, first:sub(1, 160))
					)
				)
			end
			cb(true, nil)
		end)
	end)
	if not started then
		vim.schedule(function()
			cb(nil, errors.new("E_CLI", "App", "`kirocrew` could not be started: " .. tostring(start_err)))
		end)
	end
end

return M
