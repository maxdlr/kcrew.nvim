local format = require("kcrew.ui.format")
local ops = require("kcrew.api.ops")
local notify = require("kcrew.notify").notify

local M = {}

M.FACETS = { "usage", "lessons", "crons" }

---@param name string
---@return string? facet
function M.parse(name)
	local facet = name:match("^kcrew://(%a+)$")
	return facet and vim.tbl_contains(M.FACETS, facet) and facet or nil
end

---@param usage KcrewUsage
---@param days integer
---@return string[]
function M.usage_lines(usage, days)
	local lines = {
		string.format("# Usage · %s .. %s", usage.from, usage.to),
		"",
		string.format("_%d day(s), by %s · %.2f credits · %d turn(s)_", days, usage.by, usage.credits, usage.turns),
		"",
		string.format("| %-24s | %9s | %5s |", usage.by, "credits", "turns"),
		string.format("|%s|%s|%s|", string.rep("-", 26), string.rep("-", 11), string.rep("-", 7)),
	}
	for _, row in ipairs(usage.rows) do
		table.insert(lines, string.format("| %-24s | %9.2f | %5d |", format.truncate(row.key, 24), row.credits, row.turns))
	end
	table.insert(lines, string.format("| %-24s | %9.2f | %5d |", "total", usage.credits, usage.turns))
	if usage.truncated then
		vim.list_extend(lines, { "", "_The list is cut: shorten the period._" })
	end
	return lines
end

---@param title string
---@param text string
---@param empty string
---@return string[]
function M.text_lines(title, text, empty)
	local lines = { "# " .. title, "", "_read-only here_", "" }
	local body = vim.trim(text)
	vim.list_extend(lines, vim.split(body ~= "" and body or empty, "\n", { plain = true }))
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

---@param buf integer
---@param facet string
---@param opts { days: integer?, by: string? }
function M.load(buf, facet, opts)
	local function show(lines, err)
		if not vim.api.nvim_buf_is_valid(buf) then
			return
		end
		write(buf, lines or { "Unable to read this: " .. (err and err.message or "no answer") })
	end
	if facet == "usage" then
		return ops.usage(opts, function(usage, err)
			show(usage and M.usage_lines(usage, opts.days or 7), err)
		end)
	end
	local read = facet == "lessons" and ops.lessons or ops.crons
	read(function(text, err)
		show(text and M.text_lines(facet == "lessons" and "Lessons" or "Scheduled jobs", text, "Nothing here yet."), err)
	end)
end

---@param buf integer
---@param facet string
---@param opts { days: integer?, by: string? }
local function prepare(buf, facet, opts)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].filetype = "markdown"
	vim.bo[buf].modifiable = false
	vim.keymap.set("n", "R", function()
		M.load(buf, facet, opts)
	end, { buffer = buf, silent = true, desc = "Kcrew: refresh" })
	vim.keymap.set("n", "q", function()
		if #vim.api.nvim_tabpage_list_wins(0) > 1 then
			vim.cmd.close()
		else
			vim.cmd.bdelete()
		end
	end, { buffer = buf, silent = true, desc = "Kcrew: close" })
	write(buf, { "Loading…" })
	M.load(buf, facet, opts)
end

---@param facet string
---@param opts { days: integer?, by: string? }?
function M.open(facet, opts)
	opts = opts or {}
	if not vim.tbl_contains(M.FACETS, facet) then
		return notify(
			"Ops",
			"Unknown view `" .. tostring(facet) .. "` (available: " .. table.concat(M.FACETS, ", ") .. ")",
			vim.log.levels.ERROR
		)
	end
	local name = "kcrew://" .. facet
	local existing = vim.fn.bufnr(name)
	if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
		vim.api.nvim_set_current_buf(existing)
		return prepare(existing, facet, opts)
	end
	local buf = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(buf, name)
	vim.api.nvim_set_current_buf(buf)
	prepare(buf, facet, opts)
end

---@param buf integer
---@param name string Buffer name opened by `:edit` or a session restore
function M.attach_uri(buf, name)
	local facet = M.parse(name)
	if facet then
		prepare(buf, facet, {})
	end
end

return M
