local format = require("kcrew.ui.format")

local M = {}

local PILL_WIDTH = 60
local GAP = "  "
local INDENT = "  "

---@class KcrewOptions
---@field labels string[]
---@field body string The message without the marker line

---Reads the `[OPTIONS: a | b]` marker that ends an answer: only the last line counts, and what follows the
---closing bracket on that line is ignored. Labels split on `|`, else on `,` (the rule of the app).
---@param text string
---@return KcrewOptions?
function M.parse(text)
	local lines = vim.split((text:gsub("\r\n", "\n"):gsub("\r", "\n")), "\n", { plain = true })
	while #lines > 0 and vim.trim(lines[#lines]) == "" do
		table.remove(lines)
	end
	local inner = (lines[#lines] or ""):match("^%[OPTIONS:([^%]]*)%]")
	if not inner then
		return nil
	end
	local separator = inner:find("|", 1, true) and "|" or ","
	local labels = {}
	for _, label in ipairs(vim.split(inner, separator, { plain = true })) do
		label = vim.trim(label)
		if label ~= "" then
			table.insert(labels, label)
		end
	end
	if #labels == 0 then
		return nil
	end
	table.remove(lines)
	return { labels = labels, body = table.concat(lines, "\n") }
end

---Pills `( A )  ( B )` wrapped to the width; a pill never splits.
---@param labels string[]
---@param width integer
---@return string[]
function M.pills(labels, width)
	local lines, current = {}, ""
	for _, label in ipairs(labels) do
		local pill = "( " .. format.truncate(label, PILL_WIDTH) .. " )"
		if current == "" then
			current = INDENT .. pill
		elseif vim.fn.strdisplaywidth(current .. GAP .. pill) <= width then
			current = current .. GAP .. pill
		else
			table.insert(lines, current)
			current = INDENT .. pill
		end
	end
	if current ~= "" then
		table.insert(lines, current)
	end
	return lines
end

return M
