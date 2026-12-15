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
	local gap = width - vim.api.nvim_strwidth(text)
	if side == "right" then
		return string.rep(" ", gap) .. text
	elseif side == "center" then
		local before = math.floor(gap / 2)
		return string.rep(" ", before) .. text .. string.rep(" ", gap - before)
	end
	return text .. string.rep(" ", gap)
end

---A column is never narrowed below this many display columns: past that, the window's 'wrap' takes over.
local MIN_COLUMN = 6

---@param text string
---@return string[] words With each `inline code` span kept whole
local function words_of(text)
	local words, position = {}, 1
	while position <= #text do
		local first = text:find("%S", position)
		if not first then
			break
		end
		local last = first
		while last <= #text and not text:sub(last, last):match("%s") do
			if text:sub(last, last) == "`" then
				local closing = text:find("`", last + 1, true)
				last = closing or last
			end
			last = last + 1
		end
		table.insert(words, text:sub(first, last - 1))
		position = last
	end
	return words
end

---@param word string
---@param width integer
---@return string[] Pieces of `word` no wider than `width`
local function cut(word, width)
	local pieces, current, used = {}, {}, 0
	for _, char in ipairs(vim.fn.split(word, "\\zs")) do
		local size = vim.api.nvim_strwidth(char)
		if used + size > width and used > 0 then
			table.insert(pieces, table.concat(current))
			current, used = {}, 0
		end
		table.insert(current, char)
		used = used + size
	end
	table.insert(pieces, table.concat(current))
	return pieces
end

---@param text string
---@param width integer
---@return string[] Lines no wider than `width`, cut at spaces when a word fits
local function wrap(text, width)
	if vim.api.nvim_strwidth(text) <= width then
		return { text }
	end
	local lines, line = {}, ""
	for _, word in ipairs(words_of(text)) do
		local pieces = vim.api.nvim_strwidth(word) > width and cut(word, width) or { word }
		for _, piece in ipairs(pieces) do
			local joined = line == "" and piece or (line .. " " .. piece)
			if vim.api.nvim_strwidth(joined) <= width then
				line = joined
			else
				table.insert(lines, line)
				line = piece
			end
		end
	end
	table.insert(lines, line)
	return lines
end

---Narrows the widest columns, one column of text at a time, until the table fits in `room`. A column keeps the
---width of its header: a header on two lines would no longer be followed by the delimiter row.
---@param widths integer[] Natural width of each column, narrowed in place
---@param header string[]
---@param room integer Columns of text left for the cells
---@return boolean fits False when even the narrowest columns are too wide
local function narrow(widths, header, room)
	local floor, total = {}, 0
	for column, width in ipairs(widths) do
		floor[column] = math.max(math.min(width, MIN_COLUMN), vim.api.nvim_strwidth(header[column] or ""))
		total = total + width
	end
	while total > room do
		local widest
		for column, width in ipairs(widths) do
			if width > floor[column] and (not widest or width > widths[widest]) then
				widest = column
			end
		end
		if not widest then
			return false
		end
		widths[widest] = widths[widest] - 1
		total = total - 1
	end
	return true
end

---@param block string[] Consecutive table lines
---@param max_width integer? Columns of text of the window: a wider table gets its cells wrapped to fit
---@return string[] lines
---@return integer[]? ends Position in `lines` of the last line of each row of the body
---@return string? separator Line drawn under each row: the columns of the table, filled with dashes
local function format_table(block, max_width)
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
			widths[column] = math.max(widths[column], vim.api.nvim_strwidth(row[column] or ""))
		end
	end
	local indent = block[1]:match("^%s*")
	local natural = vim.deepcopy(widths)
	local wrapped = false
	if max_width then
		local frame = vim.api.nvim_strwidth(indent) + 3 * columns + 1
		local total = frame
		for _, width in ipairs(widths) do
			total = total + width
		end
		if total > max_width then
			wrapped = narrow(widths, header, max_width - frame)
			if not wrapped then
				widths = natural
			end
		end
	end
	local function line_of(row)
		local parts = {}
		for column = 1, columns do
			parts[column] = pad(row[column] or "", widths[column], sides[column])
		end
		return indent .. "| " .. table.concat(parts, " | ") .. " |"
	end
	---@param row string[]
	---@return string[] Lines of the row, more than one when a cell is wrapped
	local function lines_of(row)
		if not wrapped then
			return { line_of(row) }
		end
		local pieces, height = {}, 1
		for column = 1, columns do
			pieces[column] = wrap(row[column] or "", widths[column])
			height = math.max(height, #pieces[column])
		end
		local lines = {}
		for line = 1, height do
			local cells = {}
			for column = 1, columns do
				cells[column] = pieces[column][line] or ""
			end
			table.insert(lines, line_of(cells))
		end
		return lines
	end
	local out = lines_of(header)
	local rule = {}
	for column = 1, columns do
		local width, side = widths[column], sides[column]
		local marks = (side == "center" and 2) or (side == "right" and 1) or 0
		rule[column] = (side == "center" and ":" or "") .. string.rep("-", width - marks) .. (side ~= "left" and ":" or "")
	end
	table.insert(out, indent .. "| " .. table.concat(rule, " | ") .. " |")
	local dashes = {}
	for column = 1, columns do
		dashes[column] = string.rep("-", widths[column])
	end
	local separator = indent .. "| " .. table.concat(dashes, " | ") .. " |"
	local ends = {}
	for position = 2, #rows do
		vim.list_extend(out, lines_of(rows[position]))
		table.insert(ends, #out)
	end
	return out, ends, separator
end

---Pads the cells of every markdown table so the columns line up, in the text and in ```md fences. A table whose
---delimiter row has not arrived yet (a streaming answer) and the content of the other fences are left as they are.
---@param lines string[]
---@param width integer? Columns of text of the window: a wider table has its cells wrapped, adding rows
---@return string[] lines The same lines in the same order; more of them when a table was wrapped
---@return table<integer, string> separators By position in `lines` of the last line of a row: the line to draw
---under it
function M.align_tables(lines, width)
	local out, separators, fence, position = {}, {}, nil, 1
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
			local before = #out
			local formatted, ends, separator = format_table(vim.list_slice(lines, position, last), width)
			vim.list_extend(out, formatted)
			for _, row_end in ipairs(ends or {}) do
				separators[before + row_end] = separator
			end
			position = last + 1
		else
			table.insert(out, line)
			position = position + 1
		end
	end
	return out, separators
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
