local M = {}

---@type table<string, boolean> Fence languages whose content is markdown, so its tables are aligned too
local MARKDOWN_FENCES = { md = true, markdown = true }

---@param line string
---@return string[]? cells Trimmed cells of a table row, nil when the line is not one
local function cells_of(line)
	local body = line:match("^%s*|(.*)$")
	if not body then
		return nil
	end
	body = body:gsub("%s+$", "")
	if body:sub(-1) == "|" and body:sub(-2, -2) ~= "\\" then
		body = body:sub(1, -2)
	end
	local cells, current, position = {}, {}, 1
	while position <= #body do
		local char = body:sub(position, position)
		if char == "\\" and body:sub(position + 1, position + 1) == "|" then
			table.insert(current, "\\|")
			position = position + 1
		elseif char == "|" then
			table.insert(cells, vim.trim(table.concat(current)))
			current = {}
		else
			table.insert(current, char)
		end
		position = position + 1
	end
	table.insert(cells, vim.trim(table.concat(current)))
	return cells
end

---@param cells string[]
---@return boolean
local function is_delimiter(cells)
	for _, cell in ipairs(cells) do
		if not cell:match("^:?%-+:?$") then
			return false
		end
	end
	return #cells > 0
end

---@param cell string Delimiter cell such as `:--`, `--:` or `:-:`
---@return "left"|"right"|"center"
local function alignment_of(cell)
	local left, right = cell:sub(1, 1) == ":", cell:sub(-1) == ":"
	if left and right then
		return "center"
	end
	return right and "right" or "left"
end

---@param text string
---@param width integer
---@param side "left"|"right"|"center"
---@return string
local function pad(text, width, side)
	local gap = width - vim.fn.strdisplaywidth(text)
	if side == "right" then
		return string.rep(" ", gap) .. text
	elseif side == "center" then
		local before = math.floor(gap / 2)
		return string.rep(" ", before) .. text .. string.rep(" ", gap - before)
	end
	return text .. string.rep(" ", gap)
end

---@param block string[] Consecutive table lines
---@return string[]
local function format_table(block)
	local header, delimiter = cells_of(block[1]), block[2] and cells_of(block[2])
	if not header or not delimiter or not is_delimiter(delimiter) then
		return block
	end
	local rows, columns = { header }, #header
	for position = 3, #block do
		table.insert(rows, cells_of(block[position]) or {})
	end
	for _, row in ipairs(rows) do
		columns = math.max(columns, #row)
	end
	local sides, widths = {}, {}
	for column = 1, columns do
		sides[column] = alignment_of(delimiter[column] or "---")
		widths[column] = 3
		for _, row in ipairs(rows) do
			widths[column] = math.max(widths[column], vim.fn.strdisplaywidth(row[column] or ""))
		end
	end
	local indent = block[1]:match("^%s*")
	local function line_of(row)
		local parts = {}
		for column = 1, columns do
			parts[column] = pad(row[column] or "", widths[column], sides[column])
		end
		return indent .. "| " .. table.concat(parts, " | ") .. " |"
	end
	local out = { line_of(header) }
	local rule = {}
	for column = 1, columns do
		local width, side = widths[column], sides[column]
		local marks = (side == "center" and 2) or (side == "right" and 1) or 0
		rule[column] = (side == "center" and ":" or "") .. string.rep("-", width - marks) .. (side ~= "left" and ":" or "")
	end
	table.insert(out, indent .. "| " .. table.concat(rule, " | ") .. " |")
	for position = 2, #rows do
		table.insert(out, line_of(rows[position]))
	end
	return out
end

---Pads the cells of every markdown table so the columns line up, in the text and in ```md fences. A table whose
---delimiter row has not arrived yet (a streaming answer) and the content of the other fences are left as they are.
---@param lines string[]
---@return string[] Same number of lines, in the same order
function M.align_tables(lines)
	local out, fence, position = {}, nil, 1
	while position <= #lines do
		local line = lines[position]
		local ticks, info = line:match("^%s*(```+)%s*(.-)%s*$")
		if ticks then
			if not fence then
				fence = { length = #ticks, markdown = MARKDOWN_FENCES[(info:match("^(%S*)") or ""):lower()] == true }
			elseif #ticks >= fence.length and info == "" then
				fence = nil
			end
			table.insert(out, line)
			position = position + 1
		elseif (not fence or fence.markdown) and cells_of(line) then
			local last = position
			while lines[last + 1] and cells_of(lines[last + 1]) do
				last = last + 1
			end
			vim.list_extend(out, format_table(vim.list_slice(lines, position, last)))
			position = last + 1
		else
			table.insert(out, line)
			position = position + 1
		end
	end
	return out
end

---Limits the markdown parser of a buffer to the given lines: the rest (tool output, your own messages) is not
---read as markdown. Safe to call again after every rewrite of the buffer.
---@param buf integer
---@param ranges { first: integer, last: integer }[] 1-based lines, both included
function M.scope(buf, ranges)
	local ok, parser = pcall(vim.treesitter.get_parser, buf, "markdown")
	if not ok or not parser then
		return
	end
	local regions = {}
	for _, range in ipairs(ranges) do
		table.insert(regions, { { range.first - 1, 0, range.last, 0 } })
	end
	---@diagnostic disable-next-line: invisible
	parser:set_included_regions(regions)
end

return M
