local bots = require("kcrew.core.bots")
local bus = require("kcrew.core.bus")
local chats = require("kcrew.core.chats")
local highlights = require("kcrew.ui.highlights")
local markdown = require("kcrew.ui.markdown")
local notify = require("kcrew.notify").notify
local refs = require("kcrew.ui.refs")
local render = require("kcrew.ui.render")

local M = {}

---@param name string
---@return string
local function icon(name)
	return require("kcrew.ui.icons").get(name)
end

M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_chat")
M.HEADER_NAMESPACE = vim.api.nvim_create_namespace("kcrew_chat_header")
M.SCHEME = "kcrew://bot/"
M.CONVERSATION_SCHEME = "kcrew://chat/"

---@type string?
M.last_slug = nil

---@class KcrewView
---@field slug string
---@field rendered KcrewRendered?
---@field loading_older boolean
---@field unseen boolean? New content arrived while the reader was not at the bottom
---@field pending_key string? What the last render showed of the unconfirmed state (placeholder, pending messages)

---@type table<string, string> Highlight of the gutter mark by role
local SIGN_GROUPS = {
	user = "KcrewUser",
	assistant = "KcrewBot",
	tool = "KcrewTool",
}

---@type table<integer, KcrewView>
local views = {}

---@type table<string, integer>
local buffers = {}

---@param slug string
---@return string
function M.uri(slug)
	return (chats.get(slug).conversation and M.CONVERSATION_SCHEME or M.SCHEME) .. slug
end

---@param name string
---@return string? id Slug of a bot, or slot key of a conversation
---@return boolean conversation
function M.parse(name)
	local slug = name:match("^kcrew://bot/([^/]+)$")
	if slug then
		return slug, false
	end
	return name:match("^kcrew://chat/([^/]+)$"), true
end

---@param buf integer
---@return KcrewView?
local function view_of(buf)
	return views[buf]
end

---@param slug string
---@return string
local function bot_name(slug)
	if chats.get(slug).conversation then
		return require("kcrew.core.sessions").title(slug) or slug
	end
	for _, bot in ipairs(bots.list()) do
		if bot.slug == slug then
			return bot.display
		end
	end
	return slug
end

---@param slug string
---@return KcrewIdentity
function M.identity_of(slug)
	return { kind = chats.get(slug).conversation and "chat" or "bot", key = slug }
end

---@param buf integer
---@return KcrewIdentity? The chat a buffer shows
function M.identity(buf)
	local view = views[buf]
	return view and M.identity_of(view.slug) or nil
end

---@param slug string
---@return string Name shown for a bot or a conversation
function M.title(slug)
	return bot_name(slug)
end

---@param buf integer
---@param lines string[]
local function write(buf, lines)
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].modified = false
end

---@param buf integer
---@param view KcrewView
local function paint_header(buf, view)
	local chat = chats.get(view.slug)
	local state = chats.busy(view.slug) and "busy" or "idle"
	for _, bot in ipairs(bots.list()) do
		if bot.slug == view.slug and bot.state ~= "idle" then
			state = bot.state
		end
	end
	local summary = string.format("  %s  %d messages", state, chat.total)
	if chat.receipt then
		summary = summary .. " · " .. chat.receipt
	end
	if chat.activity and chat.running then
		summary = summary .. " · " .. chat.activity
	end
	if view.unseen then
		summary = summary .. " · ↓ new messages"
	end
	if chat.has_more then
		summary = summary .. " · older messages above"
	end
	vim.api.nvim_buf_clear_namespace(buf, M.HEADER_NAMESPACE, 0, -1)
	vim.api.nvim_buf_set_extmark(buf, M.HEADER_NAMESPACE, 0, 0, {
		virt_lines_above = true,
		virt_lines = { { { bot_name(view.slug), "KcrewHeader" }, { summary, "KcrewBotDim" } } },
	})
end

---@param win integer
---@param view KcrewView
---@return table
local function capture(win, view)
	local rendered = view.rendered
	if not rendered then
		return { bottom = true }
	end
	local info = vim.api.nvim_win_call(win, function()
		return { cursor = vim.fn.line("."), top = vim.fn.line("w0"), last = vim.fn.line("$") }
	end)
	if info.cursor >= info.last then
		return { bottom = true }
	end
	local function anchor(lnum)
		local span = render.span_at(rendered.index, lnum)
		return span and { id = span.id, offset = lnum - span.first } or nil
	end
	return { cursor = anchor(info.cursor), top = anchor(info.top) }
end

---@param rendered KcrewRendered
---@param anchor { id: string, offset: integer }?
---@return integer?
local function locate(rendered, anchor)
	if not anchor then
		return nil
	end
	for _, span in ipairs(rendered.index) do
		if span.id == anchor.id then
			return math.min(span.first + anchor.offset, span.last)
		end
	end
	return nil
end

---@param win integer
---@param view KcrewView
---@param anchor table
local function restore(win, view, anchor)
	local rendered = view.rendered
	if not rendered then
		return
	end
	if anchor.bottom then
		pcall(vim.api.nvim_win_set_cursor, win, { math.max(#rendered.lines, 1), 0 })
		return
	end
	local lnum, top = locate(rendered, anchor.cursor), locate(rendered, anchor.top)
	if lnum then
		vim.api.nvim_win_call(win, function()
			vim.fn.winrestview({ lnum = lnum, topline = top or lnum, col = 0 })
		end)
	end
end

---@param buf integer
---@return integer? Columns of the widest window that shows the chat
local function chat_width(buf)
	local width
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		width = math.max(width or 0, vim.api.nvim_win_get_width(win) - 6)
	end
	return width and math.max(width, 20) or nil
end

---@param buf integer
function M.render(buf)
	local view = view_of(buf)
	if not view or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local chat = chats.get(view.slug)
	local rendered = render.build(chats.display(chat), {
		bot_name = bot_name(view.slug),
		now = os.time(),
		approval = chat.approval,
		question = chat.question,
		cards = require("kcrew.core.cards").all(),
		placeholder = chats.wants_placeholder(chat),
		markdown = require("kcrew.config").get().chat.markdown,
		width = chat_width(buf),
	})
	if #rendered.lines == 0 then
		rendered.lines = { "No messages yet." }
	end
	local anchors = {}
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		anchors[win] = capture(win, view)
	end
	local previous_lines = view.rendered and #view.rendered.lines or 0
	for _, anchor in pairs(anchors) do
		if not anchor.bottom and #rendered.lines > previous_lines then
			view.unseen = true
		end
	end
	view.rendered = rendered
	view.pending_key = tostring(chats.wants_placeholder(chat)) .. "|" .. #chats.pending_messages(chat)
	write(buf, rendered.lines)
	if require("kcrew.config").get().chat.markdown then
		markdown.scope(buf, rendered.markdown)
	end
	vim.api.nvim_buf_clear_namespace(buf, M.NAMESPACE, 0, -1)
	for _, mark in ipairs(rendered.marks) do
		vim.api.nvim_buf_set_extmark(buf, M.NAMESPACE, mark.lnum - 1, mark.col, {
			end_col = mark.end_col,
			hl_group = mark.group,
			priority = mark.priority,
		})
	end
	paint_header(buf, view)
	if require("kcrew.config").get().chat.signs then
		for _, span in ipairs(rendered.index) do
			vim.api.nvim_buf_set_extmark(buf, M.NAMESPACE, span.first - 1, 0, {
				sign_text = "▎",
				sign_hl_group = SIGN_GROUPS[span.role] or "KcrewNotice",
			})
		end
	end
	for win, anchor in pairs(anchors) do
		if vim.api.nvim_win_is_valid(win) then
			restore(win, view, anchor)
			vim.api.nvim_win_call(win, function()
				if vim.fn.line("w0") == 1 then
					vim.fn.winrestview({ topfill = 1 })
				end
			end)
		end
	end
end

---@param buf integer
---@param message string
local function paint_message(buf, message)
	local view = view_of(buf)
	if view then
		view.rendered = nil
	end
	write(buf, { message })
	vim.api.nvim_buf_clear_namespace(buf, M.NAMESPACE, 0, -1)
	vim.api.nvim_buf_clear_namespace(buf, M.HEADER_NAMESPACE, 0, -1)
end

---@param cb fun()
local function with_roster(cb)
	if #bots.list() > 0 then
		return cb()
	end
	bots.refresh(function()
		cb()
	end)
end

---@param chat KcrewChat
---@return boolean
local function has_cards(chat)
	for _, message in ipairs(chat.messages) do
		if message.role == "card" and message.card then
			return true
		end
	end
	return false
end

---@param buf integer
function M.reload(buf)
	local view = view_of(buf)
	if not view then
		return
	end
	local chat = chats.get(view.slug)
	if not chat.loaded then
		paint_message(buf, "Loading…")
	end
	with_roster(function()
		chats.refresh(view.slug, function(_, message)
			require("kcrew.core.live").ensure()
			if not vim.api.nvim_buf_is_valid(buf) then
				return
			end
			if message then
				if not chat.loaded then
					return paint_message(buf, "Unable to load this chat: " .. message)
				end
				return notify("Chat", message, vim.log.levels.WARN)
			end
			if not view.rendered then
				M.render(buf)
			end
			chats.sync_pending(view.slug)
			if has_cards(chat) then
				require("kcrew.core.cards").refresh()
			end
		end)
	end)
end

---@param buf integer
local function load_older(buf)
	local view = view_of(buf)
	if not view or view.loading_older or not chats.get(view.slug).has_more then
		return
	end
	view.loading_older = true
	chats.load_older(view.slug, function(_, message)
		view.loading_older = false
		if message then
			return notify("Chat", message, vim.log.levels.WARN)
		end
	end)
end

---@param buf integer
---@return KcrewSpan?
---@return KcrewMessage?
local function message_at(buf)
	local view = view_of(buf)
	if not view or not view.rendered then
		return nil, nil
	end
	local span, position = render.span_at(view.rendered.index, vim.fn.line("."))
	if not span or not position then
		return nil, nil
	end
	return span, chats.display(chats.get(view.slug))[position]
end

---@param text string
---@param what string
local function copy(text, what)
	vim.fn.setreg('"', text)
	pcall(vim.fn.setreg, "+", text)
	notify("Chat", "Copied " .. what, vim.log.levels.INFO)
end

local function open_ref()
	local ref = refs.at(vim.api.nvim_get_current_line(), vim.fn.col("."))
	if not ref then
		return notify("Chat", "No file reference under the cursor.", vim.log.levels.INFO)
	end
	local path = refs.resolve(ref.path, vim.fn.getcwd())
	if not path then
		return notify("Chat", "No readable file for that reference.", vim.log.levels.INFO)
	end
	local previous = vim.fn.win_getid(vim.fn.winnr("#"))
	if previous ~= 0 and previous ~= vim.api.nvim_get_current_win() then
		local target = vim.api.nvim_win_get_buf(previous)
		if not view_of(target) then
			vim.api.nvim_set_current_win(previous)
		end
	end
	vim.cmd.edit(vim.fn.fnameescape(path))
	pcall(vim.api.nvim_win_set_cursor, 0, { ref.first, 0 })
end

---@param buf integer
local function references_to_quickfix(buf)
	local span = message_at(buf)
	if not span then
		return notify("Chat", "Put the cursor on a message first.", vim.log.levels.INFO)
	end
	local items = {}
	for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, span.first - 1, span.last, false)) do
		for _, ref in ipairs(refs.extract(line)) do
			local path = refs.resolve(ref.path, vim.fn.getcwd())
			if path then
				table.insert(items, { filename = path, lnum = ref.first, text = vim.trim(line) })
			end
		end
	end
	if #items == 0 then
		return notify("Chat", "No readable file reference in this message.", vim.log.levels.INFO)
	end
	vim.fn.setqflist({}, " ", { title = "Kcrew references", items = items })
	vim.cmd.copen()
end

---@param lines string[]
---@param first integer First content line of the block
---@param last integer
local function open_scratch(lines, first, last)
	local fence = lines[first - 1] or ""
	local language = fence:match("^%s*```%s*([%w_%-%+%.]+)")
	vim.cmd.vnew()
	local scratch = vim.api.nvim_get_current_buf()
	vim.bo[scratch].buftype = "nofile"
	vim.bo[scratch].bufhidden = "wipe"
	vim.bo[scratch].swapfile = false
	vim.api.nvim_buf_set_lines(scratch, 0, -1, false, vim.list_slice(lines, first, last))
	if language then
		vim.bo[scratch].filetype = language
	end
end

---@param buf integer
local function open_in_app(buf)
	local view = view_of(buf)
	if not view then
		return
	end
	chats.open_in_app(view.slug, function(_, message)
		if message then
			notify("Chat", message, vim.log.levels.WARN)
		end
	end)
end

---@param slug string
function M.stop(slug)
	local function go()
		chats.stop(slug, function(ok, message)
			if not ok then
				notify("Chat", message or "the turn was not stopped", vim.log.levels.WARN)
			end
		end)
	end
	if chats.busy(slug) and chats.tool_running(chats.get(slug)) then
		require("honcho").menu("Stop the turn?", {
			{ label = "Stop now", desc = "a tool call is still running", icon = icon("stop"), color = "danger", action = go },
			{ label = "Keep running", icon = icon("keep"), action = function() end },
		})
	else
		go()
	end
end

---@param slug string
local function fresh_start(slug)
	require("honcho").menu("Start from a clean context?", {
		{
			label = "Clear the context",
			desc = "the bot forgets this conversation; the transcript stays",
			icon = icon("fresh"),
			color = "warning",
			action = function()
				chats.fresh_start(slug, function(ok, message)
					if not ok or message then
						notify("Chat", message or "the conversation was not cleared", vim.log.levels.WARN)
					end
				end)
			end,
		},
		{ label = "Cancel", icon = icon("cancel"), action = function() end },
	})
end

---@param slug string
---@param action "approved"|"rejected"|"trust_command"
---@param request_id string? The approval the user was looking at, when a menu stood in between
local function decide(slug, action, request_id)
	chats.decide(slug, action, function(ok, message)
		if not ok then
			notify("Chat", message or "the decision was not sent", vim.log.levels.WARN)
		end
	end, request_id)
end

---@param slug string
local function approve(slug)
	local chat = chats.get(slug)
	if not chat.approval then
		return notify("Chat", "Nothing is waiting for an approval.", vim.log.levels.INFO)
	end
	local request_id = chat.approval.request_id
	if not chats.needs_confirmation(chat) then
		return decide(slug, "approved", request_id)
	end
	require("honcho").menu("This looks destructive. Approve?", {
		{
			label = "Refuse",
			desc = "safe choice",
			icon = icon("refuse"),
			color = "success",
			action = function()
				decide(slug, "rejected", request_id)
			end,
		},
		{
			label = "Approve anyway",
			desc = chat.approval.tool,
			icon = icon("approve"),
			color = "danger",
			action = function()
				decide(slug, "approved", request_id)
			end,
		},
		{ label = "Decide later", icon = icon("cancel"), action = function() end },
	})
end

---@param slug string
local function always_allow(slug)
	local approval = chats.get(slug).approval
	if not approval then
		return notify("Chat", "Nothing is waiting for an approval.", vim.log.levels.INFO)
	end
	if chats.needs_confirmation(chats.get(slug)) then
		return notify("Chat", "This looks destructive: it can be approved once (ga), never for good.", vim.log.levels.WARN)
	end
	require("honcho").menu("Always allow this command?", {
		{ label = "Cancel", desc = "nothing is changed", icon = icon("cancel"), action = function() end },
		{
			label = "Always allow",
			desc = approval.tool,
			icon = icon("always"),
			color = "warning",
			action = function()
				decide(slug, "trust_command", approval.request_id)
			end,
		},
	})
end

---@param slug string
local function answer(slug)
	local card = chats.get(slug).question
	if not card then
		return notify("Chat", "No question is waiting.", vim.log.levels.INFO)
	end
	local answers = {}
	local function ask(position)
		local item = card.questions[position]
		if not item then
			return chats.answer(slug, answers, function(ok, message)
				if not ok then
					notify("Chat", message or "the answer was not sent", vim.log.levels.WARN)
				end
			end, card.ask_id)
		end
		if item.multi then
			return notify("Chat", "This question takes several choices: answer it in the app (go).", vim.log.levels.INFO)
		end
		local menu = {}
		for _, option in ipairs(item.options) do
			table.insert(menu, {
				label = option.label,
				desc = option.description,
				icon = icon("answer"),
				action = function()
					answers[item.question] = option.label
					ask(position + 1)
				end,
			})
		end
		table.insert(menu, {
			label = "Other…",
			desc = "type your own answer",
			icon = icon("other"),
			action = function()
				vim.ui.input({ prompt = item.question .. " " }, function(text)
					if text and vim.trim(text) ~= "" then
						answers[item.question] = vim.trim(text)
						ask(position + 1)
					end
				end)
			end,
		})
		require("honcho").menu(item.header ~= "" and item.header or "Question", menu)
	end
	ask(1)
end

---@param slug string
local function dismiss(slug)
	chats.answer(slug, nil, function(ok, message)
		if not ok then
			notify("Chat", message or "the question was not dismissed", vim.log.levels.WARN)
		end
	end)
end

---@param lines string[]
---@param span KcrewSpan?
---@return boolean
local function has_references(lines, span)
	if not span then
		return false
	end
	for _, line in ipairs(vim.list_slice(lines, span.first, span.last)) do
		for _, ref in ipairs(refs.extract(line)) do
			if refs.resolve(ref.path, vim.fn.getcwd()) then
				return true
			end
		end
	end
	return false
end

---@param message KcrewMessage?
---@return KcrewCard? The card of the message when it still waits for a decision
local function pending_card(message)
	if not message or message.role ~= "card" or not message.card then
		return nil
	end
	local card = require("kcrew.core.cards").get(message.card.id)
	return card and card.status == "pending" and card or nil
end

---@param buf integer
---@param lnum integer?
---@param id string? Match the options of this message instead of a line
---@return KcrewOptionLine?
local function options_at(buf, lnum, id)
	local view = view_of(buf)
	for _, entry in ipairs(view and view.rendered and view.rendered.options or {}) do
		if (id and entry.id == id) or (lnum and lnum >= entry.first and lnum <= entry.last) then
			return entry
		end
	end
	return nil
end

---One reply to pick: it goes to the message box as a draft, never sent.
---@param slug string
---@param entry KcrewOptionLine
local function options_menu(slug, entry)
	local items = {}
	if not entry.active then
		table.insert(items, {
			label = "These options are old: a newer answer came since",
			action = false,
		})
	end
	for _, label in ipairs(entry.labels) do
		table.insert(items, {
			label = label,
			desc = entry.active and "goes to the message box" or "old option",
			icon = icon("answer"),
			action = function()
				require("kcrew.ui.input").open(slug, { draft = label })
			end,
		})
	end
	require("honcho").menu(entry.active and "Reply with…" or "Old options", items)
end

---@param card KcrewCard?
local function decline_card(card)
	if not card then
		return notify("Chat", "Put the cursor on a card that waits for a decision.", vim.log.levels.INFO)
	end
	require("honcho").menu("Decline this card?", {
		{ label = "Keep it", desc = "nothing is changed", icon = icon("keep"), action = function() end },
		{
			label = "Decline",
			desc = "the bot is told; nothing is applied",
			icon = icon("decline"),
			color = "danger",
			action = function()
				require("kcrew.core.cards").decline(card, function(ok, message)
					if not ok then
						notify("Chat", message or "the card was not declined", vim.log.levels.WARN)
					end
				end)
			end,
		},
	})
end

---The gateway applies a card only for the app itself, one step after the other: here the card is read, then
---opened in the app or declined.
---@param card KcrewCard?
---@param buf integer
local function card_menu(card, buf)
	if not card then
		return notify("Chat", "Put the cursor on a card that waits for a decision.", vim.log.levels.INFO)
	end
	local items = {
		{ label = "Card · " .. (card.title ~= "" and card.title or card.kind), action = false },
		{ label = "Risk: " .. (card.risk ~= "" and card.risk or "normal"), action = false },
	}
	if card.reason ~= "" then
		table.insert(items, { label = "Why: " .. require("kcrew.ui.format").truncate(card.reason, 120), action = false })
	end
	for _, change in ipairs(card.changes) do
		for _, line in ipairs(render.change_lines(change)) do
			table.insert(items, { label = line, action = false })
		end
	end
	table.insert(items, require("kcrew.ui.menus").separator())
	table.insert(items, {
		label = "Apply here",
		icon = icon("approve"),
		disabled = "only the app applies a card",
		action = function() end,
	})
	table.insert(items, {
		label = "Open in the app to apply",
		desc = "the card waits in the chat of the bot",
		icon = icon("app"),
		color = "success",
		action = function()
			open_in_app(buf)
		end,
	})
	table.insert(items, {
		label = "Decline",
		desc = "the bot is told; nothing is applied",
		icon = icon("decline"),
		color = "danger",
		action = function()
			decline_card(card)
		end,
	})
	table.insert(items, { label = "Keep it", icon = icon("keep"), action = function() end })
	require("honcho").menu("Apply a card?", items)
end

---@param message KcrewMessage?
---@param chat KcrewChat
---@return "message"|"all"|nil
local function fork_scope(message, chat)
	if not chat.slot_key or #chat.messages == 0 then
		return nil
	end
	if
		message
		and (message.role == "user" or message.role == "assistant")
		and not message.pending
		and not message.id:find("|", 1, true)
	then
		return "message"
	end
	return "all"
end

---@param buf integer
local function menu(buf)
	local view = view_of(buf)
	if not view then
		return
	end
	local slug = view.slug
	local chat = chats.get(slug)
	local span, message = message_at(buf)
	local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	local cursor = vim.fn.line(".")
	local block
	if span then
		for _, candidate in ipairs(render.code_blocks(lines, span.first, span.last)) do
			if cursor >= candidate.first - 1 and cursor <= candidate.last + 1 then
				block = candidate
			end
		end
	end
	local ref = refs.at(vim.api.nvim_get_current_line(), vim.fn.col("."))
	local reply_options = span and options_at(buf, nil, span.id) or nil
	local menus = require("kcrew.ui.menus")
	local ctx = {
		approval = chat.approval ~= nil,
		destructive = chat.approval ~= nil and chats.needs_confirmation(chat),
		question = chat.question ~= nil,
		busy = chats.busy(slug),
		message = message and message.role or nil,
		block = block ~= nil,
		ref = ref ~= nil and refs.resolve(ref.path, vim.fn.getcwd()) ~= nil,
		refs = has_references(lines, span),
		tool = message ~= nil and message.role == "tool" and message.tool ~= nil,
		card = pending_card(message) ~= nil,
		options = reply_options and (reply_options.active and "active" or "old") or nil,
		conversation = chat.conversation == true,
		fork = fork_scope(message, chat),
		nav = menus.nav_context(slug, true),
	}
	local ui = require("kcrew.ui.sessions")
	local key = chat.slot_key or slug
	local actions = {
		approve = function()
			approve(slug)
		end,
		refuse = function()
			decide(slug, "rejected")
		end,
		always = function()
			always_allow(slug)
		end,
		answer = function()
			answer(slug)
		end,
		dismiss = function()
			dismiss(slug)
		end,
		stop = function()
			M.stop(slug)
		end,
		open_ref = open_ref,
		copy_block = function()
			copy(table.concat(vim.list_slice(lines, block.first, block.last), "\n"), "the code block")
		end,
		scratch = function()
			open_scratch(lines, block.first, block.last)
		end,
		tool_detail = function()
			if message and message.tool then
				require("kcrew.ui.detail").open(message.tool)
			end
		end,
		copy_message = function()
			if message then
				copy(message.tool and message.tool.title or message.text, "the message")
			end
		end,
		list_refs = function()
			references_to_quickfix(buf)
		end,
		write = function()
			require("kcrew.ui.input").open(slug)
		end,
		open_in_app = function()
			open_in_app(buf)
		end,
		fresh_start = function()
			fresh_start(slug)
		end,
		decline_card = function()
			decline_card(pending_card(message))
		end,
		apply_card = function()
			card_menu(pending_card(message), buf)
		end,
		options = function()
			if reply_options then
				options_menu(slug, reply_options)
			end
		end,
		dashboard = function()
			require("kcrew.ui.inspect").open(slug, "dashboard")
		end,
		inspect = function()
			require("honcho").menu("Inspect · " .. bot_name(slug), require("kcrew.ui.inspect").menu_items(slug))
		end,
		fork = function()
			ui.fork(key, ctx.fork == "message" and message and message.id or nil)
		end,
		search = function()
			ui.search(slug)
		end,
		rename = function()
			ui.rename(key)
		end,
		model = function()
			ui.choose_model(key)
		end,
		close = function()
			ui.close(key)
		end,
	}
	require("honcho").menu(bot_name(slug), menus.chat_items(ctx, actions))
end

---@param buf integer
---@param direction 1|-1
local function jump(buf, direction)
	local view = view_of(buf)
	if not view or not view.rendered then
		return
	end
	local cursor = vim.fn.line(".")
	local target
	if direction > 0 then
		for _, span in ipairs(view.rendered.index) do
			if span.first > cursor then
				target = span.first
				break
			end
		end
	else
		for position = #view.rendered.index, 1, -1 do
			local span = view.rendered.index[position]
			if span.first < cursor then
				target = span.first
				break
			end
		end
	end
	if target then
		vim.api.nvim_win_set_cursor(0, { target, 0 })
	end
end

---@param win integer
local function apply_window(win)
	local config = require("kcrew.config").get()
	require("kcrew.ui.window").apply(win, {
		wrap = true,
		linebreak = true,
		number = config.chat.number,
		relativenumber = config.chat.relativenumber,
		signcolumn = config.chat.signs and "yes:1" or "no",
		numberwidth = 4,
		foldmethod = "manual",
		foldenable = false,
	})
end

---@param buf integer
local function keymaps(buf)
	local function map(lhs, fn, desc)
		vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, desc = "Kcrew: " .. desc })
	end
	map("<CR>", function()
		local view = view_of(buf)
		local entry = view and options_at(buf, vim.fn.line("."))
		if view and entry then
			return options_menu(view.slug, entry)
		end
		menu(buf)
	end, "message actions, or the options of the answer")
	map("]m", function()
		jump(buf, 1)
	end, "next message")
	map("[m", function()
		jump(buf, -1)
	end, "previous message")
	map("gf", function()
		open_ref()
	end, "open the file reference")
	map("go", function()
		open_in_app(buf)
	end, "open in the app")
	map("gc", function()
		decline_card(pending_card(select(2, message_at(buf))))
	end, "decline the card under the cursor")
	map("gQ", function()
		references_to_quickfix(buf)
	end, "file references to the quickfix list")
	map("]b", function()
		M.go("next")
	end, "next bot")
	map("[b", function()
		M.go("prev")
	end, "previous bot")
	local function slug_map(lhs, fn, desc)
		map(lhs, function()
			local view = view_of(buf)
			if view then
				fn(view.slug)
			end
		end, desc)
	end
	slug_map("ga", approve, "approve the tool call")
	slug_map("gA", always_allow, "always allow this command")
	slug_map("gd", function(slug)
		decide(slug, "rejected")
	end, "refuse the tool call")
	slug_map("gq", answer, "answer the question")
	slug_map("gx", dismiss, "dismiss the question")
	for _, lhs in ipairs({ "i", "a" }) do
		map(lhs, function()
			local view = view_of(buf)
			if view then
				require("kcrew.ui.input").open(view.slug)
			end
		end, "write a message")
	end
	map("<C-c>", function()
		local view = view_of(buf)
		if view then
			M.stop(view.slug)
		end
	end, "stop the turn")
	map("R", function()
		M.reload(buf)
	end, "refresh")
	map("q", function()
		if #vim.api.nvim_tabpage_list_wins(0) > 1 then
			vim.cmd.close()
		else
			vim.cmd.bdelete()
		end
	end, "close")
end

---@param slug string
local function close_windows(slug)
	local buf = buffers[slug]
	if not buf or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		if #vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win)) > 1 then
			pcall(vim.api.nvim_win_close, win, true)
		else
			vim.api.nvim_win_call(win, function()
				vim.cmd.enew()
			end)
		end
	end
	pcall(vim.api.nvim_buf_delete, buf, { force = true })
end

---@param buf integer
---@param slug string
function M.attach(buf, slug)
	if views[buf] then
		return
	end
	views[buf] = { slug = slug, loading_older = false }
	buffers[slug] = buf
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].filetype = "kcrew"
	vim.bo[buf].modifiable = false
	pcall(vim.treesitter.language.register, "markdown", "kcrew")
	pcall(vim.treesitter.start, buf, "markdown")
	keymaps(buf)
	require("kcrew.core.live").ensure()
	require("kcrew.core.presence").start()
	require("kcrew.ui.activity").start()
	chats.follow(slug, function()
		return #vim.fn.win_findbuf(buf) > 0
	end)
	local unsubscribe = {
		bus.on("chat:updated", function(updated)
			if updated == slug and vim.api.nvim_buf_is_valid(buf) then
				M.render(buf)
				if vim.api.nvim_get_current_buf() == buf then
					chats.mark_read(slug)
				end
			end
		end),
		bus.on("chat:receipt", function(updated)
			local view = view_of(buf)
			if updated == slug and view and view.rendered and vim.api.nvim_buf_is_valid(buf) then
				paint_header(buf, view)
				local chat = chats.get(slug)
				local key = tostring(chats.wants_placeholder(chat)) .. "|" .. #chats.pending_messages(chat)
				if key ~= view.pending_key then
					M.render(buf)
				end
			end
		end),
		bus.on("cards:updated", function()
			local view = view_of(buf)
			if view and view.rendered and vim.api.nvim_buf_is_valid(buf) and has_cards(chats.get(slug)) then
				M.render(buf)
			end
		end),
		bus.on("session:title", function(key)
			local view = view_of(buf)
			if key == slug and view and view.rendered and vim.api.nvim_buf_is_valid(buf) then
				paint_header(buf, view)
			end
		end),
		bus.on("session:closed", function(key)
			if key == slug then
				vim.schedule(function()
					close_windows(slug)
				end)
			end
		end),
		bus.on("chat:error", function(failed, message)
			if failed == slug then
				notify("Chat", "Updates paused: " .. message .. " Press R to retry.", vim.log.levels.WARN)
			end
		end),
	}
	local group = vim.api.nvim_create_augroup("kcrew_chat_" .. buf, { clear = true })
	vim.api.nvim_create_autocmd("BufWinEnter", {
		group = group,
		buffer = buf,
		callback = function()
			apply_window(vim.api.nvim_get_current_win())
		end,
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = group,
		buffer = buf,
		callback = function()
			if view_of(buf) and view_of(buf).rendered then
				M.reload(buf)
				chats.mark_read(slug)
			end
		end,
	})
	vim.api.nvim_create_autocmd("CursorMoved", {
		group = group,
		buffer = buf,
		callback = function()
			if vim.fn.line(".") <= 2 then
				load_older(buf)
			end
			local view = view_of(buf)
			if view and view.unseen and vim.fn.line(".") >= vim.fn.line("$") then
				view.unseen = false
				paint_header(buf, view)
			end
		end,
	})
	vim.api.nvim_create_autocmd("WinScrolled", {
		group = group,
		callback = function(args)
			local win = tonumber(args.match)
			if not win or not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then
				return
			end
			vim.api.nvim_win_call(win, function()
				local view = vim.fn.winsaveview()
				if view.topline == 1 and view.topfill == 0 then
					vim.fn.winrestview({ topfill = 1 })
				end
			end)
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = group,
		buffer = buf,
		callback = function()
			for _, off in ipairs(unsubscribe) do
				off()
			end
			views[buf] = nil
			if buffers[slug] == buf then
				buffers[slug] = nil
			end
			require("kcrew.ui.input").release(slug)
		end,
	})
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		apply_window(win)
	end
end

---@param slug string
---@return integer
local function buffer_for(slug)
	local existing = buffers[slug]
	if existing and vim.api.nvim_buf_is_valid(existing) then
		return existing
	end
	local buf = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(buf, M.uri(slug))
	M.attach(buf, slug)
	return buf
end

---@param buf integer
---@param name string Buffer name opened by `:edit` or a session restore
function M.attach_uri(buf, name)
	local slug, conversation = M.parse(name)
	if not slug then
		return
	end
	highlights.setup()
	if conversation then
		chats.open_conversation(slug)
	end
	M.attach(buf, slug)
	M.reload(buf)
end

---@param win integer
---@return boolean True for the windows that only support the chat (the message input)
local function is_support_window(win)
	local name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
	return name:find("kcrew://bot/[^/]+/input$") ~= nil
end

---Chat window to reuse: the current one, else one already showing a chat, else the first that is not a support window.
---@return integer
local function main_window()
	local current = vim.api.nvim_get_current_win()
	if not is_support_window(current) then
		return current
	end
	local fallback
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if not is_support_window(win) then
			if view_of(vim.api.nvim_win_get_buf(win)) then
				return win
			end
			fallback = fallback or win
		end
	end
	return fallback or current
end

---@param fn fun(slug: string, win: integer)
function M.each_window(fn)
	for buf, view in pairs(views) do
		if vim.api.nvim_buf_is_valid(buf) then
			for _, win in ipairs(vim.fn.win_findbuf(buf)) do
				fn(view.slug, win)
			end
		end
	end
end

---Moves every window that shows the chat to its last line, as a conversation does when you speak.
---@param slug string
function M.scroll_to_bottom(slug)
	local buf = buffers[slug]
	if not buf or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local last = vim.api.nvim_buf_line_count(buf)
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		pcall(vim.api.nvim_win_set_cursor, win, { last, 0 })
	end
end

---@param slug string
---@return KcrewRendered? What the chat of that bot or conversation shows now
function M.rendered(slug)
	local buf = buffers[slug]
	local view = buf and view_of(buf)
	return view and view.rendered or nil
end

---@return string? Slug of the chat shown in the current buffer
function M.current_slug()
	local view = view_of(vim.api.nvim_get_current_buf())
	return view and view.slug or nil
end

---@param slug string
---@return integer? Window of the current tab that shows the chat
function M.window_for(slug)
	local buf = buffers[slug]
	if not buf or not vim.api.nvim_buf_is_valid(buf) then
		return nil
	end
	local current = vim.api.nvim_get_current_win()
	local linked = vim.w[current].kcrew_chat_win
	if linked and vim.api.nvim_win_is_valid(linked) and vim.api.nvim_win_get_buf(linked) == buf then
		return linked
	end
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		if vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage() then
			return win
		end
	end
end

---Opens the message menu of a chat, in the window that shows it.
---@param slug string
function M.open_menu(slug)
	local win = M.window_for(slug)
	if not win then
		return notify("Chat", "That chat is not shown beside its box.", vim.log.levels.WARN)
	end
	vim.api.nvim_set_current_win(win)
	menu(vim.api.nvim_win_get_buf(win))
end

---@param kind "next"|"prev"|"attention"
function M.go(kind)
	local function pick()
		local from = M.current_slug() or M.last_slug
		local bot
		if kind == "attention" then
			bot = bots.next_waiting(from)
		else
			bot = bots.neighbor(from, kind == "next" and 1 or -1)
		end
		if not bot then
			local text = kind == "attention" and "No other bot is waiting for you." or "There is no other bot."
			return notify("Bots", text, vim.log.levels.INFO)
		end
		M.open(bot.slug)
	end
	if kind ~= "attention" and #bots.list() > 0 then
		return pick()
	end
	bots.refresh(function(_, message)
		if message and #bots.list() == 0 then
			return notify("Bots", message, vim.log.levels.WARN)
		end
		pick()
	end)
end

---@param slug string
---@param opts { split: boolean? }?
function M.open(slug, opts)
	highlights.setup()
	local buf = buffer_for(slug)
	vim.api.nvim_set_current_win(main_window())
	if opts and opts.split then
		vim.cmd.vsplit()
	end
	vim.api.nvim_win_set_buf(0, buf)
	apply_window(vim.api.nvim_get_current_win())
	M.last_slug = slug
	M.reload(buf)
	require("kcrew.ui.input").sync()
end

---@param key string Slot key of a conversation
---@param opts { split: boolean? }?
function M.open_conversation(key, opts)
	chats.open_conversation(key)
	M.open(key, opts)
end

---Scrolls to a message, loading older pages while it is not there yet.
---@param slug string
---@param message_id string
---@param cb fun(found: boolean)?
function M.reveal(slug, message_id, cb)
	local attempts = 0
	local function finish(found)
		if cb then
			cb(found)
		end
	end
	local function step()
		local buf = buffers[slug]
		local view = buf and view_of(buf)
		if not buf or not view or not view.rendered then
			return finish(false)
		end
		for _, span in ipairs(view.rendered.index) do
			if span.id == message_id then
				local win = vim.fn.bufwinid(buf)
				if win ~= -1 then
					pcall(vim.api.nvim_win_set_cursor, win, { span.first, 0 })
					vim.api.nvim_win_call(win, function()
						vim.cmd("normal! zz")
					end)
				end
				return finish(true)
			end
		end
		attempts = attempts + 1
		if attempts > 20 or not chats.get(slug).has_more then
			return finish(false)
		end
		chats.load_older(slug, function(_, message)
			if message then
				return finish(false)
			end
			vim.schedule(step)
		end)
	end
	step()
end

function M.reset()
	views = {}
	buffers = {}
	M.last_slug = nil
end

return M
