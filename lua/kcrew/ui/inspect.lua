local bots = require("kcrew.core.bots")
local format = require("kcrew.ui.format")
local inspect_api = require("kcrew.api.inspect")
local notify = require("kcrew.notify").notify

local M = {}

M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_inspect")

---The facets the gateway reads one by one, then the dashboard, which is built from several reads.
M.FACETS = vim.list_extend(vim.deepcopy(inspect_api.KINDS), { "dashboard" })

---@type table<KcrewInspectKind, string>
local TITLES = { briefing = "Briefing", rules = "Rules", goals = "Goals", activity = "Activity" }

---@param name string
---@return string? slug
---@return KcrewInspectKind? kind
function M.parse(name)
	local slug, kind = name:match("^kcrew://bot/([^/]+)/(%a+)$")
	if slug and vim.tbl_contains(M.FACETS, kind) then
		return slug, kind
	end
	return nil, nil
end

---@param slug string
---@param kind KcrewInspectKind
---@return string
function M.uri(slug, kind)
	return string.format("kcrew://bot/%s/%s", slug, kind)
end

---@param row any A row whose shape is not known: a key result, a report
---@return string
function M.describe_row(row)
	if type(row) == "string" then
		return row
	end
	if type(row) == "table" then
		for _, key in ipairs({ "text", "title", "name", "summary", "label" }) do
			if type(row[key]) == "string" and row[key] ~= "" then
				return row[key]
			end
		end
		local ok, encoded = pcall(vim.json.encode, row)
		return ok and format.truncate(encoded, 200) or "?"
	end
	return tostring(row)
end

---@param now integer
---@param ts integer?
---@return string
local function when(now, ts)
	return ts and (os.date("%Y-%m-%d %H:%M", ts) .. " (" .. format.ago(now, ts) .. " ago)") or "never"
end

---@param text string
---@return string[]
local function split(text)
	return vim.split(text, "\n", { plain = true })
end

---@param flag any
---@return string
local function yes(flag)
	return flag == true and "on" or "off"
end

---@param title string
---@param meta string?
---@return string[]
local function head(title, meta)
	local lines = { "# " .. title }
	if meta and meta ~= "" then
		table.insert(lines, "")
		table.insert(lines, "_" .. meta .. "_")
	end
	table.insert(lines, "")
	return lines
end

---@param kind KcrewInspectKind
---@param data any Decoded facet
---@param name string Display name of the bot
---@param now integer
---@return string[]
function M.lines(kind, data, name, now)
	local title = TITLES[kind] .. " · " .. name
	if kind == "briefing" then
		local notes = {}
		if data.updated then
			table.insert(notes, "updated " .. when(now, data.updated))
		end
		if data.redacted then
			table.insert(notes, "a secret was replaced by a placeholder")
		end
		if data.truncated then
			table.insert(notes, "the end is cut")
		end
		local lines = head(title, table.concat(notes, " · "))
		if not data.supported then
			table.insert(lines, "The briefing cannot be read safely on this platform.")
		elseif data.text == "" then
			table.insert(lines, "No notes yet: the bot writes its briefing as it works.")
		else
			vim.list_extend(lines, split(data.text))
		end
		return lines
	end
	if kind == "rules" then
		local lines = head(
			title,
			data.max_chars > 0 and string.format("read-only here · up to %d characters", data.max_chars) or "read-only here"
		)
		if data.text == "" then
			table.insert(lines, "No rules.")
		else
			vim.list_extend(lines, split(data.text))
		end
		return lines
	end
	if kind == "goals" then
		local lines =
			head(title, data.credits and string.format("%.2f credits spent on this goal so far", data.credits) or nil)
		if #data.goals == 0 then
			table.insert(lines, "No goal yet: ask the bot for one, it proposes it on a card.")
		end
		for _, goal in ipairs(data.goals) do
			table.insert(lines, string.format("%d. %s", goal.number, (goal.text:gsub("\n", " "))))
			if goal.updated_by ~= "" then
				table.insert(lines, "   _set by " .. goal.updated_by .. "_")
			end
		end
		if #data.key_results > 0 then
			vim.list_extend(lines, { "", "## Key results", "" })
			for _, row in ipairs(data.key_results) do
				table.insert(lines, "- " .. M.describe_row(row))
			end
		end
		if #data.reports > 0 then
			vim.list_extend(lines, { "", "## Reports", "" })
			for _, row in ipairs(data.reports) do
				table.insert(lines, "- " .. M.describe_row(row))
			end
		end
		local s = data.schedules
		if next(s) ~= nil then
			vim.list_extend(lines, {
				"",
				"## Check-ins",
				"",
				string.format(
					"daily %s · weekly %s · monthly %s · heartbeat %s",
					yes(s.daily),
					yes(s.weekly),
					yes(s.monthly),
					yes(s.heartbeat)
				),
			})
		end
		return lines
	end
	local lines = head(title, "when the bot was last started, newest first")
	if #data == 0 then
		table.insert(lines, "No activity recorded.")
	end
	local sorted = vim.list_slice(data)
	table.sort(sorted, function(a, b)
		return a.ts > b.ts
	end)
	for _, entry in ipairs(sorted) do
		table.insert(
			lines,
			string.format(
				"- %s · %s%s",
				when(now, entry.ts),
				entry.via ~= "" and entry.via or "?",
				entry.project ~= "" and (" · " .. entry.project) or ""
			)
		)
	end
	return lines
end

---@param buf integer
---@param lines string[]
local function write(buf, lines)
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].modified = false
end

---@param slug string
---@return KcrewBot?
local function find_bot(slug)
	for _, bot in ipairs(bots.list()) do
		if bot.slug == slug then
			return bot
		end
	end
	return nil
end

---@param buf integer
---@param slug string
---@param kind KcrewInspectKind
function M.load(buf, slug, kind)
	local function show(bot)
		inspect_api.read(kind, bot, function(data, err)
			if not vim.api.nvim_buf_is_valid(buf) then
				return
			end
			if err or data == nil then
				return write(buf, { "Unable to read this: " .. (err and err.message or "no answer") })
			end
			write(buf, M.lines(kind, data, bot.display, os.time()))
		end)
	end
	local bot = find_bot(slug)
	if bot then
		return show(bot)
	end
	bots.refresh(function(_, message)
		bot = find_bot(slug)
		if not bot then
			return write(buf, { "Unable to read this: " .. (message or ("no bot named `" .. slug .. "`")) })
		end
		show(bot)
	end)
end

---@param buf integer
---@param slug string
---@param kind KcrewInspectKind|"dashboard"
function M.attach(buf, slug, kind)
	if kind == "dashboard" then
		return require("kcrew.ui.dashboard").attach(buf, slug)
	end
	---@cast kind KcrewInspectKind
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].filetype = "markdown"
	vim.bo[buf].modifiable = false
	require("kcrew.ui.keys").attach(buf, {
		refresh = function()
			M.load(buf, slug, kind)
		end,
		open_in_app = function()
			require("kcrew.ui.keys").open_bot_in_app(slug)
		end,
	})
	write(buf, { "Loading…" })
	M.load(buf, slug, kind)
end

---@param slug string
---@param kind KcrewInspectKind|"dashboard"
function M.open(slug, kind)
	if not vim.tbl_contains(M.FACETS, kind) then
		return notify(
			"Inspect",
			"Unknown facet `" .. tostring(kind) .. "` (available: " .. table.concat(M.FACETS, ", ") .. ")",
			vim.log.levels.ERROR
		)
	end
	if kind == "dashboard" then
		return require("kcrew.ui.dashboard").open(slug)
	end
	---@cast kind KcrewInspectKind
	local name = M.uri(slug, kind)
	local existing = vim.fn.bufnr(name)
	if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
		require("kcrew.ui.info").show(existing, TITLES[kind] .. " · " .. slug)
		return M.load(existing, slug, kind)
	end
	local buf = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(buf, name)
	require("kcrew.ui.info").show(buf, TITLES[kind] .. " · " .. slug)
	M.attach(buf, slug, kind)
end

---@param slug string
---@return table[] honcho items: one per facet
function M.menu_items(slug)
	local items = {}
	local descriptions = {
		briefing = "the bot's own notes",
		rules = "what it must follow",
		goals = "goals, key results, reports",
		activity = "when it ran",
	}
	local keys = { briefing = "b", rules = "r", goals = "o", activity = "a" }
	for _, kind in ipairs(inspect_api.KINDS) do
		table.insert(items, {
			label = TITLES[kind],
			desc = descriptions[kind],
			icon = require("kcrew.ui.icons").get("inspect"),
			key = keys[kind],
			action = function()
				M.open(slug, kind)
			end,
		})
	end
	return items
end

return M
