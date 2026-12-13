local chats = require("kcrew.core.chats")
local notify = require("kcrew.notify").notify
local refs = require("kcrew.ui.refs")
local render = require("kcrew.ui.render")
local state = require("kcrew.ui.chat.state")

local icon, view_of = state.icon, state.view_of

local M = {}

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
	if span.hint then
		return span, nil
	end
	local shift = view.rendered.index[1].hint and 1 or 0
	return span, chats.display(chats.get(view.slug))[position - shift]
end

---@param text string
---@param what string
local function copy(text, what)
	vim.fn.setreg('"', text)
	pcall(vim.fn.setreg, "+", text)
	notify("Chat", "Copied " .. what, vim.log.levels.INFO)
end

local function open_ref()
	if not require("kcrew.ui.keys").open_ref_under_cursor() then
		notify("Chat", "No readable file reference under the cursor.", vim.log.levels.INFO)
	end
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
		require("kcrew.ui.menus").confirm({
			title = "Stop the turn?",
			lines = { "a tool call is still running" },
			label = "Stop now",
			icon = icon("stop"),
			color = "danger",
			on_confirm = go,
		})
	else
		go()
	end
end

---@param slug string
local function fresh_start(slug)
	require("kcrew.ui.menus").confirm({
		title = "Start from a clean context?",
		lines = { "the bot forgets this conversation; the transcript stays" },
		label = "Clear the context",
		icon = icon("fresh"),
		color = "warning",
		on_confirm = function()
			chats.fresh_start(slug, function(ok, message)
				if not ok or message then
					notify("Chat", message or "the conversation was not cleared", vim.log.levels.WARN)
				end
			end)
		end,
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
	require("kcrew.ui.menus").menu("This looks destructive. Approve?", {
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
		return notify("Chat", "This looks destructive: it can be approved once, never for good.", vim.log.levels.WARN)
	end
	require("kcrew.ui.menus").confirm({
		title = "Always allow this command?",
		lines = { approval.tool },
		label = "Always allow",
		icon = icon("always"),
		color = "warning",
		on_confirm = function()
			decide(slug, "trust_command", approval.request_id)
		end,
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
				require("kcrew.ui.menus").input({ prompt = item.question .. " " }, function(text)
					if text and vim.trim(text) ~= "" then
						answers[item.question] = vim.trim(text)
						ask(position + 1)
					end
				end)
			end,
		})
		require("kcrew.ui.menus").menu(item.header ~= "" and item.header or "Question", menu)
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
	require("kcrew.ui.menus").menu(entry.active and "Reply with…" or "Old options", items)
end

---@param card KcrewCard?
local function decline_card(card)
	if not card then
		return notify("Chat", "Put the cursor on a card that waits for a decision.", vim.log.levels.INFO)
	end
	require("kcrew.ui.menus").confirm({
		title = "Decline this card?",
		lines = { "the bot is told; nothing is applied" },
		label = "Decline",
		icon = icon("decline"),
		color = "danger",
		on_confirm = function()
			require("kcrew.core.cards").decline(card, function(ok, message)
				if not ok then
					notify("Chat", message or "the card was not declined", vim.log.levels.WARN)
				end
			end)
		end,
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
	require("kcrew.ui.menus").menu("Apply a card?", items)
end

M.message_at = message_at
M.copy = copy
M.open_ref = open_ref
M.references_to_quickfix = references_to_quickfix
M.open_scratch = open_scratch
M.open_in_app = open_in_app
M.fresh_start = fresh_start
M.decide = decide
M.approve = approve
M.always_allow = always_allow
M.answer = answer
M.dismiss = dismiss
M.has_references = has_references
M.pending_card = pending_card
M.options_at = options_at
M.options_menu = options_menu
M.decline_card = decline_card
M.card_menu = card_menu

return M
