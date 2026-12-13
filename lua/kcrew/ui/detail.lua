local render = require("kcrew.ui.render")

local M = {}

---@param value string
---@return string[]
local function lines_of(value)
	return vim.split((value:gsub("\r\n", "\n"):gsub("\r", "\n")), "\n", { plain = true })
end

---@param tool KcrewToolCall
---@return string[]
function M.lines(tool)
	local lines = { tool.title, "" }
	local input = render.compact_input(tool.input)
	if input ~= "" then
		table.insert(lines, "Input")
		vim.list_extend(lines, lines_of(input))
		table.insert(lines, "")
	end
	local output = (tool.output:gsub("%s+$", ""))
	table.insert(lines, "Output")
	vim.list_extend(lines, output ~= "" and lines_of(output) or { tool.done and "(none)" or "(running…)" })
	return lines
end

---@param lines string[]
---@param title string
---@return integer win
local function float(lines, title)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.bo[buf].bufhidden = "wipe"
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	local width = math.max(40, math.floor(vim.o.columns * 0.8))
	local height = math.max(3, math.min(#lines + 1, math.floor((vim.o.lines - 4) * 0.8)))
	local win = vim.api.nvim_open_win(buf, true, {
		relative = "editor",
		width = math.min(width, vim.o.columns - 2),
		height = math.min(height, vim.o.lines - 4),
		row = math.floor((vim.o.lines - height) / 2) - 1,
		col = math.floor((vim.o.columns - width) / 2),
		style = "minimal",
		border = "rounded",
		title = " " .. title .. " ",
	})
	vim.api.nvim_set_option_value("wrap", true, { scope = "local", win = win })
	local border = require("honcho.highlight").border(require("kcrew.ui.menus").border_color())
	if border then
		vim.api.nvim_set_option_value("winhighlight", border, { scope = "local", win = win })
	end
	for _, lhs in ipairs({ "q", "<Esc>" }) do
		vim.keymap.set("n", lhs, function()
			pcall(vim.api.nvim_win_close, win, true)
		end, { buffer = buf, silent = true, desc = "Kcrew: close" })
	end
	return win
end

---Shows a tool call in a floating window: title, input and the whole output.
---@param tool KcrewToolCall
---@return integer win
function M.open(tool)
	return float(M.lines(tool), "Tool call")
end

---@param item KcrewBoardItem
---@return string[]
function M.item_lines(item)
	local outcome = require("kcrew.core.dashboard").outcome(item)
	local lines = { item.title, "", "State: " .. outcome.word }
	if item.status ~= "" then
		table.insert(lines, "Last report: " .. item.status)
	end
	if item.pr then
		table.insert(lines, "PR: #" .. item.pr .. (item.pr_url and (" " .. item.pr_url) or ""))
	end
	if item.ask then
		table.insert(lines, "Ask: " .. item.ask)
	end
	if item.summary ~= "" then
		vim.list_extend(lines, { "", "Summary" })
		vim.list_extend(lines, lines_of(item.summary))
	end
	if #item.events > 0 then
		vim.list_extend(lines, { "", "Events" })
		for _, event in ipairs(item.events) do
			local kind = event.status ~= "" and (event.kind .. "/" .. event.status) or event.kind
			local when = event.ts and os.date("%m-%d %H:%M", event.ts) or "--"
			table.insert(lines, string.format("%s  %s%s", when, kind, event.text ~= "" and (": " .. event.text) or ""))
		end
	end
	return lines
end

---Shows a work item in a floating window: state, summary, pull request and times.
---@param item KcrewBoardItem
---@return integer win
function M.open_item(item)
	return float(M.item_lines(item), "Work item")
end

return M
