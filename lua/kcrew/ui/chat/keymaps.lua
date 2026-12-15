local actions_of = require("kcrew.ui.chat.actions")
local state = require("kcrew.ui.chat.state")

local view_of = state.view_of
local approve, decide, always_allow, answer, dismiss =
	actions_of.approve, actions_of.decide, actions_of.always_allow, actions_of.answer, actions_of.dismiss
local message_at, options_at, pending_card = actions_of.message_at, actions_of.options_at, actions_of.pending_card
local references_to_quickfix, open_in_app = actions_of.references_to_quickfix, actions_of.open_in_app
local decline_card, options_menu = actions_of.decline_card, actions_of.options_menu

local M = {}

---@type table<string, fun(buf: integer, view: KcrewView)>
local ACTIONS = {
	approve = function(_, view)
		approve(view.slug)
	end,
	always_allow = function(_, view)
		always_allow(view.slug)
	end,
	refuse = function(_, view)
		decide(view.slug, "rejected")
	end,
	answer = function(_, view)
		answer(view.slug)
	end,
	dismiss = function(_, view)
		dismiss(view.slug)
	end,
	decline_card = function(buf)
		decline_card(pending_card(select(2, message_at(buf))))
	end,
	refs_quickfix = function(buf)
		references_to_quickfix(buf)
	end,
	load_more = function(buf)
		require("kcrew.ui.chat").load_more(buf)
	end,
}

---@type table<string, boolean>
local warned = {}

---Runs a named action (see `kcrew.actions`) on the chat of a buffer.
---@param name string
---@param buf integer? Defaults to the current buffer
function M.run(name, buf)
	buf = buf or vim.api.nvim_get_current_buf()
	local view = view_of(buf)
	if not view then
		return require("kcrew.notify").notify("Chat", "Put the cursor in a chat first.", vim.log.levels.INFO)
	end
	ACTIONS[name](buf, view)
end

---Maps the `chat.keys` option in one chat buffer; an unknown action warns once.
---@param buf integer
---@param map fun(lhs: string, fn: fun(), desc: string)
local function bind_configured(buf, map)
	for name, lhs in pairs(require("kcrew.config").get().chat.keys) do
		if ACTIONS[name] then
			map(lhs, function()
				M.run(name, buf)
			end, (name:gsub("_", " ")))
		elseif not warned[name] then
			warned[name] = true
			require("kcrew.notify").notify(
				"Config",
				string.format(
					"`chat.keys`: unknown action `%s` (available: %s)",
					name,
					table.concat(require("kcrew.actions").NAMES, ", ")
				),
				vim.log.levels.WARN
			)
		end
	end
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

---@param buf integer
function M.attach(buf)
	local map = require("kcrew.ui.keys").attach(buf, {
		refresh = function()
			require("kcrew.ui.chat").reload(buf)
		end,
		open_in_app = function()
			open_in_app(buf)
		end,
		act = function()
			local view = view_of(buf)
			local span = actions_of.message_at(buf)
			if span and span.hint then
				return require("kcrew.ui.chat").load_more(buf)
			end
			local entry = view and options_at(buf, vim.fn.line("."))
			if view and entry then
				return options_menu(view.slug, entry)
			end
			require("kcrew.ui.chat.menu").open(buf)
		end,
	})
	map("]m", function()
		jump(buf, 1)
	end, "next message")
	map("[m", function()
		jump(buf, -1)
	end, "previous message")
	map("]b", function()
		require("kcrew.ui.chat").go("next")
	end, "next bot")
	map("[b", function()
		require("kcrew.ui.chat").go("prev")
	end, "previous bot")
	for _, lhs in ipairs({ "i", "a", "o" }) do
		map(lhs, function()
			local view = view_of(buf)
			if view then
				require("kcrew.ui.input").open(view.slug)
			end
		end, "write a message")
	end
	if require("kcrew.config").get().input.window_keys then
		map("<C-j>", function()
			require("kcrew.ui.input").down_from_chat()
		end, "the message box under the chat, else the window below")
		vim.keymap.set("i", "<C-j>", function()
			vim.cmd.stopinsert()
			require("kcrew.ui.input").down_from_chat()
		end, { buffer = buf, silent = true, desc = "Kcrew: the message box under the chat, else the window below" })
	end
	map("<C-c>", function()
		local view = view_of(buf)
		if view then
			require("kcrew.ui.chat").stop(view.slug)
		end
	end, "stop the turn")
	bind_configured(buf, map)
end

return M
