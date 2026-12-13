local bots = require("kcrew.core.bots")
local config = require("kcrew.config")
local context = require("kcrew.core.context")
local notify = require("kcrew.notify").notify

local M = {}

---@alias KcrewSendKind "selection"|"file"|"diagnostics"

M.KINDS = { "selection", "file", "diagnostics" }

---@param path string
---@return string
local function branch(path)
	local found = vim.fs.find(".git", { upward = true, path = vim.fs.dirname(path) })[1]
	if not found then
		return "no git"
	end
	local file = io.open(found .. "/HEAD", "r")
	if not file then
		return "unknown"
	end
	local head = file:read("*l") or ""
	file:close()
	return head:match("^ref: refs/heads/(.+)$") or head:sub(1, 8)
end

---@param buf integer
---@param kind KcrewSendKind
---@param range { line1: integer, line2: integer }?
---@return string? text
---@return string? err
function M.compose(buf, kind, range)
	local path = vim.api.nvim_buf_get_name(buf)
	if path == "" or vim.bo[buf].buftype ~= "" then
		return nil, "this buffer is not a file."
	end
	local options = config.get().send
	if context.denied(path, options.deny) then
		return nil, vim.fs.basename(path) .. " matches `send.deny`: its content is never sent."
	end
	if kind == "selection" and not range then
		return nil, "select some text first (visual mode)."
	end
	local vars = {
		file = vim.fn.fnamemodify(path, ":."),
		filetype = vim.bo[buf].filetype,
		branch = branch(path),
		lines = "",
		selection = "",
		diagnostics = "",
	}
	if range then
		vars.lines = range.line1 == range.line2 and tostring(range.line1)
			or string.format("%d-%d", range.line1, range.line2)
		vars.selection = table.concat(vim.api.nvim_buf_get_lines(buf, range.line1 - 1, range.line2, false), "\n")
	end
	if kind == "diagnostics" then
		vars.diagnostics = context.format_diagnostics(vim.diagnostic.get(buf))
	end
	return context.render(options.templates[kind], vars)
end

---@param slug string
---@return integer? A window that already shows the chat of `slug`: the current tab first, then the others
local function window_of_chat(slug)
	local chat = require("kcrew.ui.chat")
	local current = vim.api.nvim_get_current_tabpage()
	local tabs = { current }
	for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
		if tab ~= current then
			table.insert(tabs, tab)
		end
	end
	for _, tab in ipairs(tabs) do
		for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
			local id = chat.identity(vim.api.nvim_win_get_buf(win))
			if id and id.key == slug then
				return win
			end
		end
	end
end

---@param slug string
---@param text string
local function hand_over(slug, text)
	local win = window_of_chat(slug)
	if win then
		vim.api.nvim_set_current_win(win)
	else
		require("kcrew.ui.chat").open(slug, { split = true })
	end
	require("kcrew.ui.input").open(slug, { draft = text })
end

---Puts the composed text in the message box of a bot. Nothing is sent: the user reads, completes and sends it.
---@param kind KcrewSendKind
---@param slug string? Bot; the last one used (then `default_bot`) when absent, chosen from a list when there is none
---@param range { line1: integer, line2: integer }?
function M.run(kind, slug, range)
	if not vim.tbl_contains(M.KINDS, kind) then
		return notify(
			"Send",
			string.format("unknown kind `%s` (available: %s)", kind, table.concat(M.KINDS, ", ")),
			vim.log.levels.ERROR
		)
	end
	local text, err = M.compose(vim.api.nvim_get_current_buf(), kind, range)
	if not text then
		return notify("Send", "Nothing was prepared: " .. (err or "unknown error"), vim.log.levels.WARN)
	end
	slug = slug or require("kcrew.ui.chat").last_slug or config.get().default_bot
	if slug then
		return require("kcrew.core.starter").ensure(function()
			hand_over(slug, text)
		end)
	end
	local function choose()
		local list = bots.ordered()
		if #list == 0 then
			return notify("Send", "No bots found on this gateway.", vim.log.levels.INFO)
		end
		local choices = vim.tbl_map(function(bot)
			return { value = bot.slug, label = bot.display, icon = require("kcrew.ui.icons").get("bots") }
		end, list)
		require("kcrew.ui.menus").choose("Send to which bot?", choices, nil, function(values)
			hand_over(values[1], text)
		end)
	end
	require("kcrew.core.starter").ensure(function()
		if #bots.list() > 0 then
			return choose()
		end
		bots.refresh(function(_, message)
			if message then
				return notify("Send", message, vim.log.levels.WARN)
			end
			choose()
		end)
	end)
end

return M
