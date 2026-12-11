local bots = require("kcrew.core.bots")
local notify = require("kcrew.notify").notify

local M = {}

---@param slug string
function M.copy_slug(slug)
	vim.fn.setreg('"', slug)
	pcall(vim.fn.setreg, "+", slug)
	notify("Bots", string.format("Copied `%s`", slug), vim.log.levels.INFO)
end

---@param bot KcrewBot
---@return table[] items honcho menu items
function M.items(bot)
	return {
		{
			label = "Open in the app",
			desc = "opens the bot in the app",
			action = function()
				bots.open_in_app(bot, function(_, message)
					if message then
						notify("Bots", message, vim.log.levels.WARN)
					end
				end)
			end,
		},
		{
			label = "Inspect the bot",
			desc = "briefing, rules, goals, activity",
			action = function()
				require("honcho").menu("Inspect · " .. bot.display, require("kcrew.ui.inspect").menu_items(bot.slug))
			end,
		},
		{
			label = "Copy the slug",
			desc = bot.slug,
			action = function()
				M.copy_slug(bot.slug)
			end,
		},
	}
end

---@param bot KcrewBot
function M.open(bot)
	require("honcho").menu(bot.display, M.items(bot))
end

---@class KcrewNavContext
---@field cycle boolean Offer next / previous bot (relative to the chat on screen)
---@field bots integer Number of bots
---@field waiting KcrewBot? Next bot, other than the current one, that waits for the user
---@field muted boolean Notifications are muted by a duration

---@param label string
---@param desc string?
---@param action fun()
---@return table
local function entry(label, desc, action)
	return { label = label, desc = desc, action = action }
end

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
		table.insert(items, entry("Next bot waiting for me", ctx.waiting.display, run("attention")))
	end
	if ctx.cycle and ctx.bots > 1 then
		table.insert(items, entry("Next bot", nil, run("next")))
		table.insert(items, entry("Previous bot", nil, run("prev")))
	end
	if ctx.muted then
		table.insert(items, entry("Unmute notifications", nil, run("mute", "off")))
	else
		table.insert(items, entry("Mute notifications", "30 minutes", run("mute", "30m")))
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
---@field busy boolean A turn is running
---@field message string? Role of the message under the cursor
---@field block boolean The cursor is in a code block
---@field ref boolean The cursor is on a readable file reference
---@field refs boolean The message under the cursor mentions file references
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
---@field stop fun()
---@field open_ref fun()
---@field copy_block fun()
---@field scratch fun()
---@field tool_detail fun()
---@field copy_message fun()
---@field list_refs fun()
---@field write fun()
---@field open_in_app fun()
---@field fresh_start fun()
---@field fork fun()
---@field inspect fun()
---@field search fun()
---@field rename fun()
---@field model fun()
---@field close fun()

---Items of the chat menu, most useful first: what waits for the user, then what is under the cursor, then the rest.
---@param ctx KcrewChatMenuContext
---@param act KcrewChatActions
---@return table[]
function M.chat_items(ctx, act)
	local items = {}
	local function add(label, desc, action)
		table.insert(items, entry(label, desc, action))
	end
	if ctx.approval then
		add("Approve the tool call", nil, act.approve)
		add("Refuse the tool call", nil, act.refuse)
		if not ctx.destructive then
			add("Always allow this command", "asks for confirmation", act.always)
		end
	end
	if ctx.question then
		add("Answer the question", nil, act.answer)
		add("Dismiss the question", nil, act.dismiss)
	end
	if ctx.tool then
		add("Show details", "input and output of the tool call", act.tool_detail)
		add("Open in the app", "opens the chat in the app", act.open_in_app)
	end
	if ctx.card then
		add("Decline the card", "the bot is told; nothing is applied", act.decline_card)
	end
	if ctx.ref then
		add("Open the file reference", nil, act.open_ref)
	end
	if ctx.block then
		add("Copy the code block", nil, act.copy_block)
		add("Open the code block in a scratch buffer", nil, act.scratch)
	end
	if ctx.busy then
		add("Stop the turn", nil, act.stop)
	end
	if ctx.message then
		add("Copy the message", ctx.message, act.copy_message)
	end
	if ctx.refs then
		add("List the file references (quickfix)", nil, act.list_refs)
	end
	add("Write a message", nil, act.write)
	if ctx.fork then
		add(
			ctx.fork == "message" and "Fork from this message" or "Fork the conversation",
			"a copy to explore from",
			act.fork
		)
	end
	add("Search the history", nil, act.search)
	vim.list_extend(items, M.navigation(ctx.nav))
	if ctx.conversation then
		add("Rename", nil, act.rename)
		add("Change the model", nil, act.model)
		add("Close the conversation", "asks for confirmation", act.close)
	else
		add("Inspect this bot", "briefing, rules, goals, activity", act.inspect)
		if not ctx.tool then
			add("Open in the app", "opens the bot in the app", act.open_in_app)
		end
		add("Start from a clean context", "asks for confirmation", act.fresh_start)
	end
	return items
end

---@class KcrewLauncherContext
---@field nav KcrewNavContext
---@field bot KcrewBot? Bot of the last chat
---@field closed boolean A conversation closed from this Neovim can be reopened
---@field file boolean The current buffer is a file that can be sent
---@field diagnostics boolean The current buffer has diagnostics

---Items of the general menu (`:Kcrew`): what the user is most likely to want first.
---@param ctx KcrewLauncherContext
---@return table[]
function M.launcher_items(ctx)
	local items = {}
	local function add(label, desc, action)
		table.insert(items, entry(label, desc, action))
	end
	local navigation = M.navigation(ctx.nav)
	if ctx.nav.waiting then
		table.insert(items, table.remove(navigation, 1))
	end
	if ctx.bot then
		add("Chat", ctx.bot.display, run("chat"))
	end
	add("Bots", "picker", run("bots"))
	add("Chats", "conversations", run("chats"))
	if ctx.closed then
		add("Reopen the last closed chat", nil, run("resume"))
	end
	if ctx.bot then
		add("Write a message", ctx.bot.display, run("input"))
	end
	if ctx.file then
		add("Send this file path to a bot", nil, run("send", "file"))
	end
	if ctx.diagnostics then
		add("Send the diagnostics to a bot", nil, run("send", "diagnostics"))
	end
	vim.list_extend(items, navigation)
	add("Usage", "credits spent", run("usage"))
	add("Lessons", "read-only", run("lessons"))
	add("Scheduled jobs", "read-only", run("crons"))
	add("Status", nil, run("status"))
	add("Log", nil, run("log"))
	add("Health", ":checkhealth kcrew", function()
		vim.cmd("checkhealth kcrew")
	end)
	return items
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
	require("honcho").menu(
		"Kcrew",
		M.launcher_items(M.launcher_context()),
		{ border_color = require("kcrew.config").get().menu.border_color }
	)
end

return M
