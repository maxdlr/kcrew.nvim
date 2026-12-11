local format = require("kcrew.ui.format")
local highlights = require("kcrew.ui.highlights")
local icons = require("kcrew.ui.icons")
local preview = require("kcrew.ui.preview")
local notify = require("kcrew.notify").notify
local sessions = require("kcrew.core.sessions")

local M = {}

M.now = os.time

local TITLE_WIDTH = 34
local STATE_WIDTH = 9
local AGENT_WIDTH = 14
local MODEL_WIDTH = 12

---@class KcrewSessionItem
---@field text string Matched by the picker filter
---@field idx integer
---@field session KcrewSession

---@param list KcrewSession[]
---@return KcrewSessionItem[]
function M.to_items(list)
	local items = {}
	for index, session in ipairs(list) do
		table.insert(items, {
			text = table.concat({ session.title, session.agent, session.last_message }, " "),
			idx = index,
			session = session,
		})
	end
	return items
end

---@param item KcrewSessionItem
---@return table[] segments { text, highlight } pairs
function M.format(item)
	local session = item.session
	return {
		{ session.unread and "● " or "  ", "KcrewBotUnread" },
		{ format.pad(format.truncate(session.title, TITLE_WIDTH), TITLE_WIDTH) .. "  ", "SnacksPickerLabel" },
		{
			icons.get(session.state) .. " " .. format.pad(session.state, STATE_WIDTH) .. "  ",
			highlights.for_state(session.state),
		},
		{ format.pad(format.truncate(session.agent, AGENT_WIDTH), AGENT_WIDTH) .. "  ", "KcrewBotDim" },
		{ format.pad(format.truncate(session.model, MODEL_WIDTH), MODEL_WIDTH) .. "  ", "KcrewBotDim" },
		{ format.ago(M.now(), session.last_active), "KcrewBotDim" },
	}
end

---@param item KcrewSessionItem
---@return KcrewPreview What is already in memory about the conversation: no request to the gateway
function M.preview(item)
	local session = item.session
	local head = {
		string.format(
			"%s %s · %s",
			icons.get(session.state),
			session.state,
			session.agent ~= "" and session.agent or "default agent"
		),
	}
	if session.model ~= "" then
		table.insert(head, session.model)
	end
	return preview.build(session.key, session.title, head, session.last_message, M.now())
end

function M.picker()
	local ui = require("kcrew.ui.sessions")
	require("snacks").picker({
		title = "Kcrew · Chats",
		layout = preview.layout(),
		finder = function()
			return M.to_items(sessions.ordered())
		end,
		format = M.format,
		preview = function(ctx)
			preview.show(ctx, M.preview(ctx.item))
		end,
		confirm = function(picker, item)
			picker:close()
			if item then
				vim.schedule(function()
					ui.open(item.session.key)
				end)
			end
		end,
		actions = {
			kcrew_vsplit = function(picker, item)
				if item then
					picker:close()
					vim.schedule(function()
						ui.open(item.session.key, { split = true })
					end)
				end
			end,
			kcrew_menu = function(picker, item)
				if item then
					picker:close()
					vim.schedule(function()
						require("honcho").menu(item.session.title, ui.menu_items(item.session))
					end)
				end
			end,
			kcrew_new = function(picker)
				picker:close()
				vim.schedule(ui.new)
			end,
			kcrew_refresh = function(picker)
				sessions.refresh(function(_, message)
					if message then
						return notify("Chats", message, vim.log.levels.WARN)
					end
					picker:find({ refresh = true })
				end)
			end,
		},
		win = {
			input = {
				keys = {
					["<A-d>"] = { "kcrew_vsplit", mode = { "n", "i" }, desc = "Open in a vertical split" },
					["<C-a>"] = { "kcrew_menu", mode = { "n", "i" }, desc = "Actions" },
					["<C-n>"] = { "kcrew_new", mode = { "n", "i" }, desc = "New chat" },
					["<C-r>"] = { "kcrew_refresh", mode = { "n", "i" }, desc = "Refresh" },
				},
			},
			list = {
				keys = {
					["<A-d>"] = { "kcrew_vsplit", desc = "Open in a vertical split" },
					["<C-a>"] = { "kcrew_menu", desc = "Actions" },
					["<C-n>"] = { "kcrew_new", desc = "New chat" },
					["<C-r>"] = { "kcrew_refresh", desc = "Refresh" },
				},
			},
		},
	})
end

function M.open()
	highlights.setup()
	sessions.refresh(function(list, message)
		if message then
			return notify("Chats", message, vim.log.levels.WARN)
		end
		if not list or #list == 0 then
			notify("Chats", "No conversation yet: starting a new one.", vim.log.levels.INFO)
			return require("kcrew.ui.sessions").new()
		end
		M.picker()
	end)
end

return M
