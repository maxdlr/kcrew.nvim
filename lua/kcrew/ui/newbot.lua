local format = require("kcrew.ui.format")
local highlights = require("kcrew.ui.highlights")
local icons = require("kcrew.ui.icons")
local newbot = require("kcrew.core.newbot")
local notify = require("kcrew.notify").notify
local window = require("kcrew.ui.window")

local M = {}

---@type KcrewNewBotField[]
M.FIELDS = { "name", "goal", "workspace" }
M.WIDTH = 72

local LABELS = { name = "Name *", goal = "Goal", workspace = "Workspace" }
local GOAL_HEIGHT = 4
local ACTIVE_BORDER = "FloatBorder:KcrewHeader"
local IDLE_BORDER = "FloatBorder:KcrewBotDim"
local HINT = "<Tab> next   <C-s> create   q cancel   <C-f> workspaces"

---@class KcrewNewBotForm
---@field bufs table<KcrewNewBotField, integer>
---@field wins table<KcrewNewBotField, integer>
---@field header integer Window of the title line
---@field hint integer Window of the keys line
---@field current integer Index in `M.FIELDS` of the field that has the focus
---@field errors table<KcrewNewBotField, string>
---@field busy boolean A create is running
---@field closing boolean
---@field group integer

---@type KcrewNewBotForm?
M.form = nil

---@param buf integer
---@return string
local function text_of(buf)
	return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

---@return KcrewNewBotValues? values Nil when the form is not open
function M.values()
	local form = M.form
	if not form then
		return nil
	end
	local function line(field)
		return (text_of(form.bufs[field]):gsub("\n", " "))
	end
	return { name = line("name"), goal = text_of(form.bufs.goal), workspace = line("workspace") }
end

---@return table<KcrewNewBotField, table> config Window config of every part, from the size of the editor
local function layout()
	local width = math.min(M.WIDTH, vim.o.columns - 4)
	local goal = GOAL_HEIGHT
	local function total()
		return 2 + 3 + (goal + 2) + 3
	end
	if total() + 2 > vim.o.lines then
		goal = 1
	end
	local top = math.max(0, math.floor((vim.o.lines - total()) / 2) - 1)
	local left = math.max(0, math.floor((vim.o.columns - width - 2) / 2))
	local function part(row, height, border)
		return {
			relative = "editor",
			row = row,
			col = left,
			width = border and width or width + 2,
			height = height,
			border = border and "rounded" or nil,
			style = "minimal",
		}
	end
	return {
		header = part(top, 1, false),
		name = part(top + 1, 1, true),
		goal = part(top + 4, goal, true),
		workspace = part(top + 4 + goal + 2, 1, true),
		hint = part(top + 4 + goal + 2 + 3, 1, false),
	}
end

---@param field KcrewNewBotField
---@return table Title and footer of the window of a field
local function frame(field)
	local form = M.form
	local message = form and form.errors[field]
	local active = form and M.FIELDS[form.current] == field
	return {
		title = { { " " .. LABELS[field] .. " ", active and "KcrewHeader" or "KcrewBotDim" } },
		title_pos = "left",
		footer = { { message and (" " .. format.truncate(message, M.WIDTH - 6) .. " ") or "", "KcrewError" } },
		footer_pos = "left",
	}
end

local function paint()
	local form = M.form
	if not form then
		return
	end
	for index, field in ipairs(M.FIELDS) do
		local win = form.wins[field]
		if vim.api.nvim_win_is_valid(win) then
			vim.api.nvim_win_set_config(win, frame(field))
			window.apply(win, { winhighlight = index == form.current and ACTIVE_BORDER or IDLE_BORDER })
		end
	end
	if vim.api.nvim_win_is_valid(form.hint) then
		local buf = vim.api.nvim_win_get_buf(form.hint)
		vim.bo[buf].modifiable = true
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { form.busy and "Creating the bot..." or HINT })
		vim.bo[buf].modifiable = false
	end
end

function M.close()
	local form = M.form
	if not form or form.closing then
		return
	end
	form.closing = true
	M.form = nil
	pcall(vim.api.nvim_del_augroup_by_id, form.group)
	local wins = { form.header, form.hint }
	for _, field in ipairs(M.FIELDS) do
		table.insert(wins, form.wins[field])
	end
	for _, win in ipairs(wins) do
		pcall(vim.api.nvim_win_close, win, true)
	end
	vim.cmd.stopinsert()
end

M.cancel = M.close

---@param field KcrewNewBotField|integer
function M.focus(field)
	local form = M.form
	if not form then
		return
	end
	local index = type(field) == "number" and field or vim.fn.index(M.FIELDS, field) + 1
	local insert = vim.api.nvim_get_mode().mode:find("^i") ~= nil
	form.current = index
	paint()
	vim.api.nvim_set_current_win(form.wins[M.FIELDS[index]])
	if insert then
		vim.cmd.startinsert({ bang = true })
	end
end

---@param delta 1|-1
function M.move(delta)
	local form = M.form
	if form then
		M.focus((form.current - 1 + delta) % #M.FIELDS + 1)
	end
end

---@param field KcrewNewBotField
---@param message string?
function M.set_error(field, message)
	local form = M.form
	if form then
		form.errors[field] = message
		paint()
	end
end

---@param field KcrewNewBotField
---@param value string
local function set_text(field, value)
	local form = M.form
	if form then
		vim.api.nvim_buf_set_lines(form.bufs[field], 0, -1, false, vim.split(value, "\n", { plain = true }))
	end
end

---Opens the chat of the new bot and its message box, with the goal as a draft when it could not be saved.
---@param result KcrewNewBotResult
function M.finish(result)
	for _, warning in ipairs(result.warnings) do
		notify("New bot", warning, vim.log.levels.WARN)
	end
	local bot = result.bot
	if not bot then
		return notify(
			"New bot",
			"The bot was created, but the list of bots could not be read again: open it with :Kcrew bots.",
			vim.log.levels.WARN
		)
	end
	notify("New bot", "Created " .. bot.display .. ".", vim.log.levels.INFO)
	local draft
	if result.goal then
		draft = result.goal
		notify(
			"New bot",
			"The goal was not saved ("
				.. (result.goal_error or "no answer")
				.. "). It is in the message box: send it to the bot.",
			vim.log.levels.WARN
		)
	end
	require("kcrew.ui.chat").open(bot.slug)
	require("kcrew.ui.input").open(bot.slug, draft and { draft = draft } or nil)
end

function M.submit()
	local form = M.form
	if not form or form.busy then
		return
	end
	form.errors = {}
	form.busy = true
	paint()
	newbot.create(M.values() --[[@as KcrewNewBotValues]], function(result, field, message)
		if M.form ~= form then
			return
		end
		form.busy = false
		if result then
			M.close()
			return M.finish(result)
		end
		if field then
			form.errors[field] = message
			paint()
			return M.focus(field)
		end
		paint()
		notify("New bot", message or "the bot was not created", vim.log.levels.ERROR)
	end)
end

---Chooses the workspace among the configured ones and the directories around the editor.
function M.pick_workspace()
	local form = M.form
	if not form then
		return
	end
	---@type { label: string, value: string }[]
	local items, seen = {}, {}
	local function add(label, value)
		if not seen[value] then
			seen[value] = true
			table.insert(items, { label = label, value = value })
		end
	end
	for _, workspace in ipairs(newbot.workspaces()) do
		add(workspace.name .. "  " .. workspace.path, workspace.name)
	end
	add("git root or working directory  " .. newbot.default_workspace(), newbot.default_workspace())
	add("working directory  " .. vim.fn.getcwd(), vim.fn.getcwd())
	vim.cmd.stopinsert()
	vim.ui.select(items, {
		prompt = "Workspace",
		format_item = function(item)
			return item.label
		end,
	}, function(item)
		if item and M.form == form then
			set_text("workspace", item.value)
		end
		if M.form == form then
			M.focus("workspace")
		end
	end)
end

---@param buf integer
---@param field KcrewNewBotField
local function keymaps(buf, field)
	local function map(modes, lhs, fn, desc)
		vim.keymap.set(modes, lhs, fn, { buffer = buf, silent = true, nowait = true, desc = "Kcrew: " .. desc })
	end
	local function through(next_key, delta)
		return function()
			if vim.fn.pumvisible() == 1 then
				return vim.api.nvim_feedkeys(vim.keycode(next_key), "n", false)
			end
			M.move(delta)
		end
	end
	map({ "n", "i" }, "<Tab>", through("<C-n>", 1), "next field")
	map({ "n", "i" }, "<S-Tab>", through("<C-p>", -1), "previous field")
	map("n", "<C-n>", function()
		M.move(1)
	end, "next field")
	map("n", "<C-p>", function()
		M.move(-1)
	end, "previous field")
	map({ "n", "i" }, "<C-s>", M.submit, "create the bot")
	map("n", "<CR>", M.submit, "create the bot")
	map("n", "q", M.cancel, "cancel")
	map("n", "<Esc>", M.cancel, "cancel")
	if field ~= "goal" then
		map("i", "<CR>", function()
			M.move(1)
		end, "next field")
	end
	if field == "workspace" then
		map({ "n", "i" }, "<C-f>", M.pick_workspace, "choose the workspace")
	end
end

---@param opts { name: string?, workspace: string? }?
function M.open(opts)
	opts = opts or {}
	M.close()
	highlights.setup()
	local config = layout()

	local function scratch()
		local buf = vim.api.nvim_create_buf(false, true)
		vim.bo[buf].bufhidden = "wipe"
		vim.bo[buf].swapfile = false
		return buf
	end
	local function plain(part, line, group)
		local buf = scratch()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { line })
		vim.bo[buf].modifiable = false
		local win = vim.api.nvim_open_win(buf, false, vim.tbl_extend("force", config[part], { focusable = false }))
		window.apply(win, { winhighlight = "NormalFloat:" .. group })
		return win
	end

	---@type KcrewNewBotForm
	local form = {
		bufs = {},
		wins = {},
		header = plain("header", " " .. icons.get("new") .. " New bot", "KcrewHeader"),
		hint = plain("hint", HINT, "KcrewBotDim"),
		current = 1,
		errors = {},
		busy = false,
		closing = false,
		group = vim.api.nvim_create_augroup("kcrew_newbot", { clear = true }),
	}
	M.form = form
	local initial = { name = opts.name or "", goal = "", workspace = opts.workspace or newbot.default_workspace() }
	for _, field in ipairs(M.FIELDS) do
		local buf = scratch()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(initial[field], "\n", { plain = true }))
		form.bufs[field] = buf
		form.wins[field] = vim.api.nvim_open_win(
			buf,
			false,
			vim.tbl_extend("force", config[field], { title = " ", footer = " ", zindex = 60 })
		)
		window.apply(form.wins[field], { wrap = true, linebreak = true })
		keymaps(buf, field)
		vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
			group = form.group,
			buffer = buf,
			callback = function()
				if form.errors[field] then
					form.errors[field] = nil
					paint()
				end
			end,
		})
	end
	vim.api.nvim_create_autocmd("WinClosed", {
		group = form.group,
		callback = function(args)
			local closed = tonumber(args.match)
			for _, field in ipairs(M.FIELDS) do
				if form.wins[field] == closed then
					vim.schedule(M.close)
				end
			end
		end,
	})
	vim.api.nvim_create_autocmd("VimResized", {
		group = form.group,
		callback = function()
			local fresh = layout()
			for _, part in ipairs({ "header", "hint" }) do
				vim.api.nvim_win_set_config(part == "header" and form.header or form.hint, fresh[part])
			end
			for _, field in ipairs(M.FIELDS) do
				vim.api.nvim_win_set_config(form.wins[field], fresh[field])
			end
		end,
	})
	vim.api.nvim_set_current_win(form.wins.name)
	paint()
	vim.api.nvim_win_set_cursor(
		form.wins.name,
		{ 1, #(vim.api.nvim_buf_get_lines(form.bufs.name, 0, 1, false)[1] or "") }
	)
	vim.cmd.startinsert({ bang = true })
	newbot.load(function(_, message)
		if message then
			notify("New bot", "The configured workspaces are unavailable: " .. message, vim.log.levels.WARN)
		end
	end)
end

return M
