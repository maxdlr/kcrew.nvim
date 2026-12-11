local format = require("kcrew.ui.format")
local markdown = require("kcrew.ui.markdown")

local M = {}

M.MAX_OUTPUT_LINES = 40
local INPUT_WIDTH = 160
local UNKNOWN_WIDTH = 80

---@class KcrewMark
---@field lnum integer 1-based
---@field col integer 0-based
---@field end_col integer
---@field group string

---@class KcrewSpan
---@field id string
---@field role KcrewRole
---@field first integer 1-based line
---@field last integer 1-based line
---@field pending string? The message is local and not confirmed yet (what is happening to it)
---@field placeholder boolean? Not a message: the place where the answer of the bot will appear

---@class KcrewRendered
---@field lines string[]
---@field marks KcrewMark[]
---@field folds string[] `foldexpr` value per line
---@field index KcrewSpan[]
---@field unknown integer Messages with a role this plugin does not know
---@field markdown { first: integer, last: integer }[] Body lines of the assistant messages, when they are rendered as markdown

---@class KcrewRenderOpts
---@field bot_name string
---@field approval KcrewApproval? Tool call waiting for a decision
---@field question KcrewQuestionCard? Question waiting for an answer
---@field cards table<string, KcrewCard>? Full cards by id, when the gateway listed them
---@field placeholder boolean? Reserve the place of the answer the bot is about to write
---@field markdown boolean? Align the tables of the assistant messages and report where their bodies are
---@field now integer? Epoch seconds

---@param ts integer?
---@param now integer
---@return string
function M.time(ts, now)
	if not ts then
		return ""
	end
	if os.date("%Y-%m-%d", ts) == os.date("%Y-%m-%d", now) then
		return tostring(os.date("%H:%M", ts))
	end
	return tostring(os.date("%m-%d %H:%M", ts))
end

---@param value string
---@return string[]
local function split(value)
	local lines = {}
	for line in (value:gsub("\r\n", "\n"):gsub("\r", "\n") .. "\n"):gmatch("(.-)\n") do
		table.insert(lines, line)
	end
	while #lines > 1 and lines[#lines] == "" do
		table.remove(lines)
	end
	return lines
end

---@param input string Raw JSON of a tool call
---@return string
local function compact_input(input)
	if input == "" then
		return ""
	end
	local ok, data = pcall(vim.json.decode, input)
	if ok and type(data) == "table" then
		if type(data.command) == "string" then
			return data.command
		end
		local encoded_ok, encoded = pcall(vim.json.encode, data)
		if encoded_ok then
			return encoded
		end
	end
	return input
end

---@param stats KcrewTurnStats?
---@return string
local function stats_suffix(stats)
	if not stats then
		return ""
	end
	local parts = {}
	if stats.model and stats.model ~= "" then
		table.insert(parts, stats.model)
	end
	if stats.elapsed_ms then
		table.insert(parts, string.format("%.1f s", stats.elapsed_ms / 1000))
	end
	return #parts > 0 and (" · " .. table.concat(parts, " · ")) or ""
end

---@class KcrewBuilder
---@field lines string[]
---@field marks KcrewMark[]
---@field folds string[]
---@field markdown { first: integer, last: integer }[]

---@param builder KcrewBuilder
---@param line string
---@param group string?
---@param fold string?
---@return integer lnum
local function push(builder, line, group, fold)
	table.insert(builder.lines, line)
	local lnum = #builder.lines
	builder.folds[lnum] = fold or "0"
	if group and line ~= "" then
		table.insert(builder.marks, { lnum = lnum, col = 0, end_col = #line, group = group })
	end
	return lnum
end

---@param builder KcrewBuilder
---@param tool KcrewToolCall
local function push_tool(builder, tool)
	local detail = {}
	local input = compact_input(tool.input)
	if input ~= "" then
		table.insert(detail, "    in   " .. format.truncate(input, INPUT_WIDTH))
	end
	local output = (tool.output:gsub("%s+$", ""))
	if output ~= "" then
		local lines = split(output)
		for position = 1, math.min(#lines, M.MAX_OUTPUT_LINES) do
			table.insert(detail, "    " .. lines[position])
		end
		if #lines > M.MAX_OUTPUT_LINES then
			table.insert(detail, string.format("    … (%d more lines)", #lines - M.MAX_OUTPUT_LINES))
		end
	end
	local title = format.truncate(tool.title, 120)
	local header = string.format("  ▸ %s  %s", title, tool.done and "✓" or "…")
	push(builder, header, "KcrewTool", #detail > 0 and ">1" or "0")
	for _, line in ipairs(detail) do
		push(builder, line, "KcrewToolDetail", "1")
	end
end

---@param builder KcrewBuilder
---@param change KcrewCardChange
local function push_change(builder, change)
	if #change.add > 0 or #change.remove > 0 then
		push(builder, "  " .. change.label .. ":", "KcrewToolDetail")
		for _, item in ipairs(change.add) do
			push(builder, "    + " .. format.truncate(item, UNKNOWN_WIDTH), "KcrewToolDetail")
		end
		for _, item in ipairs(change.remove) do
			push(builder, "    - " .. format.truncate(item, UNKNOWN_WIDTH), "KcrewToolDetail")
		end
	elseif change.before or change.after then
		local line = change.before and (change.before .. " → " .. (change.after or "(removed)")) or change.after or ""
		push(builder, "  " .. change.label .. ": " .. format.truncate(line, UNKNOWN_WIDTH), "KcrewToolDetail")
	else
		push(builder, "  " .. change.label, "KcrewToolDetail")
	end
end

---A card of the app (a bot's proposal): what it says, and what can be done with it here.
---@param message KcrewMessage
---@param detail KcrewCard? The card as the card list describes it
---@param now integer
---@param builder KcrewBuilder
local function push_card(message, detail, now, builder)
	local ref = message.card
	if not ref and not detail then
		return push(builder, "▤ card · " .. format.truncate(message.text, UNKNOWN_WIDTH), "KcrewNotice")
	end
	local title = detail and detail.title ~= "" and detail.title or ref and ref.title ~= "" and ref.title or message.text
	local status = detail and detail.status or ref and ref.status or ""
	local risk = detail and detail.risk or ref and ref.risk or ""
	local head = "▌ Card · " .. format.truncate(title, 100)
	if status ~= "" then
		head = head .. "  [" .. status .. (risk ~= "" and risk ~= "normal" and (" · " .. risk .. " risk") or "") .. "]"
	end
	push(builder, head, "KcrewCard")
	if detail then
		if detail.reason ~= "" then
			push(builder, "  Why: " .. format.truncate(detail.reason, 300), "KcrewToolDetail")
		end
		for _, change in ipairs(detail.changes) do
			push_change(builder, change)
		end
	elseif ref and ref.summary ~= "" then
		push(builder, "  " .. format.truncate(ref.summary, 300), "KcrewToolDetail")
	end
	if status == "pending" then
		local left = detail and detail.expires_at and (detail.expires_at - now) or nil
		local expiry = left and left > 0 and string.format(" · answer within %s", (format.ago(left, 0):gsub(" ", "")))
			or ""
		push(builder, "  gc decline · go open in the app to apply" .. expiry, "KcrewNotice")
	end
end

---@param message KcrewMessage
---@param opts KcrewRenderOpts
---@param now integer
---@param builder KcrewBuilder
local function push_message(message, opts, now, builder)
	local role = message.role
	local stamp = M.time(message.ts, now)
	if role == "user" or role == "assistant" then
		local name = role == "user" and "You" or opts.bot_name
		local head = string.format("▎ %s  %s", name, stamp)
		if role == "assistant" then
			head = head .. (message.streaming and " · …" or stats_suffix(message.stats))
		elseif message.via then
			head = head .. " · " .. message.via
		end
		push(builder, vim.trim(head), role == "user" and "KcrewUser" or "KcrewBot")
		local body = split(message.text)
		local markdown_body = role == "assistant" and opts.markdown
		if markdown_body then
			body = markdown.align_tables(body)
		end
		local first = #builder.lines + 1
		for _, line in ipairs(body) do
			push(builder, (role == "user" and line ~= "") and ("  " .. line) or line)
		end
		if markdown_body then
			table.insert(builder.markdown, { first = first, last = #builder.lines })
		end
	elseif role == "tool" and message.tool then
		push_tool(builder, message.tool)
	elseif role == "notice" then
		push(builder, "ℹ " .. format.truncate((message.text:gsub("^%s*ℹ%s*", "")), 400), "KcrewNotice")
	elseif role == "permission" then
		push(builder, "⚿ " .. format.truncate(message.text, UNKNOWN_WIDTH), "KcrewNotice")
	elseif role == "error" then
		push(builder, "✗ " .. format.truncate((message.text:gsub("^Error:%s*", "")), 400), "KcrewError")
	elseif role == "card" then
		push_card(message, message.card and opts.cards and opts.cards[message.card.id] or nil, now, builder)
	elseif role == "system" then
		if message.stop then
			local state = message.stop.state ~= "" and message.stop.state or "stopped"
			push(builder, "⏹ " .. state, "KcrewNotice")
		else
			push(builder, format.truncate(message.text, UNKNOWN_WIDTH), "KcrewNotice")
		end
	else
		local raw = message.raw_role ~= "" and message.raw_role or "?"
		push(builder, string.format("? %s  %s", raw, format.truncate(message.text, UNKNOWN_WIDTH)), "KcrewNotice")
	end
end

---@param builder KcrewBuilder
---@param approval KcrewApproval
local function push_approval(builder, approval)
	push(builder, "▌ Approval needed · " .. format.truncate(approval.tool, 100), "KcrewApproval")
	local input = compact_input(approval.input)
	if input ~= "" then
		push(builder, "    " .. format.truncate(input, INPUT_WIDTH), "KcrewToolDetail")
	end
	push(builder, "  ga approve · gd refuse · gA always allow · go open in the app", "KcrewNotice")
end

---@param builder KcrewBuilder
---@param card KcrewQuestionCard
local function push_question(builder, card)
	for position, item in ipairs(card.questions) do
		local head = item.header ~= "" and (" · " .. item.header) or ""
		push(builder, "▌ Question" .. head, "KcrewQuestion")
		push(builder, "  " .. item.question)
		for number, option in ipairs(item.options) do
			local detail = option.description ~= "" and ("  " .. format.truncate(option.description, 80)) or ""
			push(builder, string.format("  %d. %s%s", number, option.label, detail))
		end
		if item.multi then
			push(builder, "  (several choices: answer in the app with go)", "KcrewNotice")
		end
		if position < #card.questions then
			push(builder, "")
		end
	end
	push(builder, "  gq answer · gx dismiss · go open in the app", "KcrewNotice")
end

---@param messages KcrewMessage[]
---@param opts KcrewRenderOpts
---@return KcrewRendered
function M.build(messages, opts)
	local now = opts.now or os.time()
	local builder = { lines = {}, marks = {}, folds = {}, markdown = {} }
	local index, unknown = {}, 0
	for position, message in ipairs(messages) do
		if position > 1 then
			push(builder, "")
		end
		local first = #builder.lines + 1
		push_message(message, opts, now, builder)
		if message.role == "unknown" then
			unknown = unknown + 1
		end
		table.insert(
			index,
			{ id = message.id, role = message.role, first = first, last = #builder.lines, pending = message.pending }
		)
	end
	if opts.placeholder then
		if #builder.lines > 0 then
			push(builder, "")
		end
		local first = #builder.lines + 1
		push(builder, "▎ " .. opts.bot_name, "KcrewBot")
		push(builder, "  …", "KcrewNotice")
		table.insert(
			index,
			{ id = "pending-reply", role = "assistant", first = first, last = #builder.lines, placeholder = true }
		)
	end
	if opts.approval then
		if #builder.lines > 0 then
			push(builder, "")
		end
		push_approval(builder, opts.approval)
	end
	if opts.question then
		if #builder.lines > 0 then
			push(builder, "")
		end
		push_question(builder, opts.question)
	end
	return {
		lines = builder.lines,
		marks = builder.marks,
		folds = builder.folds,
		index = index,
		unknown = unknown,
		markdown = builder.markdown,
	}
end

---@param index KcrewSpan[]
---@param lnum integer
---@return KcrewSpan? span
---@return integer? position
function M.span_at(index, lnum)
	local low, high = 1, #index
	while low <= high do
		local middle = math.floor((low + high) / 2)
		local span = index[middle]
		if lnum < span.first then
			high = middle - 1
		elseif lnum > span.last then
			low = middle + 1
		else
			return span, middle
		end
	end
	return nil, nil
end

---@param lines string[]
---@param first integer
---@param last integer
---@return { first: integer, last: integer }[] Content lines of each fenced block (fences excluded)
function M.code_blocks(lines, first, last)
	local blocks, open = {}, nil
	for lnum = first, last do
		if (lines[lnum] or ""):match("^%s*```") then
			if open then
				table.insert(blocks, { first = open + 1, last = lnum - 1 })
				open = nil
			else
				open = lnum
			end
		end
	end
	if open then
		table.insert(blocks, { first = open + 1, last = last })
	end
	return blocks
end

return M
