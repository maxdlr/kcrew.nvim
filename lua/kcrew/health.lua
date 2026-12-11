local compat = require("kcrew.compat")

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
		add(items, "ok", "honcho.nvim found")
	else
		add(items, "error", "honcho.nvim not found (required for menus and confirmations)")
	end
end

---@param items KcrewHealthItem[]
local function check_kirocrew(items)
	local bin = require("kcrew.config").get().kirocrew_bin
	local path = M.exepath(bin)
	if path == "" then
		add(items, "error", string.format("`%s` not found in PATH; set `kirocrew_bin` in setup()", bin))
		return
	end
	local out = run({ path, "--version" })
	if not out then
		add(items, "error", string.format("`%s --version` failed", path))
		return
	end
	local verdict = compat.classify(out)
	local tested = table.concat(compat.TESTED.kirocrew, ", ")
	if verdict == "tested" then
		add(items, "ok", string.format("%s (tested series: %s)", out, tested))
	elseif verdict == "unknown" then
		add(items, "warn", string.format("could not parse the version from %q", out))
	else
		add(items, "warn", string.format("%s is %s than the tested series (%s)", out, verdict, tested))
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
