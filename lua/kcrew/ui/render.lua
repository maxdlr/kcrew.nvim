local format = require("kcrew.ui.format")
local markdown = require("kcrew.ui.markdown")
local options = require("kcrew.ui.options")
local refs = require("kcrew.ui.refs")

local M = {}

local INPUT_WIDTH = 160
local UNKNOWN_WIDTH = 80

---@class KcrewMark
---@field lnum integer 1-based
---@field col integer 0-based
---@field end_col integer
---@field group string
---@field priority integer?
---@field end_lnum integer? 1-based line where the highlight ends (at `end_col`), for a mark over several lines
---@field hl_eol boolean? Continue the highlight to the right edge of the window

---@class KcrewSpan
---@field id string
---@field role KcrewRole
---@field first integer 1-based line
---@field last integer 1-based line
---@field pending string? The message is local and not confirmed yet (what is happening to it)
---@field placeholder boolean? Not a message: the place where the answer of the bot will appear
---@field hint boolean? Not a message: the line that says older messages are hidden

---@class KcrewRendered
---@field lines string[]
---@field marks KcrewMark[]
---@field index KcrewSpan[]
---@field unknown integer Messages with a role this plugin does not know
---@field markdown { first: integer, last: integer }[] Body lines of the assistant messages, when they are rendered as markdown
---@field options KcrewOptionLine[] The `[OPTIONS: ...]` markers of the answers, drawn as pills
---@field pads KcrewPad[] Virtual left margins of the lines of your messages (bubbles layout)

---@class KcrewPad
---@field lnum integer 1-based
---@field cols integer Display columns of virtual space before the line

---@class KcrewBubble
---@field width integer Columns of text of the window
---@field margin integer Columns left empty before your messages

---@class KcrewOptionLine
---@field id string Message that carries the marker
---@field first integer 1-based first line of the pills
---@field last integer
---@field labels string[]
---@field active boolean Only the marker of the last answer is active

---@class KcrewRenderOpts
---@field bot_name string
---@field approval KcrewApproval? Tool call waiting for a decision
---@field question KcrewQuestionCard? Question waiting for an answer
---@field cards table<string, KcrewCard>? Full cards by id, when the gateway listed them
---@field hidden integer? Older messages that are not shown: a line at the top says so
---@field can_load boolean? "Load more" can still show some of them
---@field placeholder boolean? Reserve the place of the answer the bot is about to write
---@field markdown boolean? Align the tables of the assistant messages and report where their bodies are
---@field now integer? Epoch seconds
---@field width integer? Columns the pills of the options wrap to (80 by default)
---@field active_id (string|false)? Answer whose options are active, `false` for none; the last answer when absent
---@field bubble KcrewBubble? Your messages are wrapped to the right part of the window and get a virtual margin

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
function M.compact_input(input)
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
---@field markdown { first: integer, last: integer }[]
---@field options KcrewOptionLine[]
---@field width integer
---@field bubble KcrewBubble?
---@field pads KcrewPad[]
---@field active_id string? The answer whose options can be picked

---@param builder KcrewBuilder
---@param line string
---@param group string?
---@return integer lnum
local function push(builder, line, group)
	table.insert(builder.lines, line)
	local lnum = #builder.lines
	if group and line ~= "" then
		table.insert(builder.marks, { lnum = lnum, col = 0, end_col = #line, group = group })
	end
	return lnum
end

---@param value string
---@param width integer
---@return string[] Pieces no wider than `width` columns, cut at a space when there is one
local function wrap(value, width)
	local pieces = {}
	while vim.fn.strdisplaywidth(value) > width do
		local used, cut, space = 0, 0, nil
		local count = vim.fn.strchars(value)
		while cut < count do
			local char = vim.fn.strcharpart(value, cut, 1)
			local size = vim.fn.strdisplaywidth(char)
			if used + size > width then
				break
			end
			used = used + size
			cut = cut + 1
			if char == " " then
				space = cut
			end
		end
		cut = math.max(cut, 1)
		local at = (space and space > 1 and cut < count) and space or cut
		table.insert(pieces, (vim.fn.strcharpart(value, 0, at):gsub("%s+$", "")))
		value = vim.fn.strcharpart(value, at):gsub("^ +", "")
	end
	table.insert(pieces, value)
	return pieces
end

---Above the treesitter highlights of the markdown answers.
local MENTION_PRIORITY = 200

---@param builder KcrewBuilder
---@param lnum integer
local function mark_mentions(builder, lnum)
	for _, mention in ipairs(refs.mentions(builder.lines[lnum])) do
		table.insert(builder.marks, {
			lnum = lnum,
			col = mention.col,
			end_col = mention.end_col,
			group = "KcrewFileRef",
			priority = MENTION_PRIORITY,
		})
	end
end

---Over the treesitter highlights (100), under the file references.
local CODE_BLOCK_PRIORITY = 110
local CODE_INLINE_PRIORITY = 120

---Paints the inline code of a line, backticks included: a run of n backticks closes with the next run of n.
---@param builder KcrewBuilder
---@param lnum integer
local function mark_inline_code(builder, lnum)
	local line, position = builder.lines[lnum], 1
	while true do
		local open_first, open_last = line:find("`+", position)
		if not open_first then
			return
		end
		local length, search, closed = open_last - open_first + 1, open_last + 1, nil
		while not closed do
			local close_first, close_last = line:find("`+", search)
			if not close_first then
				break
			end
			if close_last - close_first + 1 == length then
				closed = close_last
			end
			search = close_last + 1
		end
		if not closed then
			position = open_last + 1
		else
			table.insert(builder.marks, {
				lnum = lnum,
				col = open_first - 1,
				end_col = closed,
				group = "KcrewCodeInline",
				priority = CODE_INLINE_PRIORITY,
			})
			position = closed + 1
		end
	end
end

---Paints a fenced block, fences included, to the right edge. It starts at the first column of the text, so the
---virtual margin of the bubbles stays unpainted.
---@param builder KcrewBuilder
---@param first integer 1-based line of the opening fence
---@param last integer 1-based last line of the block
local function mark_code_block(builder, first, last)
	table.insert(builder.marks, {
		lnum = first,
		col = 0,
		end_lnum = last + 1,
		end_col = 0,
		group = "KcrewCodeBlock",
		priority = CODE_BLOCK_PRIORITY,
		hl_eol = true,
	})
end

---A tool call is one line: its title and whether it is done. The input and output are read in the detail window.
---@param builder KcrewBuilder
---@param tool KcrewToolCall
local function push_tool(builder, tool)
	push(
		builder,
		string.format("  [ %s ]  %s", format.truncate(tool.title, 120), tool.done and "✓" or "…"),
		"KcrewTool"
	)
end

---@param change KcrewCardChange
---@return string[] The rows of one change: `label: before -> after`, or the added and removed items
function M.change_lines(change)
	if #change.add > 0 or #change.remove > 0 then
		local lines = { "  " .. change.label .. ":" }
		for _, item in ipairs(change.add) do
			table.insert(lines, "    + " .. format.truncate(item, UNKNOWN_WIDTH))
		end
		for _, item in ipairs(change.remove) do
			table.insert(lines, "    - " .. format.truncate(item, UNKNOWN_WIDTH))
		end
		return lines
	elseif change.before or change.after then
		local line = change.before and (change.before .. " → " .. (change.after or "(removed)")) or change.after or ""
		return { "  " .. change.label .. ": " .. format.truncate(line, UNKNOWN_WIDTH) }
	end
	return { "  " .. change.label }
end

---@param builder KcrewBuilder
---@param change KcrewCardChange
local function push_change(builder, change)
	for _, line in ipairs(M.change_lines(change)) do
		push(builder, line, "KcrewToolDetail")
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
		push(builder, "  <CR> apply or decline · go open in the app" .. expiry, "KcrewNotice")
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
		head = vim.trim(head)
		local lnum = push(builder, head, role == "user" and "KcrewUser" or "KcrewBot")
		local bubble = role == "user" and builder.bubble or nil
		if bubble then
			local cols = math.max(bubble.margin, bubble.width - vim.fn.strdisplaywidth(head))
			table.insert(builder.pads, { lnum = lnum, cols = cols })
		end
		local marker = role == "assistant" and not message.streaming and options.parse(message.text) or nil
		local body = split(marker and marker.body or message.text)
		local markdown_body = role == "assistant" and opts.markdown
		if markdown_body then
			body = markdown.align_tables(body)
		end
		local first = #builder.lines + 1
		local block_first
		for _, line in ipairs(body) do
			local is_fence = line:match("^%s*```") ~= nil
			if is_fence and not block_first then
				block_first = #builder.lines + 1
			end
			local pieces = bubble and wrap(line, bubble.width - bubble.margin)
				or { (role == "user" and line ~= "") and ("  " .. line) or line }
			for _, piece in ipairs(pieces) do
				local lnum = push(builder, piece)
				if bubble and piece ~= "" then
					table.insert(builder.pads, { lnum = lnum, cols = bubble.margin })
				end
				if not block_first then
					mark_inline_code(builder, lnum)
				end
				mark_mentions(builder, lnum)
			end
			if is_fence and block_first and block_first <= #builder.lines - #pieces then
				mark_code_block(builder, block_first, #builder.lines)
				block_first = nil
			end
		end
		if block_first then
			mark_code_block(builder, block_first, #builder.lines)
		end
		if markdown_body then
			table.insert(builder.markdown, { first = first, last = #builder.lines })
		end
		if marker then
			local active = builder.active_id == message.id
			local group = active and "KcrewOption" or "KcrewOptionOld"
			local pills_first = #builder.lines + 1
			for _, pill in ipairs(options.pills(marker.labels, builder.width)) do
				push(builder, pill, group)
			end
			table.insert(
				builder.options,
				{ id = message.id, first = pills_first, last = #builder.lines, labels = marker.labels, active = active }
			)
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
	local input = M.compact_input(approval.input)
	if input ~= "" then
		push(builder, "    " .. format.truncate(input, INPUT_WIDTH), "KcrewToolDetail")
	end
	push(builder, "  <CR> approve, refuse or always allow · go open in the app", "KcrewNotice")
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
	push(builder, "  <CR> answer or dismiss · go open in the app", "KcrewNotice")
end

---@class KcrewTail
---@field from integer Position of the first message that is built
---@field lines integer Lines before the separator of that message: they are not built

---@param messages KcrewMessage[]
---@return string? id Message whose options can be picked: the last answer that is not pending
function M.active_id(messages)
	for position = #messages, 1, -1 do
		if messages[position].role == "assistant" and not messages[position].pending then
			return messages[position].id
		end
	end
	return nil
end

---@param messages KcrewMessage[]
---@param opts KcrewRenderOpts
---@param tail KcrewTail? Builds only the messages from `tail.from`; the lines it returns start after `tail.lines`
---@return KcrewRendered
function M.build(messages, opts, tail)
	local now = opts.now or os.time()
	local builder = {
		lines = {},
		marks = {},
		markdown = {},
		options = {},
		pads = {},
		bubble = opts.bubble,
		width = opts.width or UNKNOWN_WIDTH,
	}
	local index, unknown = {}, 0
	local active = opts.active_id
	if active == nil then
		active = M.active_id(messages)
	end
	builder.active_id = active or nil
	if tail then
		for position = 1, tail.lines do
			builder.lines[position] = ""
		end
	end
	if opts.hidden and opts.hidden > 0 and not tail then
		local text = opts.can_load and "%d older messages hidden · <CR> load more · go open in the app"
			or "%d older messages hidden · go open in the app"
		push(builder, "  " .. string.format(text, opts.hidden), "KcrewNotice")
		table.insert(index, { id = "older-hidden", role = "notice", first = 1, last = 1, hint = true })
		if #messages > 0 then
			push(builder, "")
		end
	end
	for position = tail and tail.from or 1, #messages do
		local message = messages[position]
		if position > 1 and not (message.role == "tool" and messages[position - 1].role == "tool") then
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
		lines = tail and table.move(builder.lines, tail.lines + 1, #builder.lines, 1, {}) or builder.lines,
		marks = builder.marks,
		index = index,
		unknown = unknown,
		markdown = builder.markdown,
		options = builder.options,
		pads = builder.pads,
	}
end

---@param list table[]
---@param limit integer
---@param key string
---@return integer Items at the start of `list` whose `key` is at most `limit`: what comes after them belongs to the tail
local function head_count(list, limit, key)
	local count = #list
	while count > 0 and list[count][key] > limit do
		count = count - 1
	end
	return count
end

---@class KcrewTailInfo
---@field first integer 1-based first line that is built again
---@field spans integer
---@field marks integer
---@field pads integer

---Builds again the messages from position `from` on and keeps what was built for the ones before. The result
---is the same as `build` when those messages, and what the lines before them depend on, did not change.
---@param prev KcrewRendered
---@param messages KcrewMessage[]
---@param opts KcrewRenderOpts
---@param from integer Position of the first message that changed (2 or more)
---@return KcrewRendered? rendered Nil when `prev` does not tell where the message `from - 1` ends
---@return KcrewTailInfo? info
function M.build_tail(prev, messages, opts, from)
	local shift = (prev.index[1] and prev.index[1].hint) and 1 or 0
	local before = prev.index[from - 1 + shift]
	if from < 2 or not before or before.id ~= messages[from - 1].id then
		return nil, nil
	end
	local last = before.last
	local built = M.build(messages, opts, { from = from, lines = last })
	local info = {
		first = last + 1,
		spans = from - 1 + shift,
		marks = head_count(prev.marks, last, "lnum"),
		pads = head_count(prev.pads, last, "lnum"),
	}
	local lines = table.move(prev.lines, 1, last, 1, {})
	table.move(built.lines, 1, #built.lines, last + 1, lines)
	local unknown = built.unknown
	for position = 1, from - 1 do
		if messages[position].role == "unknown" then
			unknown = unknown + 1
		end
	end
	local function joined(head, tail_items)
		return table.move(tail_items, 1, #tail_items, #head + 1, head)
	end
	return {
		lines = lines,
		marks = joined(table.move(prev.marks, 1, info.marks, 1, {}), built.marks),
		index = joined(table.move(prev.index, 1, info.spans, 1, {}), built.index),
		unknown = unknown,
		markdown = joined(table.move(prev.markdown, 1, head_count(prev.markdown, last, "first"), 1, {}), built.markdown),
		options = joined(table.move(prev.options, 1, head_count(prev.options, last, "first"), 1, {}), built.options),
		pads = joined(table.move(prev.pads, 1, info.pads, 1, {}), built.pads),
	},
		info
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
