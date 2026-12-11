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
			virt_text = {
				{ "Message to " .. slug .. "  ·  <CR> sends  ·  <S-CR> or <C-j> new line  ·  q closes", "Comment" },
			},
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
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
	placeholder(buf, slug)
	chats.send(slug, text, function(ok, message)
		if ok then
			return
		end
		if vim.api.nvim_buf_is_valid(buf) then
			local typed = draft(buf)
			local lines = vim.split(original, "\n", { plain = true })
			if typed ~= "" then
				vim.list_extend(lines, { "" })
				vim.list_extend(lines, vim.split(typed, "\n", { plain = true }))
			end
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
			placeholder(buf, slug)
		end
		notify("Chat", (message or "the message was not sent") .. " Your draft is back in the box.", vim.log.levels.WARN)
	end)
	require("kcrew.ui.chat").scroll_to_bottom(slug)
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
	vim.keymap.set("i", "<CR>", function()
		if vim.fn.pumvisible() == 1 then
			return "<C-y>"
		end
		vim.schedule(send)
		return ""
	end, { buffer = buf, silent = true, expr = true, desc = "Kcrew: send the message (accepts a completion first)" })
	vim.keymap.set("i", "<S-CR>", function()
		return "<CR>"
	end, { buffer = buf, silent = true, expr = true, noremap = true, desc = "Kcrew: new line" })
	map("n", "<C-c>", function()
		require("kcrew.ui.chat").stop(slug)
	end, "stop the turn")
	map("n", "q", function()
		if #vim.api.nvim_tabpage_list_wins(0) > 1 then
			vim.cmd.close()
		end
	end, "close (the draft is kept)")
end

---@return string[] Project files, relative to the working directory
local function project_files()
	local result = vim
		.system({ "git", "ls-files", "--cached", "--others", "--exclude-standard" }, { text = true })
		:wait(2000)
	if result.code == 0 and result.stdout then
		return vim.split(vim.trim(result.stdout), "\n", { trimempty = true })
	end
	return vim.fn.globpath(".", "**/*", false, true)
end

---`completefunc` of the message box: `@` followed by the start of a path completes project files.
---@param findstart integer
---@param base string
---@return integer|string[]
function M.complete(findstart, base)
	if findstart == 1 then
		local line = vim.api.nvim_get_current_line():sub(1, vim.fn.col(".") - 1)
		local start = line:find("@[^%s@]*$")
		return start and (start - 1) or -3
	end
	local prefix = base:gsub("^@", "")
	local matches = {}
	for _, path in ipairs(project_files()) do
		if #matches >= 200 then
			break
		end
		if
			path:lower():find(prefix:lower(), 1, true)
			and not require("kcrew.core.context").denied(path, require("kcrew.config").get().send.deny)
		then
			table.insert(matches, "@" .. path)
		end
	end
	return matches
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
	vim.bo[buf].completefunc = "v:lua.require'kcrew.ui.input'.complete"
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
	vim.keymap.set(
		"i",
		"<C-f>",
		"<C-x><C-u>",
		{ buffer = buf, silent = true, desc = "Kcrew: complete a project file (@path)" }
	)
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
---@param opts { draft: string? }? `draft` is added to what is already typed, for the user to read, complete and send
function M.open(slug, opts)
	local buf = buffer_for(slug)
	if opts and opts.draft then
		local current = draft(buf)
		local lines = vim.split(opts.draft, "\n", { plain = true })
		if current ~= "" then
			table.insert(lines, 1, "")
			vim.api.nvim_buf_set_lines(buf, -1, -1, false, lines)
		else
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		end
		placeholder(buf, slug)
	end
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
		opts.signcolumn = require("kcrew.config").get().chat.signs and "yes:1" or "no"
		opts.winfixheight = true
	end
	local last = vim.api.nvim_buf_line_count(buf)
	vim.api.nvim_win_set_cursor(0, { last, #(vim.api.nvim_buf_get_lines(buf, last - 1, last, false)[1] or "") })
	vim.cmd.startinsert({ bang = true })
end

function M.reset()
	buffers = {}
end

return M
