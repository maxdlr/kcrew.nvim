local artifacts = require("kcrew.core.artifacts")
local bots = require("kcrew.core.bots")
local dashboard = require("kcrew.core.dashboard")
local format = require("kcrew.ui.format")
local icons = require("kcrew.ui.icons")
local inspect_api = require("kcrew.api.inspect")
local notify = require("kcrew.notify").notify
local refs = require("kcrew.ui.refs")

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_dashboard")

local BAR_WIDTH = 10
local TEXT_WIDTH = 100
local TIMELINE_ROWS = 10

---@alias KcrewDashboardAction { kind: "chat" }|{ kind: "url", url: string }|{ kind: "file", path: string }|{ kind: "artifact", slug: string }

---@class KcrewDashboardView
---@field lines string[]
---@field marks { lnum: integer, group: string }[]
---@field actions table<integer, KcrewDashboardAction> By 1-based line

---@param slug string
---@return string
function M.uri(slug)
	return string.format("kcrew://bot/%s/dashboard", slug)
end

---@param value string
---@return number?
local function number_of(value)
	local found = value:gsub(",", ""):match("[-+]?%d+%.?%d*")
	return found and tonumber(found) or nil
end

---`[######----] 60%` when the reading and the target are both numbers, else nothing.
---@param current string
---@param target string
---@return string?
function M.bar(current, target)
	local reading, goal = number_of(current), number_of(target)
	if not reading or not goal or goal <= 0 then
		return nil
	end
	local ratio = math.max(0, math.min(1, reading / goal))
	local filled = math.floor(ratio * BAR_WIDTH + 0.5)
	return string.format(
		"[%s%s] %d%%",
		string.rep("#", filled),
		string.rep("-", BAR_WIDTH - filled),
		math.floor(ratio * 100 + 0.5)
	)
end

---@param path string
---@return string? absolute A readable file here that `send.deny` does not name
local function readable(path)
	local resolved = refs.resolve(path, vim.fn.getcwd())
	if not resolved then
		return nil
	end
	if require("kcrew.core.context").denied(resolved, require("kcrew.config").get().send.deny) then
		return nil
	end
	return resolved
end

---What a link points to, among what exists: a URL, a file here, an artifact of the library.
---@param value string
---@return KcrewDashboardAction?
local function classify(value)
	if value:match("^https?://%S+$") then
		return { kind = "url", url = value }
	end
	if artifacts.find(value) then
		return { kind = "artifact", slug = value }
	end
	local path = readable(value)
	if path then
		return { kind = "file", path = path }
	end
	return nil
end

---@param board KcrewBoard
---@param activity KcrewActivityEntry[]
---@return { ts: integer, text: string }[]
local function timeline(board, activity)
	local rows = {}
	for _, item in ipairs(board and board.items or {}) do
		for _, event in ipairs(item.events) do
			if event.ts then
				local kind = event.status ~= "" and (event.kind .. "/" .. event.status) or event.kind
				local detail = event.text ~= "" and (": " .. format.truncate(event.text, 80)) or ""
				table.insert(
					rows,
					{ ts = event.ts, text = string.format("%s · %s%s", format.truncate(item.title, 30), kind, detail) }
				)
			end
		end
	end
	for _, entry in ipairs(activity) do
		table.insert(rows, { ts = entry.ts, text = "started via " .. (entry.via ~= "" and entry.via or "?") })
	end
	table.sort(rows, function(a, b)
		return a.ts > b.ts
	end)
	return vim.list_slice(rows, 1, TIMELINE_ROWS)
end

---@class KcrewDashboardInput
---@field bot KcrewBot
---@field data KcrewDashboardData?
---@field waiting KcrewWaiting
---@field message string? Shown instead of the data (loading, error)

---@param input KcrewDashboardInput
---@return KcrewDashboardView
function M.build(input)
	local view = { lines = {}, marks = {}, actions = {} }
	local function push(line, group, action)
		table.insert(view.lines, line)
		local lnum = #view.lines
		if group then
			table.insert(view.marks, { lnum = lnum, group = group })
		end
		if action then
			view.actions[lnum] = action
		end
	end
	local function heading(name, label)
		push("")
		push(string.format("## %s %s", icons.get(name), label), "KcrewHeader")
		push("")
	end
	local data, waiting = input.data, input.waiting
	push("# Dashboard · " .. input.bot.display, "KcrewHeader")
	push("")
	push(
		data and string.format("_read at %s · R refresh · <CR> opens the line_", os.date("%H:%M", data.loaded_at))
			or ("_" .. (input.message or "Loading…") .. "_"),
		"KcrewBotDim"
	)

	heading("attention", "Waiting on you")
	local first = #view.lines
	if waiting.approval then
		push(
			"▌ Approval · " .. format.truncate(waiting.approval.tool, TEXT_WIDTH) .. "  (<CR>: ga approves in the chat)",
			"KcrewApproval",
			{ kind = "chat" }
		)
	elseif input.bot.state == "approval" then
		push("▌ A tool call waits for a decision  (<CR>: open the chat)", "KcrewApproval", { kind = "chat" })
	end
	if waiting.question then
		local item = waiting.question.questions[1]
		push(
			"▌ Question · "
				.. format.truncate(item and item.question or "", TEXT_WIDTH)
				.. "  (<CR>: gq answers in the chat)",
			"KcrewQuestion",
			{ kind = "chat" }
		)
	elseif input.bot.state == "question" then
		push("▌ A question waits for an answer  (<CR>: open the chat)", "KcrewQuestion", { kind = "chat" })
	end
	for _, card in ipairs(waiting.cards) do
		local risk = card.risk ~= "" and card.risk ~= "normal" and (" · " .. card.risk .. " risk") or ""
		push(
			string.format("▌ Card · %s%s  (<CR>: open the chat)", format.truncate(card.title, 80), risk),
			"KcrewCard",
			{ kind = "chat" }
		)
	end
	for _, item in ipairs(data and data.board and data.board.items or {}) do
		if item.awaits_person then
			local ask = item.ask and (": " .. format.truncate(item.ask, 80)) or ""
			push("▌ Needs you · " .. format.truncate(item.title, 60) .. ask, "KcrewActivityAttention", { kind = "chat" })
		end
	end
	if #view.lines == first then
		push("Nothing waits for you.", "KcrewBotDim")
	end

	if not data then
		return view
	end

	heading("goal", "Goals")
	if data.goals then
		for _, goal in ipairs(data.goals.goals) do
			push(string.format("%d. %s", goal.number, format.truncate(goal.text, TEXT_WIDTH)))
		end
		if #data.goals.goals == 0 then
			push("No goal yet.", "KcrewBotDim")
		end
		if data.goals.credits then
			push(string.format("%.2f credits spent so far", data.goals.credits), "KcrewBotDim")
		end
		push("")
		push("### Key results", "KcrewHeader")
		push("")
		local any = false
		for _, row in ipairs(data.goals.key_results) do
			local result = inspect_api.decode_key_result(row)
			if result then
				any = true
				local reading = result.current ~= "" and result.current or "no reading"
				local bar = M.bar(result.current, result.target)
				push(
					string.format(
						"- %s: %s / %s%s",
						format.truncate(result.text, 60),
						reading,
						result.target ~= "" and result.target or "?",
						bar and ("  " .. bar) or ""
					),
					bar and "KcrewRunning" or nil
				)
			end
		end
		if not any then
			push("No key result.", "KcrewBotDim")
		end
	else
		push("Unable to read the goals: " .. (data.goals_error or "no answer"), "KcrewError")
	end

	heading("work", "Work items")
	if data.board_error then
		push("Unable to read the work board: " .. data.board_error, "KcrewError")
	elseif not data.board then
		push("This chat keeps no work ledger.", "KcrewBotDim")
	else
		if data.board.goal ~= "" then
			push("Goal of the ledger: " .. format.truncate(data.board.goal, TEXT_WIDTH), "KcrewBotDim")
		end
		for _, item in ipairs(data.board.items) do
			local glyph = item.state == "accepted" and "done"
				or ((item.state == "rejected" or item.state == "abandoned") and "failed" or "busy")
			local group = item.state == "accepted" and "KcrewBot" or ((glyph == "failed") and "KcrewError" or nil)
			local status = item.state == "open" and item.status ~= "" and (" · " .. item.status) or ""
			push(string.format("%s [%s%s] %s", icons.get(glyph), item.state, status, format.truncate(item.title, 70)), group)
			if item.summary ~= "" then
				push("    " .. format.truncate(item.summary, TEXT_WIDTH), "KcrewToolDetail")
			end
		end
		if #data.board.items == 0 then
			push("No item yet.", "KcrewBotDim")
		end
	end

	heading("timeline", "Timeline")
	local rows = timeline(data.board, data.activity)
	for _, row in ipairs(rows) do
		push(string.format("%s  %s", os.date("%m-%d %H:%M", row.ts), format.truncate(row.text, TEXT_WIDTH)))
	end
	if #rows == 0 then
		push("Nothing recorded yet.", "KcrewBotDim")
	end

	heading("link", "Links")
	local seen, count = {}, 0
	local function link(label, value, action)
		local key = action and (action.url or action.path or action.slug) or (label .. value)
		if seen[key] then
			return
		end
		seen[key] = true
		count = count + 1
		push(
			string.format("%s %s", label, format.truncate(value, TEXT_WIDTH)),
			action and "KcrewFileRef" or "KcrewBotDim",
			action
		)
	end
	for _, item in ipairs(data.board and data.board.items or {}) do
		if item.pr then
			link(
				string.format("PR #%d", item.pr),
				item.pr_url or item.title,
				item.pr_url and { kind = "url", url = item.pr_url } or nil
			)
		end
		for _, artifact in ipairs(item.artifacts) do
			link(artifact.name .. ":", artifact.value, classify(artifact.value))
		end
	end
	for _, row in ipairs(data.goals and data.goals.reports or {}) do
		local report = inspect_api.decode_report(row)
		if report then
			link(
				report.kind ~= "" and (report.kind .. " report:") or "report:",
				report.title ~= "" and report.title or report.slug,
				{
					kind = "artifact",
					slug = report.slug,
				}
			)
		end
	end
	if count == 0 then
		push("No link yet.", "KcrewBotDim")
	end
	return view
end

---@param buf integer
---@param view KcrewDashboardView
local function paint(buf, view)
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, view.lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].modified = false
	vim.api.nvim_buf_clear_namespace(buf, M.NAMESPACE, 0, -1)
	for _, mark in ipairs(view.marks) do
		vim.api.nvim_buf_set_extmark(
			buf,
			M.NAMESPACE,
			mark.lnum - 1,
			0,
			{ end_row = mark.lnum, hl_group = mark.group, hl_eol = true }
		)
	end
end

---@class KcrewDashboardState
---@field slug string
---@field data KcrewDashboardData?
---@field message string?
---@field view KcrewDashboardView?
---@field signature string?
---@field stop fun()?

---@type table<integer, KcrewDashboardState>
local states = {}

---@param slug string
---@return KcrewBot
local function bot_of(slug)
	for _, bot in ipairs(bots.list()) do
		if bot.slug == slug then
			return bot
		end
	end
	return { slug = slug, name = slug, display = slug, state = "idle" }
end

---@param buf integer
---@param force boolean? Draw even when what waits did not change
function M.render(buf, force)
	local state = states[buf]
	if not state or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local bot = bot_of(state.slug)
	local waiting = dashboard.waiting(bot)
	local signature = table.concat({
		bot.state,
		waiting.approval and waiting.approval.request_id or "-",
		waiting.question and waiting.question.ask_id or "-",
		table.concat(
			vim.tbl_map(function(card)
				return card.id .. card.status
			end, waiting.cards),
			","
		),
	}, "|")
	if not force and signature == state.signature then
		return
	end
	state.signature = signature
	state.view = M.build({ bot = bot, data = state.data, waiting = waiting, message = state.message })
	local cursor = vim.fn.bufwinid(buf) ~= -1 and vim.api.nvim_win_get_cursor(vim.fn.bufwinid(buf)) or nil
	paint(buf, state.view)
	if cursor then
		pcall(vim.api.nvim_win_set_cursor, vim.fn.bufwinid(buf), { math.min(cursor[1], #state.view.lines), cursor[2] })
	end
end

---@param buf integer
function M.load(buf)
	local state = states[buf]
	if not state then
		return
	end
	state.message = state.data and nil or "Loading…"
	M.render(buf, true)
	local function read(bot)
		dashboard.load(bot, function(data, message)
			if not states[buf] or not vim.api.nvim_buf_is_valid(buf) then
				return
			end
			state.data, state.message = data, message and ("Unable to read this: " .. message) or nil
			M.render(buf, true)
		end)
	end
	if bots.list()[1] then
		return read(bot_of(state.slug))
	end
	bots.refresh(function()
		read(bot_of(state.slug))
	end)
end

---@param buf integer
local function run_action(buf)
	local state = states[buf]
	local action = state and state.view and state.view.actions[vim.fn.line(".")]
	if not action then
		return notify("Dashboard", "Nothing to open on this line.", vim.log.levels.INFO)
	end
	if action.kind == "chat" then
		return require("kcrew").chat(state.slug)
	end
	if action.kind == "url" then
		return vim.ui.open(action.url)
	end
	if action.kind == "artifact" then
		return require("kcrew.ui.artifacts").open(action.slug)
	end
	vim.cmd.edit(vim.fn.fnameescape(action.path))
end

---@param buf integer
---@param slug string
function M.attach(buf, slug)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].filetype = "markdown"
	vim.bo[buf].modifiable = false
	if states[buf] and states[buf].stop then
		states[buf].stop()
	end
	local state = { slug = slug }
	states[buf] = state
	state.stop = dashboard.follow(slug, function()
		M.render(buf)
	end, function()
		M.load(buf)
	end)
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = buf,
		once = true,
		callback = function()
			if state.stop then
				state.stop()
			end
			states[buf] = nil
		end,
	})
	local function map(lhs, fn, desc)
		vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, desc = "Kcrew: " .. desc })
	end
	map("R", function()
		M.load(buf)
	end, "refresh")
	map("<CR>", function()
		run_action(buf)
	end, "open the line")
	map("q", function()
		if #vim.api.nvim_tabpage_list_wins(0) > 1 then
			vim.cmd.close()
		else
			vim.cmd.bdelete()
		end
	end, "close")
	M.load(buf)
end

---@param slug string
function M.open(slug)
	local name = M.uri(slug)
	local existing = vim.fn.bufnr(name)
	if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
		vim.api.nvim_set_current_buf(existing)
		return M.load(existing)
	end
	local buf = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(buf, name)
	vim.api.nvim_set_current_buf(buf)
	M.attach(buf, slug)
end

return M
