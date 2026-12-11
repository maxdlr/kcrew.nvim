local chats = require("kcrew.core.chats")
local notify = require("kcrew.notify").notify

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_input")
M.HEIGHT = 6

---@type table<string, integer>
local buffers = {}

---@param slug string
---@return string
function M.uri(slug)
	return "kcrew://bot/" .. slug .. "/input"
end

---@param buf integer
---@return string
local function draft(buf)
	return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

---@param buf integer
---@param slug string
local function placeholder(buf, slug)
	vim.api.nvim_buf_clear_namespace(buf, M.NAMESPACE, 0, -1)
	if draft(buf) == "" then
		vim.api.nvim_buf_set_extmark(buf, M.NAMESPACE, 0, 0, {
			virt_text = { { "Message to " .. slug .. "  ·  <C-CR> or <C-s> sends  ·  q closes", "Comment" } },
			virt_text_pos = "overlay",
		})
	end
end

---@param buf integer
---@param slug string
function M.send(buf, slug)
	local text = vim.trim(draft(buf))
	if text == "" then
		return notify("Chat", "Nothing to send.", vim.log.levels.INFO)
	end
	local original = draft(buf)
	chats.send(slug, text, function(ok, message)
		if not ok then
			return notify("Chat", (message or "the message was not sent") .. " Your draft is kept.", vim.log.levels.WARN)
		end
		if vim.api.nvim_buf_is_valid(buf) and draft(buf) == original then
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
			placeholder(buf, slug)
		end
	end)
end

---@param buf integer
---@param slug string
local function keymaps(buf, slug)
	local function map(modes, lhs, fn, desc)
		vim.keymap.set(modes, lhs, fn, { buffer = buf, silent = true, desc = "Kcrew: " .. desc })
	end
	local function send()
		M.send(buf, slug)
	end
	map({ "n", "i" }, "<C-CR>", send, "send the message")
	map({ "n", "i" }, "<C-s>", send, "send the message")
	map("n", "<CR>", send, "send the message")
	map("n", "<C-c>", function()
		require("kcrew.ui.chat").stop(slug)
	end, "stop the turn")
	map("n", "q", function()
		if #vim.api.nvim_tabpage_list_wins(0) > 1 then
			vim.cmd.close()
		end
	end, "close (the draft is kept)")
end

---@param slug string
---@return integer
local function buffer_for(slug)
	local existing = buffers[slug]
	if existing and vim.api.nvim_buf_is_valid(existing) then
		return existing
	end
	local buf = vim.api.nvim_create_buf(false, false)
	vim.api.nvim_buf_set_name(buf, M.uri(slug))
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].filetype = "kcrewinput"
	buffers[slug] = buf
	keymaps(buf, slug)
	local group = vim.api.nvim_create_augroup("kcrew_input_" .. buf, { clear = true })
	vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
		group = group,
		buffer = buf,
		callback = function()
			placeholder(buf, slug)
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = group,
		buffer = buf,
		callback = function()
			if buffers[slug] == buf then
				buffers[slug] = nil
			end
		end,
	})
	placeholder(buf, slug)
	return buf
end

---@param slug string
function M.open(slug)
	local buf = buffer_for(slug)
	local win = vim.fn.win_findbuf(buf)[1]
	if win then
		vim.api.nvim_set_current_win(win)
	else
		vim.cmd(string.format("belowright %dsplit", M.HEIGHT))
		vim.api.nvim_win_set_buf(0, buf)
		local opts = vim.wo[0]
		opts.wrap = true
		opts.linebreak = true
		opts.number = false
		opts.relativenumber = false
		opts.signcolumn = "no"
		opts.winfixheight = true
	end
	vim.cmd.startinsert({ bang = true })
end

function M.reset()
	buffers = {}
end

return M
