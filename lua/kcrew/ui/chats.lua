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
	require("kcrew.ui.menus").picker(vim.tbl_extend(
		"force",
		{
			title = "Kcrew · Chats",
			layout = preview.layout(),
			finder = function()
				return M.to_items(sessions.ordered())
			end,
			format = M.format,
			preview = function(ctx)
				preview.show(ctx, M.preview(ctx.item))
			end,
		},
		require("kcrew.ui.pickers").options({
			title = "Chats",
			open = function(item, split)
				ui.open(item.session.key, split and { split = true } or nil)
			end,
			menu = function(item)
				require("kcrew.ui.menus").menu(item.session.title, ui.menu_items(item.session))
			end,
			new = ui.new,
			new_desc = "New chat",
			refresh = sessions.refresh,
		})
	))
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
