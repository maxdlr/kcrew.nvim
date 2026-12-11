local app = require("kcrew.api.app")
local config = require("kcrew.config")
local instance = require("kcrew.api.instance")
local notify = require("kcrew.notify").notify

local M = {}

M.INTERVAL_MS = 1000
M.defer = vim.defer_fn

local TOAST_ID = "kcrew_app_start"

---@type fun()[]?
local waiting

local function finish()
	local callbacks = waiting or {}
	waiting = nil
	for _, cb in ipairs(callbacks) do
		cb()
	end
end

---@param attempts_left integer
local function wait_for_gateway(attempts_left)
	instance.probe(function(_, err)
		if not err then
			notify("App", "Kiro Crew is up.", vim.log.levels.INFO, { id = TOAST_ID })
			return finish()
		end
		if attempts_left <= 1 then
			notify(
				"App",
				"Kiro Crew was started but its gateway did not answer in time.",
				vim.log.levels.WARN,
				{ id = TOAST_ID }
			)
			return finish()
		end
		M.defer(function()
			wait_for_gateway(attempts_left - 1)
		end, M.INTERVAL_MS)
	end)
end

---Starts the Kiro Crew app when the gateway is unreachable, then runs `cb` (also when nothing was started).
---Only for commands the user typed: never called from background reads.
---@param cb fun()
function M.ensure(cb)
	local options = config.get().app
	if not options.autostart then
		return cb()
	end
	if waiting then
		return table.insert(waiting, cb)
	end
	waiting = { cb }
	instance.probe(function(_, err)
		if not err or err.code ~= "E_OFFLINE" then
			return finish()
		end
		notify("App", "Starting Kiro Crew…", vim.log.levels.INFO, { id = TOAST_ID })
		app.launch(function(ok, launch_err)
			if not ok then
				notify(
					"App",
					launch_err and launch_err.message or "the app was not started",
					vim.log.levels.WARN,
					{ id = TOAST_ID }
				)
				return finish()
			end
			wait_for_gateway(math.max(1, math.ceil(options.start_timeout_ms / M.INTERVAL_MS)))
		end)
	end)
end

function M.reset()
	waiting = nil
end

return M
