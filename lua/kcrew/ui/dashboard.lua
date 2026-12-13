local artifacts = require("kcrew.core.artifacts")
local bots = require("kcrew.core.bots")
local dashboard = require("kcrew.core.dashboard")
local artifacts_api = require("kcrew.api.artifacts")
local format = require("kcrew.ui.format")
local icons = require("kcrew.ui.icons")
local inspect_api = require("kcrew.api.inspect")
local notify = require("kcrew.notify").notify
local refs = require("kcrew.ui.refs")

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_dashboard")

local BAR_WIDTH = 10
local TEXT_WIDTH = 100
local RECENT_ITEMS = 5
local MAX_LINKS = 15
local MAX_ROWS = 10

---@alias KcrewDashboardAction { kind: "chat" }|{ kind: "older" }|{ kind: "item", item: KcrewBoardItem }|{ kind: "url", url: string }|{ kind: "file", path: string }|{ kind: "artifact", slug: string }|{ kind: "row", label: string, row: KcrewPageRow }|{ kind: "rows", label: string, groups: { group: string?, rows: KcrewPageRow[] }[] }

---@class KcrewDashboardView
---@field lines string[]
---@field marks { lnum: integer, group: string, col: integer?, end_col: integer? }[] Whole line unless `col` (0-based byte) is set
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
---@param root string
---@return boolean
local function inside(path, root)
	local base = vim.uv.fs_realpath(root) or root
	local real = vim.uv.fs_realpath(path) or path
	return real == base or vim.startswith(real, base .. "/")
end

---@param path string
---@return string? absolute A readable file of the working directory that `send.deny` does not name
local function readable(path)
	if path:sub(1, 1) == "$" then
		return nil
	end
	local cwd = vim.fn.getcwd()
	local resolved = refs.resolve(path, cwd)
	if not resolved or not inside(resolved, cwd) then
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

---@param text string
---@param width integer
---@return string[]
function M.wrap(text, width)
	local out = {}
	for _, paragraph in ipairs(vim.split(text, "\n", { plain = true })) do
		local line = ""
		for word in paragraph:gmatch("%S+") do
			if line == "" then
				line = word
			elseif vim.fn.strdisplaywidth(line .. " " .. word) <= width then
				line = line .. " " .. word
			else
				table.insert(out, line)
				line = word
			end
		end
		table.insert(out, line)
	end
	return out
end

---`[#######---] 7/10 closed`
---@param closed integer
---@param total integer
---@return string
function M.progress(closed, total)
	local filled = total > 0 and math.floor(closed / total * BAR_WIDTH + 0.5) or 0
	return string.format(
		"[%s%s] %d/%d closed",
		string.rep("#", filled),
		string.rep("-", BAR_WIDTH - filled),
		closed,
		total
	)
end

---@param now integer
---@param ts integer?
---@return string
local function age(now, ts)
	local text = format.ago(now, ts)
	if text == "" or text == "yesterday" then
		return text
	end
	return text .. " ago"
end

---@type table<KcrewOutcomeTone, string>
local TONES = {
	done = "KcrewStateDone",
	rejected = "KcrewStateRejected",
	dropped = "KcrewStateDropped",
	progress = "KcrewStateProgress",
	blocked = "KcrewStateBlocked",
}

---@param value any
---@param now integer
---@param width integer
---@return string
local function show(value, now, width)
	if type(value) == "string" then
		local ts = artifacts_api.parse_time(value)
		return ts and age(now, ts) or format.truncate(value, width)
	end
	if type(value) == "table" then
		local ok, encoded = pcall(vim.json.encode, value)
		return format.truncate(ok and encoded or "…", width)
	end
	return tostring(value)
end

---One row of an array: `#1576 Title  [review] [ci] [merge]  3 h ago`.
---@param row KcrewPageRow
---@param indent string
---@param width integer
---@param now integer
---@return string line
---@return integer? from Byte where the dim part (tags, age) starts
local function row_text(row, indent, width, now)
	local tags = vim.tbl_map(function(tag)
		return "[" .. format.truncate(tag, 14) .. "]"
	end, row.tags)
	local tail = table.concat(tags, " ")
	if row.bar then
		tail = vim.trim(tail .. " " .. row.bar)
	end
	local when = row.ts and age(now, row.ts) or ""
	tail = vim.trim(tail .. (when ~= "" and ("  " .. when) or ""))
	local head = indent .. (row.id and (row.id .. " ") or "")
	local room = math.max(16, width - vim.fn.strdisplaywidth(head) - vim.fn.strdisplaywidth(tail) - 2)
	local title = format.truncate(row.title, room)
	if tail == "" then
		return head .. title, nil
	end
	return head .. title .. "  " .. tail, #head + #title + 2
end

---@param row KcrewPageRow
---@param now integer
---@return string[]
local function row_detail(row, now)
	local lines = { "# " .. row.title, "" }
	local keys = vim.tbl_keys(row.raw)
	table.sort(keys)
	for _, key in ipairs(keys) do
		local value = row.raw[key]
		local text = show(value, now, 400)
		if type(value) == "string" and artifacts_api.parse_time(value) then
			text = value .. " (" .. text .. ")"
		end
		table.insert(lines, string.format("%s: %s", key, text))
	end
	return lines
end

---@param groups { group: string?, rows: KcrewPageRow[] }[]
---@param now integer
---@return string[]
local function rows_detail(groups, now)
	local lines = {}
	for _, group in ipairs(groups) do
		if group.group then
			table.insert(lines, "## " .. group.group)
		end
		for _, row in ipairs(group.rows) do
			table.insert(lines, (row_text(row, "", 110, now)))
			for _, list in ipairs(row.lists) do
				table.insert(lines, string.format("    %s: %s", list.key, list.text))
			end
		end
	end
	return lines
end

---@class KcrewDashboardInput
---@field bot KcrewBot
---@field data KcrewDashboardData?
---@field waiting KcrewWaiting
---@field message string? Shown instead of the data (loading, error)
---@field width integer? Columns the text wraps to
---@field now integer? Epoch seconds, for the ages
---@field phase KcrewPhase? What the bot does right now
---@field expanded boolean? Whether the older items are listed

---@param input KcrewDashboardInput
---@return KcrewDashboardView
function M.build(input)
	local view = { lines = {}, marks = {}, actions = {} }
	local width = math.max(30, input.width or TEXT_WIDTH)
	local now = input.now or os.time()
	local core = require("kcrew.core.dashboard")
	local ascii = require("kcrew.config").get().style.icons == "ascii"
	local dot = ascii and "*" or "●"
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
		push(string.rep("─", width), "KcrewBotDim")
	end
	---@param item KcrewBoardItem
	---@param outcome KcrewOutcome
	---@param extra string
	local function item_line(item, outcome, extra)
		local group = TONES[outcome.tone]
		local title = format.truncate(item.title, math.max(20, width - 36))
		local line = string.format("%s %s  %s", dot, title, outcome.word)
		line = extra ~= "" and (line .. " · " .. extra) or line
		push(line, nil, { kind = "item", item = item })
		local lnum = #view.lines
		local from = #dot + 1 + #title + 2
		table.insert(view.marks, { lnum = lnum, group = group, col = 0, end_col = #dot })
		table.insert(view.marks, { lnum = lnum, group = group, col = from, end_col = from + #outcome.word })
	end
	local data, waiting = input.data, input.waiting
	local function push_dim(line, col, action)
		push(line, nil, action)
		table.insert(view.marks, { lnum = #view.lines, group = "KcrewBotDim", col = col, end_col = #line })
	end
	---@param name string
	---@param value any
	---@param suffix string?
	local function page_field(page, name, value, suffix)
		local label = page.labels[name] or core.humanize(name)
		local kind = core.page_kind(value)
		local function head(text)
			if suffix then
				return push_dim(text .. " · " .. suffix, #text)
			end
			push(text)
		end
		if kind == "empty" then
			return push_dim(label .. ": " .. (page.missing[name] and "not current" or "none"), #label + 2)
		end
		if kind == "scalar" then
			return head(label .. ": " .. show(value, now, width))
		end
		if kind == "list" then
			return head(label .. ": " .. format.truncate(
				table.concat(
					vim.tbl_map(function(item)
						return show(item, now, 40)
					end, value),
					", "
				),
				width
			))
		end
		if kind == "object" then
			head(label)
			local keys = vim.tbl_keys(value)
			table.sort(keys)
			for _, key in ipairs(keys) do
				push(string.format("  %s: %s", key, show(value[key], now, width - #key - 4)))
			end
			return
		end
		local groups = core.page_groups(value)
		local total = 0
		for _, group in ipairs(groups) do
			total = total + #group.rows
		end
		head(string.format("%s (%d)", label, total))
		local shown = 0
		for _, group in ipairs(groups) do
			local room = MAX_ROWS - shown
			if room > 0 then
				local indent = "  "
				if group.group then
					push_dim("  " .. group.group, 0)
					indent = "    "
				end
				for index, row in ipairs(group.rows) do
					if index > room then
						break
					end
					shown = shown + 1
					local action = { kind = "row", label = label, row = row }
					local line, from = row_text(row, indent, width, now)
					push(line, nil, action)
					if from then
						table.insert(view.marks, { lnum = #view.lines, group = "KcrewBotDim", col = from, end_col = #line })
					end
					for _, list in ipairs(row.lists) do
						push_dim(string.format("%s  %s: %s", indent, list.key, format.truncate(list.text, width - 12)), 0, action)
					end
				end
			end
		end
		if total > shown then
			push_dim(
				string.format("  + %d more  (<CR>: list them)", total - shown),
				0,
				{ kind = "rows", label = label, groups = groups }
			)
		end
	end
	local function page_section()
		local page = data and data.page
		if not (data and (page or data.page_loading or data.page_error)) then
			return
		end
		heading("work", "Page")
		if data.page_error then
			push("Unable to read the page: " .. data.page_error, "KcrewError")
		end
		if data.page_loading then
			push("Loading the page…", "KcrewBotDim")
		end
		if not page then
			return
		end
		for _, name in ipairs(page.order) do
			local suffix
			if page.missing[name] then
				suffix = "not current"
			elseif page.agentic[name] and page.written[name] then
				suffix = "written " .. age(now, page.written[name])
			end
			page_field(page, name, page.fields[name], suffix)
		end
		if #page.order == 0 then
			push("No field.", "KcrewBotDim")
		end
	end
	local items = data and data.board and data.board.items or {}
	push("# Dashboard · " .. input.bot.display, "KcrewHeader")
	push("")
	push(
		data and string.format("_read at %s · R refresh · <CR> opens the line_", os.date("%H:%M", data.loaded_at))
			or ("_" .. (input.message or "Loading…") .. "_"),
		"KcrewBotDim"
	)

	local has_goal = data and data.goals and #data.goals.goals > 0
	if data and not has_goal then
		page_section()
	end
	if data then
		heading("goal", "Goal")
		if data.goals then
			local goals = data.goals.goals
			for _, goal in ipairs(goals) do
				local prefix = #goals > 1 and (goal.number .. ". ") or ""
				for index, line in ipairs(M.wrap(prefix .. goal.text, width)) do
					push(index > 1 and #goals > 1 and ("   " .. line) or line)
				end
			end
			if #goals == 0 then
				push("No goal yet.", "KcrewBotDim")
			end
			if data.goals.credits then
				push(string.format("%.2f credits spent so far", data.goals.credits), "KcrewBotDim")
			end
		else
			push("Unable to read the goals: " .. (data.goals_error or "no answer"), "KcrewError")
		end

		if has_goal then
			page_section()
		end

		heading("busy", "In progress")
		local first = #view.lines
		if input.phase then
			local elapsed = input.phase.elapsed and (" · " .. format.elapsed(input.phase.elapsed)) or ""
			push(
				string.format("%s %s · %s%s", dot, input.bot.display, format.truncate(input.phase.label, 50), elapsed),
				"KcrewRunning"
			)
		end
		for _, item in ipairs(items) do
			local outcome = core.outcome(item)
			if outcome.tone == "progress" then
				local step = item.events[#item.events]
				local since = item.events[1] and item.events[1].ts
				local parts = {}
				if step and step.text ~= "" then
					table.insert(parts, format.truncate(step.text, 50))
				end
				if since then
					table.insert(parts, format.elapsed(math.max(0, now - since)))
				end
				item_line(item, outcome, table.concat(parts, " · "))
			end
		end
		if #view.lines == first then
			push("Nothing is running.", "KcrewBotDim")
		end
	end

	heading("attention", "Waiting on you")
	local first = #view.lines
	if waiting.approval then
		push(
			"▌ Approval · "
				.. format.truncate(waiting.approval.tool, TEXT_WIDTH)
				.. "  (<CR>: open the chat, then <CR> approves)",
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
				.. "  (<CR>: open the chat, then <CR> answers)",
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
	for _, item in ipairs(items) do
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

	heading("work", "Workstreams")
	if data.board_error then
		push("Unable to read the work board: " .. data.board_error, "KcrewError")
	elseif not data.board then
		push("This chat keeps no work ledger.", "KcrewBotDim")
	elseif #items == 0 then
		push("No item yet.", "KcrewBotDim")
	else
		local sentence = data.board.goal:match("^(.-[%.!?])%s") or data.board.goal
		push(format.truncate(sentence ~= "" and sentence or "Work items", width), "KcrewHeader")
		push(M.progress(core.closed(items)), "KcrewRunning")
		local sorted = core.newest_first(items)
		for index, item in ipairs(sorted) do
			if index <= RECENT_ITEMS or input.expanded then
				item_line(item, core.outcome(item), age(now, core.last_ts(item)))
			end
		end
		if #sorted > RECENT_ITEMS and not input.expanded then
			push(string.format("+ %d older  (<CR>: list them)", #sorted - RECENT_ITEMS), "KcrewBotDim", { kind = "older" })
		end
	end

	if data.goals then
		heading("goal", "Key results")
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
	end

	heading("link", "Links")
	local found, seen = {}, {}
	local function link(label, value, action)
		local key = action and (action.url or action.path or action.slug)
		if not key or seen[key] then
			return
		end
		seen[key] = true
		table.insert(found, {
			text = string.format("%s %s", label, format.truncate(value, width - #label - 1)),
			action = action,
		})
	end
	for _, item in ipairs(core.newest_first(items)) do
		if item.pr and item.pr_url then
			link(string.format("PR #%d", item.pr), item.pr_url, { kind = "url", url = item.pr_url })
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
				{ kind = "artifact", slug = report.slug }
			)
		end
	end
	for index, entry in ipairs(found) do
		if index > MAX_LINKS then
			break
		end
		push(entry.text, "KcrewFileRef", entry.action)
	end
	if #found > MAX_LINKS then
		push(string.format("+ %d more", #found - MAX_LINKS), "KcrewBotDim")
	end
	if #found == 0 then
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
		if mark.col then
			vim.api.nvim_buf_set_extmark(
				buf,
				M.NAMESPACE,
				mark.lnum - 1,
				mark.col,
				{ end_row = mark.lnum - 1, end_col = mark.end_col, hl_group = mark.group }
			)
		else
			vim.api.nvim_buf_set_extmark(
				buf,
				M.NAMESPACE,
				mark.lnum - 1,
				0,
				{ end_row = mark.lnum, hl_group = mark.group, hl_eol = true }
			)
		end
	end
end

---@class KcrewDashboardState
---@field slug string
---@field data KcrewDashboardData?
---@field message string?
---@field view KcrewDashboardView?
---@field signature string?
---@field expanded boolean? The older work items are listed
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
	local win = vim.fn.bufwinid(buf)
	state.view = M.build({
		bot = bot,
		data = state.data,
		waiting = waiting,
		message = state.message,
		width = win ~= -1 and (vim.api.nvim_win_get_width(win) - 4) or nil,
		phase = require("kcrew.core.chats").phase(require("kcrew.core.chats").get(state.slug)),
		expanded = state.expanded,
	})
	local cursor = win ~= -1 and vim.api.nvim_win_get_cursor(win) or nil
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
		require("kcrew.ui.info").close()
		return require("kcrew").chat(state.slug)
	end
	if action.kind == "older" then
		state.expanded = true
		return M.render(buf, true)
	end
	if action.kind == "item" then
		return require("kcrew.ui.detail").open_item(action.item)
	end
	if action.kind == "url" then
		return vim.ui.open(action.url)
	end
	if action.kind == "row" then
		return require("kcrew.ui.info").show_lines(row_detail(action.row, os.time()), action.label)
	end
	if action.kind == "rows" then
		return require("kcrew.ui.info").show_lines(rows_detail(action.groups, os.time()), action.label)
	end
	if action.kind == "artifact" then
		return require("kcrew.ui.artifacts").open(action.slug)
	end
	require("kcrew.ui.keys").open_file(action.path)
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
	local keys = require("kcrew.ui.keys")
	local map = keys.attach(buf, {
		refresh = function()
			M.load(buf)
		end,
		open_in_app = function()
			require("kcrew.ui.keys").open_bot_in_app(slug)
		end,
		act = function()
			run_action(buf)
		end,
		url = function()
			local action = state.view and state.view.actions[vim.fn.line(".")]
			if action and action.kind == "url" then
				return action.url
			end
			return action and action.kind == "row" and action.row.url or nil
		end,
	})
	map("go", function()
		local action = state.view and state.view.actions[vim.fn.line(".")]
		local url = keys.url_under_cursor() or (action and action.kind == "row" and action.row.url)
		if url then
			return vim.ui.open(url)
		end
		keys.open_bot_in_app(slug)
	end, "open the URL of the row or under the cursor, else in the app")
	M.load(buf)
end

---@param slug string
function M.open(slug)
	local name = M.uri(slug)
	local existing = vim.fn.bufnr(name)
	if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
		require("kcrew.ui.info").show(existing, "Dashboard · " .. slug)
		return M.load(existing)
	end
	local buf = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(buf, name)
	require("kcrew.ui.info").show(buf, "Dashboard · " .. slug)
	M.attach(buf, slug)
end

return M
