local chats = require("kcrew.core.chats")
local render = require("kcrew.ui.render")
local state = require("kcrew.ui.chat.state")
local actions_of = require("kcrew.ui.chat.actions")

local bot_name, view_of = state.bot_name, state.view_of
local approve, decide, always_allow, answer, dismiss =
	actions_of.approve, actions_of.decide, actions_of.always_allow, actions_of.answer, actions_of.dismiss
local message_at, options_at, has_references, pending_card =
	actions_of.message_at, actions_of.options_at, actions_of.has_references, actions_of.pending_card
local open_ref, copy, open_scratch, references_to_quickfix =
	actions_of.open_ref, actions_of.copy, actions_of.open_scratch, actions_of.references_to_quickfix
local open_in_app, fresh_start, decline_card, card_menu, options_menu =
	actions_of.open_in_app, actions_of.fresh_start, actions_of.decline_card, actions_of.card_menu, actions_of.options_menu

local M = {}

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
---@param origin KcrewFocus? Where the focus goes back to when the menu closes (the message box, when it opened the menu)
function M.open(buf, origin)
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
	local reply_options = span and options_at(buf, nil, span.id) or nil
	local menus = require("kcrew.ui.menus")
	local ctx = {
		approval = chat.approval ~= nil,
		destructive = chat.approval ~= nil and chats.needs_confirmation(chat),
		question = chat.question ~= nil,
		busy = chats.busy(slug),
		message = message and message.role or nil,
		block = block ~= nil,
		ref = require("kcrew.ui.keys").file_under_cursor() ~= nil,
		pr = require("kcrew.ui.keys").pr_under_cursor() ~= nil,
		refs = has_references(lines, span),
		older = chats.can_load_more(chat),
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
			require("kcrew.ui.chat").stop(slug)
		end,
		open_ref = open_ref,
		open_pr = function()
			local keys = require("kcrew.ui.keys")
			local repo, number = keys.pr_under_cursor()
			if repo and number then
				keys.open_pr(repo, number)
			end
		end,
		preview_pr = function()
			local repo, number = require("kcrew.ui.keys").pr_under_cursor()
			if repo and number then
				require("kcrew.github").show(repo, number)
			end
		end,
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
		load_more = function()
			require("kcrew.ui.chat").load_more(buf)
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
			return require("kcrew.ui.inspect").menu_items(slug)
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
	require("kcrew.ui.menus").menu(bot_name(slug), menus.chat_items(ctx, actions), origin)
end

return M
