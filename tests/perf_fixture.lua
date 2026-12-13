local helpers = require("tests.helpers")

local M = {}

M.SLUG = "mate"

local CODE = {
	"```lua",
	"local function add(a, b)",
	"  return a + b",
	"end",
	"for i = 1, 10 do",
	"  print(add(i, 2))",
	"end",
	"```",
}

local TABLE = {
	"| Name | Role | Status |",
	"| --- | :-: | --: |",
	"| alpha | worker | done |",
	"| beta | conductor | running |",
	"| gamma | reviewer | waiting |",
}

---@param number integer
---@return string
local function answer(number)
	local lines = {
		"## Step " .. number,
		"Some `inline code` and a reference to lua/kcrew/ui/chat.lua:42 in a paragraph that is long enough to need",
		"a few words more so that the line is not tiny, then the **bold** and _italic_ parts of markdown.",
		"",
	}
	vim.list_extend(lines, TABLE)
	table.insert(lines, "")
	vim.list_extend(lines, CODE)
	table.insert(lines, "")
	table.insert(lines, "- first point")
	table.insert(lines, "- second point with `code`")
	table.insert(lines, "- third point")
	return table.concat(lines, "\n")
end

---@param count integer Turns: each is a user message, three tool calls and an answer of about 27 lines
---@return table[] rows As the gateway lists them
function M.rows(count)
	local rows = {}
	local function add(role, content, meta)
		table.insert(rows, {
			role = role,
			content = content,
			ts = string.format("2026-12-13T10:%02d:%02dZ", math.floor(#rows / 60) % 60, #rows % 60),
			meta = vim.tbl_extend("force", { mid = "m" .. (#rows + 1) }, meta or {}),
		})
	end
	for number = 1, count do
		add(
			"user",
			"Question "
				.. number
				.. " with a long text that wraps in the bubble of the window, "
				.. "because it goes on and on for more than one line of the buffer."
		)
		for tool = 1, 3 do
			add("tool", "Tool: Read file " .. number .. "." .. tool, { done = true, tool_call_id = "t" .. #rows })
		end
		add("assistant", answer(number), { turn_stats = { elapsed_ms = 4200, model = "auto" } })
	end
	return rows
end

---@param rows table[]
---@param extra table?
---@return table Payload of `GET /api/chat/slots/{slot}`
function M.payload(rows, extra)
	return vim.tbl_extend("force", { messages = rows, total = #rows, has_more = false, running = false }, extra or {})
end

---@class KcrewPerfChat
---@field ui table
---@field chats table
---@field buf integer
---@field win integer
---@field slug string

---Opens a chat of `count` turns in the current window, without any gateway: the history comes from a stub.
---@param count integer?
---@return KcrewPerfChat
function M.open(count)
	helpers.unload({ "kcrew" })
	vim.g.loaded_kcrew = nil
	pcall(vim.api.nvim_del_user_command, "Kcrew")
	vim.cmd("runtime plugin/kcrew.lua")
	local config = require("kcrew.config")
	config.reset()
	config.get().chat.max_messages = 0
	require("kcrew.core.live").ensure = function() end
	require("kcrew.core.presence").start = function() end
	require("kcrew.core.connection").state = function()
		return "online"
	end
	require("kcrew.core.bots").list = function()
		return { { slug = M.SLUG, display = "Mate", slot_key = "slot-mate", state = "idle" } }
	end
	require("kcrew.ui.files").load = function() end
	local chat_api = require("kcrew.api.chat")
	local page = assert(chat_api.decode_history(M.payload(M.rows(count or 20))))
	chat_api.history = function(_, _, cb)
		cb(page, nil, false)
	end
	local chats = require("kcrew.core.chats")
	chats.reset()
	local ui = require("kcrew.ui.chat")
	ui.reset()
	vim.cmd("silent! %bwipeout!")
	vim.o.columns, vim.o.lines = 120, 50
	ui.open(M.SLUG)
	local buf = vim.api.nvim_get_current_buf()
	assert(vim.wait(3000, function()
		return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= "Loading…"
	end, 5))
	return { ui = ui, chats = chats, buf = buf, win = vim.api.nvim_get_current_win(), slug = M.SLUG }
end

return M
