local notify = require("kcrew.notify").notify

local M = {}

M.SUBCOMMANDS = { "status", "log", "bots", "chat", "input", "stop", "next", "prev", "attention", "sidebar" }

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

---@param slug string? Bot to open; defaults to the last one used, then `default_bot`, then the picker
---@param opts { split: boolean? }?
function M.chat(slug, opts)
	local chat = require("kcrew.ui.chat")
	local target = slug or chat.last_slug or require("kcrew.config").get().default_bot
	if not target then
		return M.bots()
	end
	chat.open(target, opts)
end

---@param slug string? Defaults to the last bot used, then `default_bot`
---@return string?
local function target(slug)
	local chat = require("kcrew.ui.chat")
	local name = slug or chat.last_slug or require("kcrew.config").get().default_bot
	if not name then
		notify("Chat", "No bot yet: open one with :Kcrew bots.", vim.log.levels.INFO)
	end
	return name
end

---@param slug string?
function M.input(slug)
	local name = target(slug)
	if not name then
		return
	end
	local chat = require("kcrew.ui.chat")
	if vim.fn.bufwinid(chat.uri(name)) == -1 then
		chat.open(name)
	end
	require("kcrew.ui.input").open(name)
end

---@param _ string?
function M.next(_)
	require("kcrew.ui.chat").go("next")
end

---@param _ string?
function M.prev(_)
	require("kcrew.ui.chat").go("prev")
end

---@param _ string?
function M.attention(_)
	require("kcrew.ui.chat").go("attention")
end

---@param _ string?
function M.sidebar(_)
	require("kcrew.ui.sidebar").toggle()
end

---@param slug string?
function M.stop(slug)
	local name = target(slug)
	if name then
		require("kcrew.ui.chat").stop(name)
	end
end

---@param arglead string
---@param cmdline string
---@return string[]
function M.complete(arglead, cmdline)
	local candidates = M.SUBCOMMANDS
	if cmdline:match("^%s*%S+%s+chat%s") or cmdline:match("^%s*%S+%s+input%s") or cmdline:match("^%s*%S+%s+stop%s") then
		candidates = vim.tbl_map(function(bot)
			return bot.slug
		end, require("kcrew.core.bots").list())
	end
	return vim.tbl_filter(function(candidate)
		return vim.startswith(candidate, arglead)
	end, candidates)
end

---@param args string?
function M.command(args)
	local name, rest = vim.trim(args or ""):match("^(%S*)%s*(.*)$")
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
	M[name](rest ~= "" and rest or nil)
end

return M
