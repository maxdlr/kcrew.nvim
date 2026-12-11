local M = {}

M.MAX_DIAGNOSTICS = 50
M.MAX_MESSAGE = 300

---@param template string
---@param vars table<string, string>
---@return string? text
---@return string? err A placeholder the template uses but nothing provides: nothing must be sent
function M.render(template, vars)
	local missing
	local text = template:gsub("{([%a_][%w_]*)}", function(name)
		local value = vars[name]
		if value == nil then
			missing = missing or name
			return nil
		end
		return value
	end)
	if missing then
		return nil, string.format("unknown placeholder {%s} in the template", missing)
	end
	return text, nil
end

---@param path string
---@param patterns string[] File name globs
---@return boolean True when the file must never be sent
function M.denied(path, patterns)
	local name = vim.fs.basename(path)
	for _, pattern in ipairs(patterns) do
		local ok, regex = pcall(vim.fn.glob2regpat, pattern)
		if ok and vim.fn.match(name, regex) >= 0 then
			return true
		end
	end
	return false
end

local SEVERITY = { "error", "warning", "info", "hint" }

---@param list vim.Diagnostic[]
---@return string
function M.format_diagnostics(list)
	if #list == 0 then
		return "(none)"
	end
	local sorted = vim.list_slice(list)
	table.sort(sorted, function(a, b)
		if a.severity ~= b.severity then
			return (a.severity or 9) < (b.severity or 9)
		end
		return a.lnum < b.lnum
	end)
	local lines = {}
	for index, item in ipairs(sorted) do
		if index > M.MAX_DIAGNOSTICS then
			table.insert(lines, string.format("… and %d more", #sorted - M.MAX_DIAGNOSTICS))
			break
		end
		local message = vim.trim((item.message or ""):gsub("%s+", " "))
		if #message > M.MAX_MESSAGE then
			message = message:sub(1, M.MAX_MESSAGE) .. "…"
		end
		local source = item.source and item.source ~= "" and (" (" .. item.source .. ")") or ""
		table.insert(
			lines,
			string.format(
				"- line %d:%d %s: %s%s",
				item.lnum + 1,
				item.col + 1,
				SEVERITY[item.severity or 1] or "error",
				message,
				source
			)
		)
	end
	return table.concat(lines, "\n")
end

return M
