local notify = require("kcrew.notify").notify

local M = {}

M.SUBCOMMANDS = {
	"status",
	"log",
	"bots",
	"chat",
	"input",
	"stop",
	"next",
	"prev",
	"attention",
	"sidebar",
	"send",
	"mute",
	"menu",
	"chats",
	"resume",
	"inspect",
	"usage",
	"lessons",
	"crons",
}

---@type table<string, boolean> Subcommands that talk to the gateway: they start the app when it is not running
local NEEDS_GATEWAY = {
	status = true,
	bots = true,
	chat = true,
	input = true,
	next = true,
	prev = true,
	attention = true,
	sidebar = true,
	menu = true,
	chats = true,
	resume = true,
	inspect = true,
}

---Closes the WebSocket and stops the polling when Neovim exits. Safe to call again.
function M.watch_exit()
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = vim.api.nvim_create_augroup("kcrew_exit", { clear = true }),
		callback = function()
			for _, name in ipairs({ "kcrew.core.live", "kcrew.core.scheduler", "kcrew.ui.activity" }) do
				if package.loaded[name] then
					package.loaded[name].reset()
				end
			end
		end,
	})
end

---@param opts table?
---@return string[] errors
function M.setup(opts)
	local config = require("kcrew.config")
	local errors = config.setup(opts)
	require("kcrew.log").setup(config.get().log)
	M.watch_exit()
	return errors
end

function M.status()
	local connection = require("kcrew.core.connection")
	connection.connect(function()
		local text, level = connection.describe()
		notify("Status", text .. "\n" .. require("kcrew.core.live").describe(), level)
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

function M.menu()
	require("kcrew.ui.menus").open_launcher()
end

function M.chats()
	require("kcrew.ui.chats").open()
end

function M.resume()
	require("kcrew.ui.sessions").resume()
end

---@param args string? `[days] [day|model|agent|channel|session]`
function M.usage(args)
	local days, by = 7, "day"
	for _, word in ipairs(vim.split(vim.trim(args or ""), "%s+", { trimempty = true })) do
		if tonumber(word) then
			days = math.max(1, math.min(30, math.floor(tonumber(word) or 7)))
		elseif vim.tbl_contains(require("kcrew.api.ops").USAGE_GROUPS, word) then
			by = word
		else
			return notify("Usage", "Usage: :Kcrew usage [days (1-30)] [day|model|agent|channel|session]", vim.log.levels.INFO)
		end
	end
	require("kcrew.ui.ops").open("usage", { days = days, by = by })
end

function M.lessons()
	require("kcrew.ui.ops").open("lessons")
end

function M.crons()
	require("kcrew.ui.ops").open("crons")
end

---@param args string? `<briefing|rules|goals|activity> [bot]`
function M.inspect(args)
	local words = vim.split(vim.trim(args or ""), "%s+", { trimempty = true })
	local inspect = require("kcrew.ui.inspect")
	local kinds = require("kcrew.api.inspect").KINDS
	local kind, slug = words[1], words[2]
	if not kind or not vim.tbl_contains(kinds, kind) then
		return notify("Inspect", "Usage: :Kcrew inspect <" .. table.concat(kinds, "|") .. "> [bot]", vim.log.levels.INFO)
	end
	slug = slug or require("kcrew.ui.chat").last_slug or require("kcrew.config").get().default_bot
	if not slug then
		return notify("Inspect", "No bot yet: open one with :Kcrew bots.", vim.log.levels.INFO)
	end
	inspect.open(slug, kind)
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

---Puts a reference to the current file (or, in Visual mode, the selected lines) in the message box of the last bot used.
function M.send_file()
	local range
	if vim.fn.mode():find("^[vV\22]") then
		local first, last = vim.fn.line("v"), vim.fn.line(".")
		range = { line1 = math.min(first, last), line2 = math.max(first, last) }
		vim.cmd.normal({ vim.keycode("<Esc>"), bang = true })
	end
	require("kcrew.ui.send").run(range and "selection" or "file", nil, range)
end

---@param args string? `[selection|file|diagnostics] [bot]`
---@param range { line1: integer, line2: integer }? Set when the command was given a range
function M.send(args, range)
	local words = vim.split(vim.trim(args or ""), "%s+", { trimempty = true })
	local kinds = require("kcrew.ui.send").KINDS
	---@type string?, string?
	local kind, slug
	if words[1] and vim.tbl_contains(kinds, words[1]) then
		kind, slug = words[1], words[2]
	else
		slug = words[1]
	end
	require("kcrew.ui.send").run(kind or (range and "selection" or "file"), slug, range)
end

---@param args string? Duration (`30m`, `2h`, `45s`) or `off`; empty shows the state
function M.mute(args)
	local presence = require("kcrew.core.presence")
	local text = vim.trim(args or "")
	if text == "" then
		local left = presence.mute_left()
		local state = left and string.format("Muted for %d more minute(s).", math.ceil(left / 60))
			or (presence.muted() and "Muted by the `notify.mute` option." or "Not muted.")
		return notify("Mute", state, vim.log.levels.INFO)
	end
	local seconds, err = presence.parse_duration(text)
	if not seconds then
		return notify("Mute", err or "invalid duration", vim.log.levels.ERROR)
	end
	presence.mute(seconds)
	notify(
		"Mute",
		seconds > 0 and ("Notifications muted for " .. text .. ". The statusline keeps counting.")
			or "Notifications back on.",
		vim.log.levels.INFO
	)
end

---@return string Text for lualine (empty when everything is calm)
function M.statusline()
	local text = require("kcrew.core.presence").statusline()
	local running = require("kcrew.ui.activity").running_text()
	if running == "" then
		return text
	end
	return text == "" and ("kcrew " .. running) or (text .. " " .. running)
end

---@return string Name of the bot whose chat is the current buffer, then the running conversations, for a tab or window title
function M.title()
	local running = require("kcrew.ui.activity").running_text()
	local slug = require("kcrew.ui.chat").current_slug()
	local name = ""
	if slug then
		name = slug
		for _, bot in ipairs(require("kcrew.core.bots").list()) do
			if bot.slug == slug then
				name = bot.display
			end
		end
	end
	return vim.trim(name .. " " .. running)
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
	local function slugs()
		return vim.tbl_map(function(bot)
			return bot.slug
		end, require("kcrew.core.bots").list())
	end
	if cmdline:match("^%s*%S+%s+usage%s") then
		candidates = vim.list_extend({ "7", "30" }, require("kcrew.api.ops").USAGE_GROUPS)
	elseif cmdline:match("^%s*%S+%s+inspect%s+%S+%s") then
		candidates = slugs()
	elseif cmdline:match("^%s*%S+%s+inspect%s") then
		candidates = require("kcrew.api.inspect").KINDS
	elseif cmdline:match("^%s*%S+%s+send%s") then
		candidates = vim.list_extend(vim.deepcopy(require("kcrew.ui.send").KINDS), slugs())
	elseif
		cmdline:match("^%s*%S+%s+chat%s")
		or cmdline:match("^%s*%S+%s+input%s")
		or cmdline:match("^%s*%S+%s+stop%s")
	then
		candidates = slugs()
	end
	return vim.tbl_filter(function(candidate)
		return vim.startswith(candidate, arglead)
	end, candidates)
end

---@param args string?
---@param range { line1: integer, line2: integer }?
function M.command(args, range)
	local name, rest = vim.trim(args or ""):match("^(%S*)%s*(.*)$")
	if name == "" then
		name = "menu"
	end
	if not vim.tbl_contains(M.SUBCOMMANDS, name) then
		notify(
			"Command",
			string.format("unknown subcommand `%s` (available: %s)", name, table.concat(M.SUBCOMMANDS, ", ")),
			vim.log.levels.ERROR
		)
		return
	end
	M.watch_exit()
	local function run()
		M[name](rest ~= "" and rest or nil, range)
	end
	if NEEDS_GATEWAY[name] then
		return require("kcrew.core.starter").ensure(run)
	end
	run()
end

return M
