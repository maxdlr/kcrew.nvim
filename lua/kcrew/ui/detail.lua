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

---Shows a tool call in a floating window: title, input and the whole output.
---@param tool KcrewToolCall
---@return integer win
function M.open(tool)
	return require("kcrew.ui.info").show_lines(M.lines(tool), "Tool call")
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
	return require("kcrew.ui.info").show_lines(M.item_lines(item), "Work item")
end

return M
