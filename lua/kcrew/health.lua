local compat = require("kcrew.compat")
local instance = require("kcrew.api.instance")

local M = {}

---@alias KcrewHealthStatus "ok"|"warn"|"error"|"info"

---@class KcrewHealthItem
---@field status KcrewHealthStatus
---@field message string

M.system = vim.system
M.exepath = vim.fn.exepath

---@param name string
---@return boolean
M.has_module = function(name)
	return (pcall(require, name))
end

---@generic T
---@param start fun(cb: fun(value: T?, err: KcrewGatewayError?))
---@param timeout_ms integer
---@return T? value
---@return KcrewGatewayError? err
local function wait_for(start, timeout_ms)
	local done, value, err = false, nil, nil
	start(function(v, e)
		done, value, err = true, v, e
	end)
	vim.wait(timeout_ms, function()
		return done
	end, 20)
	if not done then
		return nil, { code = "E_TIMEOUT", category = "Health", message = "no answer in time" }
	end
	return value, err
end

---@return KcrewInstance? instance
---@return KcrewGatewayError? err
M.probe = function()
	return wait_for(instance.probe, 3500)
end

---@return boolean? ok
---@return KcrewGatewayError? err
M.verify = function()
	return wait_for(instance.authenticate, 6000)
end

---@param cmd string[]
---@return string? stdout
local function run(cmd)
	local ok, result = pcall(function()
		return M.system(cmd, { text = true }):wait(5000)
	end)
	if not ok or not result or result.code ~= 0 then
		return nil
	end
	return vim.trim(result.stdout or "")
end

---@param items KcrewHealthItem[]
---@param status KcrewHealthStatus
---@param message string
local function add(items, status, message)
	table.insert(items, { status = status, message = message })
end

---@param items KcrewHealthItem[]
local function check_neovim(items)
	if vim.fn.has("nvim-0.10") == 1 then
		local v = vim.version()
		add(items, "ok", string.format("Neovim %d.%d.%d (>= 0.10 required)", v.major, v.minor, v.patch))
	else
		add(items, "error", "Neovim >= 0.10 is required")
	end
end

---@param items KcrewHealthItem[]
local function check_dependencies(items)
	if M.has_module("snacks") then
		add(items, "ok", "snacks.nvim found")
	else
		add(items, "error", "snacks.nvim not found (required for pickers)")
	end
	if M.has_module("honcho") then
		local problem = require("kcrew.compat").honcho_problem()
		if problem then
			add(items, "warn", problem)
		else
			add(items, "ok", "honcho.nvim found")
		end
	else
		add(items, "error", "honcho.nvim not found (required for menus and confirmations)")
	end
end

---@param items KcrewHealthItem[]
local function check_kirocrew(items)
	local bin = require("kcrew.config").get().kirocrew_bin
	local path = M.exepath(bin)
	if path == "" then
		add(
			items,
			"error",
			string.format("`%s` not found in PATH; set `kirocrew_bin` in setup() (needed to obtain the token)", bin)
		)
		return
	end
	local out = run({ path, "--version" })
	if not out then
		add(items, "error", string.format("`%s --version` failed", path))
		return
	end
	add(
		items,
		"ok",
		string.format("%s (the CLI is only used to obtain the token; the gateway version is checked below)", out)
	)
end

---@param items KcrewHealthItem[]
---@return boolean reachable
local function check_gateway(items)
	local address = instance.address()
	local inst, err = M.probe()
	if not inst then
		local hint = err and err.code == "E_OFFLINE" and "start the Kiro Crew app, or set `gateway.port` / KIROCREW_PORT"
			or (err and err.message or "no answer")
		add(items, "warn", string.format("gateway not reachable at %s: %s", address, hint))
		return false
	end
	local verdict = compat.classify(inst.version, "gateway")
	local series = compat.series("gateway")
	if verdict == "tested" then
		add(items, "ok", string.format("gateway %s reachable at %s (tested series: %s)", inst.version, address, series))
	elseif verdict == "newer" then
		add(
			items,
			"warn",
			string.format(
				"gateway %s is newer than the tested series (%s): it should work, report any drift",
				inst.version,
				series
			)
		)
	else
		add(
			items,
			"warn",
			string.format("gateway %s is not supported (tested series: %s): read-only mode", inst.version, series)
		)
	end
	return true
end

---@param items KcrewHealthItem[]
local function check_token(items)
	local ok, err = M.verify()
	if ok then
		add(items, "ok", "token obtained from the CLI and accepted by the gateway")
	else
		add(items, "error", "token check failed: " .. (err and err.message or "unknown error"))
	end
end

---@param items KcrewHealthItem[]
local function check_curl(items)
	local path = M.exepath("curl")
	if path == "" then
		add(items, "error", "`curl` not found in PATH (required for HTTP)")
		return
	end
	local out = run({ path, "--version" })
	add(items, "ok", out and out:match("^[^\n]+") or (path .. " found"))
end

---@param items KcrewHealthItem[]
local function check_log(items)
	add(items, "info", "log file: " .. require("kcrew.log").path())
end

---@return KcrewHealthItem[]
function M.collect()
	local items = {}
	check_neovim(items)
	check_dependencies(items)
	check_kirocrew(items)
	check_curl(items)
	if check_gateway(items) then
		check_token(items)
	end
	check_log(items)
	return items
end

function M.check()
	vim.health.start("kcrew")
	for _, item in ipairs(M.collect()) do
		vim.health[item.status](item.message)
	end
end

return M
