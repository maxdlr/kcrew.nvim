local notify = require("kcrew.notify").notify

local M = {}

M.SUBCOMMANDS = { "status", "log", "bots" }

---@param opts table?
---@return string[] errors
function M.setup(opts)
	local config = require("kcrew.config")
	local errors = config.setup(opts)
	require("kcrew.log").setup(config.get().log)
	return errors
end

function M.status()
	local connection = require("kcrew.core.connection")
	connection.connect(function()
		local text, level = connection.describe()
		notify("Status", text, level)
	end, { silent = true })
end

function M.log()
	local path = require("kcrew.log").path()
	if not vim.uv.fs_stat(path) then
		notify("Log", "No log file yet: " .. path, vim.log.levels.INFO)
		return
	end
	vim.cmd.split(vim.fn.fnameescape(path))
end

function M.bots()
	require("kcrew.ui.bots").open()
end

---@param _slug string? Bot to open; used from KC-004 on
function M.chat(_slug)
	notify("Chat", "The chat view is not implemented yet (KC-004).", vim.log.levels.INFO)
end

---@param args string?
function M.command(args)
	local name = vim.trim(args or "")
	if name == "" then
		name = "status"
	end
	if not vim.tbl_contains(M.SUBCOMMANDS, name) then
		notify(
			"Command",
			string.format("unknown subcommand `%s` (available: %s)", name, table.concat(M.SUBCOMMANDS, ", ")),
			vim.log.levels.ERROR
		)
		return
	end
	M[name]()
end

return M
