local bots = require("kcrew.core.bots")
local bus = require("kcrew.core.bus")
local format = require("kcrew.ui.format")
local highlights = require("kcrew.ui.highlights")
local notify = require("kcrew.notify").notify

local M = {}

M.NAME = "kcrew://bots"
M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_sidebar")
M.WIDTH = 30
M.REFRESH_MS = 5000

M.now = os.time

---@param ms integer
---@param fn fun()
M.defer = function(ms, fn)
	vim.defer_fn(fn, ms)
end

---@type integer?
local buffer = nil
local generation = 0

---@return boolean
local function visible()
	return buffer ~= nil and vim.api.nvim_buf_is_valid(buffer) and #vim.fn.win_findbuf(buffer) > 0
end

---@class KcrewSidebarRows
---@field lines string[]
---@field bots KcrewBot[] Bot of each line
---@field marks { lnum: integer, col: integer, end_col: integer, group: string }[]

---@param list KcrewBot[]
---@param current string? Slug of the chat being read
---@return KcrewSidebarRows
function M.rows(list, current)
	local sorted = format.sort(list)
	local width = 4
	for _, bot in ipairs(sorted) do
		width = math.max(width, math.min(18, vim.fn.strdisplaywidth(bot.display)))
	end
	local rows = { lines = {}, bots = {}, marks = {} }
	for _, bot in ipairs(sorted) do
		local lead = bot.slug == current and "▶ " or (bot.unread and "● " or "  ")
		local line = lead .. format.pad(format.truncate(bot.display, width), width) .. "  " .. bot.state
		table.insert(rows.lines, line)
		table.insert(rows.bots, bot)
		local lnum = #rows.lines
		local state_col = #line - #bot.state
		table.insert(rows.marks, { lnum = lnum, col = state_col, end_col = #line, group = highlights.for_state(bot.state) })
		if lead ~= "  " then
			table.insert(rows.marks, { lnum = lnum, col = 0, end_col = #lead, group = "KcrewBotUnread" })
		end
		if not bot.has_dm then
			table.insert(rows.marks, { lnum = lnum, col = #lead, end_col = state_col, group = "KcrewBotDim" })
		end
	end
	return rows
end

---@type KcrewSidebarRows?
local current_rows = nil

local function render()
	if not buffer or not vim.api.nvim_buf_is_valid(buffer) then
		return
	end
	local current = require("kcrew.ui.chat").last_slug
	local rows = M.rows(bots.list(), current)
	if #rows.lines == 0 then
		rows.lines = { "No bots yet. Press r." }
	end
	current_rows = rows
	vim.bo[buffer].modifiable = true
	vim.api.nvim_buf_set_lines(buffer, 0, -1, false, rows.lines)
	vim.bo[buffer].modifiable = false
	vim.bo[buffer].modified = false
	vim.api.nvim_buf_clear_namespace(buffer, M.NAMESPACE, 0, -1)
	for _, mark in ipairs(rows.marks) do
		vim.api.nvim_buf_set_extmark(buffer, M.NAMESPACE, mark.lnum - 1, mark.col, {
			end_col = mark.end_col,
			hl_group = mark.group,
		})
	end
end

local function refresh()
	bots.refresh(function(_, message)
		require("kcrew.core.live").ensure()
		if message and #bots.list() == 0 then
			notify("Bots", message, vim.log.levels.WARN)
		end
	end)
end

---@param token integer
local function loop(token)
	M.defer(M.REFRESH_MS, function()
		if token ~= generation or not visible() then
			return
		end
		refresh()
		loop(token)
	end)
end

local function open_bot()
	local row = vim.fn.line(".")
	local bot = current_rows and current_rows.bots[row]
	if bot then
		require("kcrew.ui.chat").open(bot.slug)
	end
end

local function create()
	buffer = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_name(buffer, M.NAME)
	vim.bo[buffer].buftype = "nofile"
	vim.bo[buffer].bufhidden = "hide"
	vim.bo[buffer].swapfile = false
	vim.bo[buffer].filetype = "kcrewbots"
	vim.bo[buffer].modifiable = false
	local function map(lhs, fn, desc)
		vim.keymap.set("n", lhs, fn, { buffer = buffer, silent = true, desc = "Kcrew: " .. desc })
	end
	map("<CR>", open_bot, "open this bot")
	map("r", refresh, "refresh")
	map("q", M.close, "close the bot list")
	bus.on("bots:updated", render)
	bus.on("chat:updated", function()
		if visible() then
			render()
		end
	end)
	vim.api.nvim_create_autocmd("BufEnter", {
		buffer = buffer,
		callback = function()
			render()
		end,
	})
end

function M.open()
	highlights.setup()
	require("kcrew.core.live").ensure()
	if not buffer or not vim.api.nvim_buf_is_valid(buffer) then
		create()
	end
	local target = buffer
	if target and not visible() then
		vim.cmd(string.format("topleft %dvsplit", M.WIDTH))
		vim.api.nvim_win_set_buf(0, target)
		local opts = vim.wo[0]
		opts.winfixwidth = true
		opts.number = false
		opts.relativenumber = false
		opts.signcolumn = require("kcrew.config").get().chat.signs and "yes:1" or "no"
		opts.wrap = false
		opts.cursorline = true
	end
	render()
	generation = generation + 1
	loop(generation)
	refresh()
end

function M.close()
	if not buffer then
		return
	end
	for _, win in ipairs(vim.fn.win_findbuf(buffer)) do
		if #vim.api.nvim_tabpage_list_wins(0) > 1 then
			pcall(vim.api.nvim_win_close, win, true)
		end
	end
	generation = generation + 1
end

function M.toggle()
	if visible() then
		M.close()
	else
		M.open()
	end
end

function M.reset()
	buffer = nil
	current_rows = nil
	generation = generation + 1
end

return M
