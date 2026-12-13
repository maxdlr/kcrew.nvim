local bots = require("kcrew.core.bots")
local icons = require("kcrew.ui.icons")
local notify = require("kcrew.notify").notify

local M = {}

---@param label string
---@param desc string?
---@param action fun()?
---@param icon string? Name of a glyph of `kcrew.ui.icons`
---@param key string? Shortcut of honcho: one character, never one of `h j k i q g G z / ?`
---@return table
local function entry(label, desc, action, icon, key)
	return {
		label = label,
		desc = desc,
		action = action,
		icon = icon and icons.get(icon) or nil,
		color = icon and icons.color(icon) or nil,
		key = key,
	}
end

M.entry = entry

---An item that opens a submenu of honcho (`<BS>` or `h` goes back).
---@param label string
---@param desc string?
---@param items fun(): table[]
---@param icon string?
---@param key string?
---@return table
local function submenu(label, desc, items, icon, key)
	local item = entry(label, desc, nil, icon, key)
	item.items = items
	return item
end

---@return string The one border color of every menu, dialog and float
function M.border_color()
	return require("kcrew.config").get().menu.border_color
end

---Every menu, dialog and prompt gives the focus back (window, cursor, mode) when it closes, unless what
---was chosen moved it on purpose: see `kcrew.ui.focus`.
---@param title string
---@param items table[]
---@param origin KcrewFocus? Where to give the focus back to, when it is not where the menu is opened
function M.menu(title, items, origin)
	local focus = require("kcrew.ui.focus")
	local guard = focus.guard(origin)
	require("honcho").menu(title, focus.wrap_items(guard, items), {
		border_color = M.border_color(),
		on_close = function()
			guard:finish()
		end,
	})
end

---@param spec table Spec of `honcho.confirm`
function M.confirm(spec)
	local focus = require("kcrew.ui.focus")
	local guard = focus.guard()
	require("honcho").confirm(vim.tbl_extend("force", { border_color = M.border_color() }, spec, {
		on_confirm = guard:wrap(spec.on_confirm),
		on_cancel = guard:wrap(spec.on_cancel),
		on_close = function()
			if spec.on_close then
				spec.on_close()
			end
			guard:finish()
		end,
	}))
end

---@param title string
---@param choices table[]
---@param opts table?
---@param on_done fun(values: any[])
function M.choose(title, choices, opts, on_done)
	local focus = require("kcrew.ui.focus")
	local guard = focus.guard()
	opts = opts or {}
	require("honcho").choose(
		title,
		choices,
		vim.tbl_extend("force", { border_color = M.border_color() }, opts, {
			on_close = function()
				if opts.on_close then
					opts.on_close()
				end
				guard:finish()
			end,
		}),
		guard:wrap(on_done)
	)
end

---@param opts table Options of `vim.ui.input`
---@param on_done fun(text: string?)
function M.input(opts, on_done)
	require("kcrew.ui.focus").input(opts, on_done)
end

---@param spec table Spec of `Snacks.picker`
function M.picker(spec)
	return require("kcrew.ui.focus").picker(spec)
end

---@return table A row that only draws a line between two groups
function M.separator()
	return require("honcho.menu").separator()
end

---Joins groups of items, one separator between two groups that are not empty.
---@param groups table[][]
---@return table[]
function M.join(groups)
	local items = {}
	for _, group in ipairs(groups) do
		if #group > 0 then
			if #items > 0 then
				table.insert(items, M.separator())
			end
			vim.list_extend(items, group)
		end
	end
	return items
end

---@param slug string
function M.copy_slug(slug)
	vim.fn.setreg('"', slug)
	pcall(vim.fn.setreg, "+", slug)
	notify("Bots", string.format("Copied `%s`", slug), vim.log.levels.INFO)
end

---@param bot KcrewBot
---@return table[] items honcho menu items
function M.items(bot)
	return M.join({
		{
			entry("Open in the app", "opens the bot in the app", function()
				bots.open_in_app(bot, function(_, message)
					if message then
						notify("Bots", message, vim.log.levels.WARN)
					end
				end)
			end, "app", "O"),
			entry("Dashboard", "what waits for you, goals, work, links", function()
				require("kcrew.ui.inspect").open(bot.slug, "dashboard")
			end, "dashboard", "d"),
			entry("Artifacts", "documents the bot saved", function()
				require("kcrew.ui.artifacts").open_list(bot.slug)
			end, "artifacts", "A"),
			submenu("Inspect the bot", "briefing, rules, goals, activity", function()
				return require("kcrew.ui.inspect").menu_items(bot.slug)
			end, "inspect", "I"),
		},
		{
			entry("Copy the slug", bot.slug, function()
				M.copy_slug(bot.slug)
			end, "slug", "y"),
		},
	})
end

---@param bot KcrewBot
function M.open(bot)
	M.menu(bot.display, M.items(bot))
end

---@class KcrewNavContext
---@field cycle boolean Offer next / previous bot (relative to the chat on screen)
---@field bots integer Number of bots
---@field waiting KcrewBot? Next bot, other than the current one, that waits for the user
---@field muted boolean Notifications are muted by a duration

---@param command string Subcommand of `:Kcrew`, run through the public API
---@param arg string?
---@return fun()
local function run(command, arg)
	return function()
		require("kcrew")[command](arg)
	end
end

---Navigation and notification actions: only those that apply right now.
---@param ctx KcrewNavContext
---@return table[]
function M.navigation(ctx)
	local items = {}
	if ctx.waiting then
		table.insert(items, entry("Next bot waiting for me", ctx.waiting.display, run("attention"), "attention", "n"))
	end
	if ctx.cycle and ctx.bots > 1 then
		table.insert(items, entry("Next bot", "]b", run("next"), "next", "]"))
		table.insert(items, entry("Previous bot", "[b", run("prev"), "prev", "["))
	end
	if ctx.muted then
		table.insert(items, entry("Unmute notifications", nil, run("mute", "off"), "unmute", "m"))
	else
		table.insert(items, entry("Mute notifications", "30 minutes", run("mute", "30m"), "mute", "m"))
	end
	return items
end

---@param current string? Slug of the chat on screen
---@param cycle boolean
---@return KcrewNavContext
function M.nav_context(current, cycle)
	local list = bots.list()
	return {
		cycle = cycle,
		bots = #list,
		waiting = bots.next_waiting(current or require("kcrew.ui.chat").last_slug),
		muted = require("kcrew.core.presence").mute_left() ~= nil,
	}
end

---@class KcrewChatMenuContext
---@field approval boolean A tool call waits for a decision
---@field destructive boolean That tool call looks destructive (no "always")
---@field question boolean A question waits for an answer
---@field tool boolean The cursor is on a tool call
---@field card boolean The message under the cursor is a card that waits for a decision
---@field options "active"|"old"|nil The message under the cursor ends with `[OPTIONS: ...]`
---@field busy boolean A turn is running
---@field message string? Role of the message under the cursor
---@field block boolean The cursor is in a code block
---@field ref boolean The cursor is on a readable file reference
---@field pr boolean? The cursor is on a GitHub pull request link and prs.nvim is installed
---@field refs boolean The message under the cursor mentions file references
---@field older boolean? Older messages are hidden and some can still be shown
---@field conversation boolean The chat is a conversation of its own, not a bot's DM
---@field fork "message"|"all"|nil What a fork would copy: up to the message under the cursor, the whole chat, or nothing to fork
---@field nav KcrewNavContext

---@class KcrewChatActions
---@field approve fun()
---@field refuse fun()
---@field always fun()
---@field answer fun()
---@field dismiss fun()
---@field decline_card fun()
---@field apply_card fun()
---@field options fun()
---@field stop fun()
---@field open_ref fun()
---@field open_pr fun()?
---@field preview_pr fun()?
---@field copy_block fun()
---@field scratch fun()
---@field tool_detail fun()
---@field copy_message fun()
---@field list_refs fun()
---@field write fun()
---@field load_more fun()
---@field open_in_app fun()
---@field fresh_start fun()
---@field fork fun()
---@field inspect fun(): table[] Items of the Inspect submenu
---@field dashboard fun()
---@field search fun()
---@field rename fun()
---@field model fun()
---@field close fun()

---Items of the chat menu, in groups: what waits for the user, then what is under the cursor, then the
---conversation, the navigation and the bot.
---@param ctx KcrewChatMenuContext
---@param act KcrewChatActions
---@return table[]
function M.chat_items(ctx, act)
	local waiting, cursor, conversation, bot = {}, {}, {}, {}
	local function add(group, label, desc, action, icon, key)
		table.insert(group, entry(label, desc, action, icon, key))
	end
	if ctx.approval then
		add(waiting, "Approve the tool call", nil, act.approve, "approve", "a")
		add(waiting, "Refuse the tool call", nil, act.refuse, "refuse", "r")
		if not ctx.destructive then
			add(waiting, "Always allow this command", "asks for confirmation", act.always, "always", "A")
		end
	end
	if ctx.question then
		add(waiting, "Answer the question", nil, act.answer, "answer", "e")
		add(waiting, "Dismiss the question", nil, act.dismiss, "dismiss", "x")
	end
	if ctx.card then
		add(waiting, "Apply the card", "shows it; the app applies it", act.apply_card, "approve", "p")
		add(waiting, "Decline the card", "the bot is told; nothing is applied", act.decline_card, "decline", "D")
	end
	if ctx.busy then
		add(waiting, "Stop the turn", "<C-c>", act.stop, "stop", "s")
	end
	if ctx.options then
		add(
			cursor,
			ctx.options == "active" and "Reply with an option" or "Old options of this answer",
			"<CR> on the options · the choice goes to the message box",
			act.options,
			"answer",
			"o"
		)
	end
	if ctx.tool then
		add(cursor, "Show details", "input and output of the tool call", act.tool_detail, "details", "v")
		add(cursor, "Open in the app", "go · opens the chat in the app", act.open_in_app, "app", "O")
	end
	if ctx.ref then
		add(cursor, "Open the file reference", "gf", act.open_ref, "ref", "f")
	end
	if ctx.pr then
		add(cursor, "Open the pull request in prs.nvim", "gb", act.open_pr, "ref", "b")
		add(cursor, "Preview the pull request", "K", act.preview_pr, "details", "P")
	end
	if ctx.block then
		add(cursor, "Copy the code block", nil, act.copy_block, "copy", "y")
		add(cursor, "Open the code block in a scratch buffer", nil, act.scratch, "scratch", "Y")
	end
	if ctx.message then
		add(cursor, "Copy the message", ctx.message, act.copy_message, "copy", "c")
	end
	if ctx.refs then
		add(cursor, "List the file references (quickfix)", nil, act.list_refs, "refs", "Q")
	end
	add(conversation, "Write a message", "i", act.write, "write", "w")
	if ctx.older then
		add(conversation, "Load older messages", "<CR> on the first line", act.load_more, "prev", "L")
	end
	if ctx.fork then
		add(
			conversation,
			ctx.fork == "message" and "Fork from this message" or "Fork the conversation",
			"a copy to explore from",
			act.fork,
			"fork",
			"F"
		)
	end
	add(conversation, "Search the history", nil, act.search, "search", "S")
	if ctx.conversation then
		add(bot, "Rename", nil, act.rename, "rename", "R")
		add(bot, "Change the model", nil, act.model, "model", "M")
		add(bot, "Close the conversation", "asks for confirmation", act.close, "close", "C")
	else
		add(bot, "Dashboard", "what waits for you, goals, work, links", act.dashboard, "dashboard", "d")
		table.insert(bot, submenu("Inspect this bot", "briefing, rules, goals, activity", act.inspect, "inspect", "I"))
		if not ctx.tool then
			add(bot, "Open in the app", "go · opens the bot in the app", act.open_in_app, "app", "O")
		end
		add(bot, "Start from a clean context", "asks for confirmation", act.fresh_start, "fresh", "Z")
	end
	return M.join({ waiting, cursor, conversation, M.navigation(ctx.nav), bot })
end

---@class KcrewLauncherContext
---@field nav KcrewNavContext
---@field bot KcrewBot? Bot of the last chat
---@field closed boolean A conversation closed from this Neovim can be reopened
---@field file boolean The current buffer is a file that can be sent
---@field diagnostics boolean The current buffer has diagnostics

---Items of the general menu (`:Kcrew`): attention and chats, then writing, then the reads, then the upkeep.
---@param ctx KcrewLauncherContext
---@return table[]
function M.launcher_items(ctx)
	local chat, write, reads, upkeep = {}, {}, {}, {}
	local navigation = M.navigation(ctx.nav)
	if ctx.nav.waiting then
		table.insert(chat, table.remove(navigation, 1))
	end
	if ctx.bot then
		table.insert(chat, entry("Chat", ctx.bot.display, run("chat"), "chat", "c"))
	end
	table.insert(chat, entry("New bot", "name, goal, workspace", run("new"), "new", "N"))
	table.insert(
		chat,
		entry("New chat", "default agent, no title", function()
			require("kcrew").new_chat()
		end, "newchat", "t")
	)
	table.insert(
		chat,
		entry("New chat…", "choose the agent and a title", function()
			require("kcrew").new_chat({ pick = true })
		end, "newchat", "T")
	)
	table.insert(chat, entry("Bots", "picker", run("bots"), "bots", "b"))
	table.insert(chat, entry("Chats", "conversations", run("chats"), "chats", "C"))
	if ctx.closed then
		table.insert(chat, entry("Reopen the last closed chat", nil, run("resume"), "reopen", "r"))
	end
	if ctx.bot then
		table.insert(write, entry("Write a message", ctx.bot.display, run("input"), "write", "w"))
	end
	if ctx.file then
		table.insert(write, entry("Send this file path to a bot", nil, run("send", "file"), "file", "f"))
	end
	if ctx.diagnostics then
		table.insert(write, entry("Send the diagnostics to a bot", nil, run("send", "diagnostics"), "diagnostics", "x"))
	end
	if ctx.bot then
		table.insert(
			reads,
			entry("Dashboard", ctx.bot.display, run("inspect", "dashboard " .. ctx.bot.slug), "dashboard", "d")
		)
	end
	table.insert(reads, entry("Artifacts", "picker", run("artifacts"), "artifacts", "A"))
	table.insert(reads, entry("Usage", "credits spent", run("usage"), "usage", "u"))
	table.insert(reads, entry("Lessons", "read-only", run("lessons"), "lessons", "l"))
	table.insert(reads, entry("Scheduled jobs", "read-only", run("crons"), "crons", "J"))
	table.insert(upkeep, entry("Status", nil, run("status"), "status", "s"))
	table.insert(upkeep, entry("Log", nil, run("log"), "log", "L"))
	table.insert(
		upkeep,
		entry("Health", ":checkhealth kcrew", function()
			vim.cmd("checkhealth kcrew")
		end, "health", "H")
	)
	vim.list_extend(navigation, upkeep)
	return M.join({ chat, write, reads, navigation })
end

---@return KcrewLauncherContext
function M.launcher_context()
	local chat = require("kcrew.ui.chat")
	local last = chat.last_slug or require("kcrew.config").get().default_bot
	local bot
	for _, candidate in ipairs(bots.list()) do
		if candidate.slug == last then
			bot = candidate
		end
	end
	if not bot and last then
		bot = { slug = last, display = require("kcrew.core.sessions").title(last) or last }
	end
	local buf = vim.api.nvim_get_current_buf()
	local named = vim.bo[buf].buftype == "" and vim.api.nvim_buf_get_name(buf) ~= ""
	return {
		nav = M.nav_context(chat.current_slug(), false),
		bot = bot,
		closed = require("kcrew.core.sessions").last_closed() ~= nil,
		file = named,
		diagnostics = named and #vim.diagnostic.get(buf) > 0,
	}
end

function M.open_launcher()
	M.menu("Kcrew", M.launcher_items(M.launcher_context()))
end

return M
