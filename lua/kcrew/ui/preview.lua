local chats = require("kcrew.core.chats")
local format = require("kcrew.ui.format")
local render = require("kcrew.ui.render")

local M = {}

M.MESSAGES = 6
M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_preview")
local EXCERPT = 300

---@class KcrewPreview
---@field title string
---@field lines string[]
---@field marks { lnum: integer, group: string }[] 1-based line highlighted as a whole

---@param key string Slug of a bot, or slot key of a conversation
---@return KcrewChat? The chat when it was already read: nothing is asked of the gateway
local function cached(key)
	for _, chat in ipairs(chats.loaded()) do
		if chat.slug == key then
			return chat
		end
	end
end

---The last messages of a chat that is already in memory, then a line of what the roster knows when it is not.
---@param key string
---@param title string
---@param head string[] Lines that always come first
---@param fallback string? Last message known from the roster or the session list
---@param now integer
---@return KcrewPreview
function M.build(key, title, head, fallback, now)
	local preview = { title = title, lines = vim.list_extend({}, head), marks = {} }
	local function push(line, group)
		table.insert(preview.lines, line)
		if group then
			table.insert(preview.marks, { lnum = #preview.lines, group = group })
		end
	end
	if #head > 0 then
		push("")
	end
	local chat = cached(key)
	local shown = {}
	for _, message in ipairs(chat and chat.messages or {}) do
		if (message.role == "user" or message.role == "assistant") and vim.trim(message.text) ~= "" then
			table.insert(shown, message)
		end
	end
	if #shown == 0 then
		if fallback and vim.trim(fallback) ~= "" then
			push("Last message", "KcrewBotDim")
			push(format.truncate(fallback, EXCERPT))
		else
			push("Open the chat to read it.", "KcrewBotDim")
		end
		return preview
	end
	for position = math.max(1, #shown - M.MESSAGES + 1), #shown do
		local message = shown[position]
		local user = message.role == "user"
		push(
			vim.trim(string.format("▎ %s  %s", user and "You" or "Bot", render.time(message.ts, now))),
			user and "KcrewUser" or "KcrewBot"
		)
		push(format.truncate(message.text, EXCERPT))
		push("")
	end
	return preview
end

---A list above a preview of the item under the cursor, in the style of the `select` preset.
---@return table
function M.layout()
	return {
		layout = {
			box = "vertical",
			width = 0.7,
			min_width = 100,
			max_width = 140,
			height = 0.7,
			border = true,
			title = "{title} {live} {flags}",
			{ win = "input", height = 1, border = "bottom" },
			{ win = "list", height = 10, border = "none" },
			{ win = "preview", title = "{preview}", border = "top" },
		},
	}
end

---Paints a preview in the window of a snacks picker.
---@param ctx { preview: table, buf: integer }
---@param preview KcrewPreview
function M.show(ctx, preview)
	ctx.preview:reset()
	ctx.preview:minimal()
	ctx.preview:wo({ wrap = true, linebreak = true })
	ctx.preview:set_title(preview.title)
	ctx.preview:set_lines(preview.lines)
	for _, mark in ipairs(preview.marks) do
		vim.api.nvim_buf_set_extmark(ctx.buf, M.NAMESPACE, mark.lnum - 1, 0, {
			end_row = mark.lnum,
			hl_group = mark.group,
			hl_eol = true,
		})
	end
end

return M
