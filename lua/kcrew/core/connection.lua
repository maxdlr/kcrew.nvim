local bus = require("kcrew.core.bus")
local compat = require("kcrew.compat")
local instance = require("kcrew.api.instance")
local notify = require("kcrew.notify").notify

local M = {}

---@alias KcrewConnectionState "offline"|"authenticating"|"online"|"online_readonly"

---@class KcrewConnectionSnapshot
---@field state KcrewConnectionState
---@field reason string?
---@field instance KcrewInstance?
---@field verdict KcrewCompat?
---@field port integer

---@type { value: KcrewConnectionState, reason: string?, instance: KcrewInstance?, verdict: KcrewCompat?, terminal: KcrewConnectionState?, waiting: { cb: fun(snapshot: KcrewConnectionSnapshot), silent: boolean? }[]?, warned: table<string, boolean> }
local state =
	{ value = "offline", reason = nil, instance = nil, verdict = nil, terminal = nil, waiting = nil, warned = {} }

---@return KcrewConnectionSnapshot
function M.snapshot()
	return {
		state = state.value,
		reason = state.reason,
		instance = state.instance,
		verdict = state.verdict,
		port = instance.port(),
	}
end

---@return KcrewConnectionState
function M.state()
	return state.value
end

---@param err KcrewGatewayError
---@return string
local function offline_reason(err)
	if err.code == "E_OFFLINE" then
		return string.format("gateway unreachable at %s: start the Kiro Crew app", instance.address())
	end
	if err.code == "E_TIMEOUT" then
		return string.format("the gateway at %s did not answer in time", instance.address())
	end
	if err.category == "Gateway" then
		return string.format("something answers at %s but it is not a Kiro Crew gateway", instance.address())
	end
	return err.message
end

---@param value KcrewConnectionState
---@param reason string?
---@param silent boolean?
local function settle(value, reason, silent)
	local previous = state.terminal
	state.value = value
	state.reason = reason
	state.terminal = value
	bus.emit("connection:state", M.snapshot())
	if silent or previous == value then
		return
	end
	local level = value == "online" and vim.log.levels.INFO or vim.log.levels.WARN
	notify("Connection", M.describe(), level)
end

local function finish()
	local waiting = state.waiting or {}
	state.waiting = nil
	local snapshot = M.snapshot()
	for _, entry in ipairs(waiting) do
		entry.cb(snapshot)
	end
end

---@param inst KcrewInstance
---@param verdict KcrewCompat
---@param silent boolean?
local function warn_if_newer(inst, verdict, silent)
	if verdict ~= "newer" or silent or state.warned[inst.version] then
		return
	end
	state.warned[inst.version] = true
	notify(
		"Version",
		string.format(
			"gateway %s is newer than the tested series (%s): it should work, report any drift",
			inst.version,
			compat.series("gateway")
		),
		vim.log.levels.WARN
	)
end

---@param cb fun(snapshot: KcrewConnectionSnapshot)?
---@param opts { silent: boolean? }?
function M.connect(cb, opts)
	local silent = opts and opts.silent
	if state.waiting then
		table.insert(state.waiting, { cb = cb or function() end, silent = silent })
		return
	end
	state.waiting = { { cb = cb or function() end, silent = silent } }
	state.value = "authenticating"
	bus.emit("connection:state", M.snapshot())

	instance.probe(function(inst, probe_err)
		if probe_err then
			state.instance, state.verdict = nil, nil
			settle("offline", offline_reason(probe_err), silent)
			return finish()
		end
		state.instance = inst
		state.verdict = compat.classify(inst.version, "gateway")
		instance.authenticate(function(_, auth_err)
			if auth_err then
				settle("offline", auth_err.message, silent)
				return finish()
			end
			if state.verdict == "tested" or state.verdict == "newer" then
				settle("online", nil, silent)
				warn_if_newer(inst, state.verdict, silent)
			else
				settle(
					"online_readonly",
					string.format(
						"gateway %s is not supported (tested series: %s): read-only",
						inst.version,
						compat.series("gateway")
					),
					silent
				)
			end
			finish()
		end)
	end)
end

---Runs `cb(true)` once the gateway is usable, or `cb(false, reason)`; connects when it is not yet.
---@param cb fun(ok: boolean, reason: string?)
function M.ensure(cb)
	local current = M.state()
	if current == "online" or current == "online_readonly" then
		return cb(true, nil)
	end
	M.connect(function(snapshot)
		if snapshot.state == "online" or snapshot.state == "online_readonly" then
			return cb(true, nil)
		end
		cb(false, M.describe())
	end, { silent = true })
end

---@return string text
---@return integer level
function M.describe()
	local inst = state.instance
	if state.value == "online" then
		local newer = state.verdict == "newer"
				and string.format(" (newer than the tested series %s)", compat.series("gateway"))
			or ""
		return string.format("Online · Kiro Crew %s%s · port %d", inst and inst.version or "?", newer, instance.port()),
			state.verdict == "newer" and vim.log.levels.WARN or vim.log.levels.INFO
	end
	if state.value == "online_readonly" then
		return string.format("Read-only · %s", state.reason or "unsupported version"), vim.log.levels.WARN
	end
	if state.value == "authenticating" then
		return "Connecting…", vim.log.levels.INFO
	end
	return string.format("Offline · %s", state.reason or "not connected yet (run :Kcrew status)"), vim.log.levels.WARN
end

function M.reset()
	state = { value = "offline", reason = nil, instance = nil, verdict = nil, terminal = nil, waiting = nil, warned = {} }
end

return M
