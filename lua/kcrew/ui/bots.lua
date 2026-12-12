local bots = require("kcrew.core.bots")
local format = require("kcrew.ui.format")
local highlights = require("kcrew.ui.highlights")
local icons = require("kcrew.ui.icons")
local preview = require("kcrew.ui.preview")
local notify = require("kcrew.notify").notify

local M = {}

M.now = os.time

local NAME_MAX = 24
local STATE_WIDTH = 9
local MESSAGE_WIDTH = 46
local MODEL_WIDTH = 12

---@class KcrewBotItem
---@field text string Matched by the picker filter
---@field idx integer
---@field bot KcrewBot
---@field name_width integer
---@field current boolean The chat on screen

---@param list KcrewBot[]
---@return KcrewBotItem[]
function M.to_items(list)
	local name_width = 4
	for _, bot in ipairs(list) do
		name_width = math.max(name_width, math.min(NAME_MAX, vim.fn.strdisplaywidth(bot.display)))
	end
	local items = {}
	local current = require("kcrew.ui.chat").last_slug
	for index, bot in ipairs(list) do
		table.insert(items, {
			text = table.concat({ bot.display, bot.slug, bot.last_message }, " "),
			idx = index,
			bot = bot,
			name_width = name_width,
			current = bot.slug == current,
		})
	end
	return items
end

---@param item KcrewBotItem
---@return table[] segments { text, highlight } pairs
function M.format(item)
	local bot = item.bot
	local name_group = bot.has_dm and "SnacksPickerLabel" or "KcrewBotDim"
	return {
		{ item.current and "▶ " or (bot.unread and "● " or "  "), "KcrewBotUnread" },
		{ format.pad(format.truncate(bot.display, item.name_width), item.name_width) .. "  ", name_group },
		{
			icons.get(bot.state) .. " " .. format.pad(bot.state, STATE_WIDTH) .. "  ",
			highlights.for_state(bot.state),
		},
		{
			format.pad(format.truncate(bot.last_message, MESSAGE_WIDTH), MESSAGE_WIDTH) .. "  ",
			bot.has_dm and "" or "KcrewBotDim",
		},
		{ format.pad(format.truncate(bot.model, MODEL_WIDTH), MODEL_WIDTH) .. "  ", "KcrewBotDim" },
		{ format.ago(M.now(), bot.last_active), "KcrewBotDim" },
	}
end

---@param item KcrewBotItem
---@return KcrewPreview What is already in memory about the bot: no request to the gateway
function M.preview(item)
	local bot = item.bot
	local head =
		{ string.format("%s %s · %s", icons.get(bot.state), bot.state, bot.model ~= "" and bot.model or "no model") }
	if bot.description ~= "" then
		table.insert(head, format.truncate(bot.description, 200))
	end
	return preview.build(bot.slug, bot.display, head, bot.has_dm and bot.last_message or nil, M.now())
end

---@return KcrewBotItem[]
local function current_items()
	return M.to_items(format.sort(bots.list()))
end

function M.picker()
	require("snacks").picker({
		title = "Kcrew · Bots",
		layout = preview.layout(),
		finder = current_items,
		format = M.format,
		preview = function(ctx)
			preview.show(ctx, M.preview(ctx.item))
		end,
		confirm = function(picker, item)
			picker:close()
			if item then
				vim.schedule(function()
					require("kcrew").chat(item.bot.slug)
				end)
			end
		end,
		actions = {
			kcrew_vsplit = function(picker, item)
				if not item then
					return
				end
				picker:close()
				vim.schedule(function()
					require("kcrew").chat(item.bot.slug, { split = true })
				end)
			end,
			kcrew_menu = function(picker, item)
				if not item then
					return
				end
				picker:close()
				vim.schedule(function()
					require("kcrew.ui.menus").open(item.bot)
				end)
			end,
			kcrew_new = function(picker)
				picker:close()
				vim.schedule(function()
					require("kcrew").new_bot()
				end)
			end,
			kcrew_refresh = function(picker)
				bots.refresh(function(_, message)
					if message then
						return notify("Bots", message, vim.log.levels.WARN)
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
					["<C-n>"] = { "kcrew_new", mode = { "n", "i" }, desc = "New bot" },
					["<C-r>"] = { "kcrew_refresh", mode = { "n", "i" }, desc = "Refresh" },
				},
			},
			list = {
				keys = {
					["<A-d>"] = { "kcrew_vsplit", desc = "Open in a vertical split" },
					["<C-a>"] = { "kcrew_menu", desc = "Actions" },
					["<C-n>"] = { "kcrew_new", desc = "New bot" },
					["<C-r>"] = { "kcrew_refresh", desc = "Refresh" },
				},
			},
		},
	})
end

function M.open()
	highlights.setup()
	bots.refresh(function(list, message)
		if message then
			return notify("Bots", message, vim.log.levels.WARN)
		end
		if not list or #list == 0 then
			return notify("Bots", "No bots found on this gateway.", vim.log.levels.INFO)
		end
		M.picker()
	end)
end

return M
