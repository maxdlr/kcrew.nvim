local M = {}

local MARKS = vim.api.nvim_create_namespace("kcrew_chat")
local RULES = vim.api.nvim_create_namespace("kcrew_chat_rule")

---Wider than any window: a virtual line is cut at the right edge, never wrapped.
local RULE = string.rep("─", 400)
local LOADING = vim.api.nvim_create_namespace("kcrew_chat_loading")

---Longest time one slice of work keeps the main thread.
M.SLICE_MS = 3

---Marks under this number are painted at once: slicing them would cost more than it saves.
M.EAGER = 120

---Lines around the visible ones that are painted with them.
local MARGIN = 20

---@type table<string, string> Highlight of the gutter mark by role
local SIGN_GROUPS = {
	user = "KcrewUser",
	assistant = "KcrewBot",
	tool = "KcrewTool",
}

---@return number Milliseconds on the monotonic clock
local function now()
	return vim.uv.hrtime() / 1e6
end

---@param buf integer
---@param mark KcrewMark
local function put_mark(buf, mark)
	vim.api.nvim_buf_set_extmark(buf, MARKS, mark.lnum - 1, mark.col, {
		end_row = mark.end_lnum and (mark.end_lnum - 1) or nil,
		end_col = mark.end_col,
		hl_group = mark.group,
		hl_eol = mark.hl_eol,
		priority = mark.priority,
		strict = mark.end_lnum == nil,
	})
end

---@param buf integer
---@param rule KcrewRuleLine
local function put_rule(buf, rule)
	vim.api.nvim_buf_set_extmark(buf, RULES, rule.lnum - 1, 0, {
		virt_lines = { { { rule.text or RULE, rule.group or "KcrewUserBorder" } } },
		virt_lines_above = rule.above,
	})
end

---@param buf integer
---@param span KcrewSpan
local function put_sign(buf, span)
	vim.api.nvim_buf_set_extmark(buf, MARKS, span.first - 1, 0, {
		sign_text = "▎",
		sign_hl_group = SIGN_GROUPS[span.role] or "KcrewNotice",
	})
end

---@class KcrewPaintKind
---@field items table[]
---@field first integer Items before this one are painted
---@field line string Field of an item that holds its line
---@field put fun(buf: integer, item: table)
---@field seen table<integer, boolean>? Items painted with what was in view
---@field cursor integer? Next item the slices paint

---@param rendered KcrewRendered
---@param from { marks: integer, rules: integer, spans: integer }
---@return KcrewPaintKind[]
local function kinds_of(rendered, from)
	local kinds = {
		{ items = rendered.marks, first = from.marks, line = "lnum", put = put_mark },
		{ items = rendered.rules, first = from.rules, line = "lnum", put = put_rule },
	}
	if require("kcrew.config").get().chat.signs then
		table.insert(kinds, { items = rendered.index, first = from.spans, line = "first", put = put_sign })
	end
	return kinds
end

---Paints the marks, the rules and the gutter signs of the lines that were just written, all at once.
---@param buf integer
---@param rendered KcrewRendered
---@param from { marks: integer, rules: integer, spans: integer } What is already painted
function M.paint(buf, rendered, from)
	for _, kind in ipairs(kinds_of(rendered, from)) do
		for position = kind.first + 1, #kind.items do
			kind.put(buf, kind.items[position])
		end
	end
end

---@param rendered KcrewRendered
---@param from { marks: integer, rules: integer, spans: integer }
---@return integer Number of marks and rules still to paint
function M.count(rendered, from)
	return math.max(#rendered.marks - from.marks, 0) + math.max(#rendered.rules - from.rules, 0)
end

---@param buf integer
---@return integer first 1-based first line of the widest visible region of the chat
---@return integer last
function M.visible(buf)
	local first, last
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		local info = vim.fn.getwininfo(win)[1]
		if info then
			first = math.min(first or info.topline, info.topline)
			last = math.max(last or info.botline, info.botline)
		end
	end
	return math.max((first or 1) - MARGIN, 1), (last or 1) + MARGIN
end

---Paints what is in view at once and the rest in slices of `SLICE_MS`, so no step holds the main thread.
---@param view table
---@param buf integer
---@param rendered KcrewRendered
---@param from { marks: integer, rules: integer, spans: integer }
---@param on_done fun()
function M.start(view, buf, rendered, from, on_done)
	M.flush(view)
	local low, high = M.visible(buf)
	local kinds = kinds_of(rendered, from)
	for _, kind in ipairs(kinds) do
		kind.seen = {}
		kind.cursor = kind.first + 1
		for position = kind.first + 1, #kind.items do
			local line = kind.items[position][kind.line]
			if line >= low and line <= high then
				kind.put(buf, kind.items[position])
				kind.seen[position] = true
			end
		end
	end
	local job = { kinds = kinds, current = 1, buf = buf, on_done = on_done }
	view.paint_job = job
	local function tick()
		if view.paint_job ~= job or not vim.api.nvim_buf_is_valid(buf) then
			return
		end
		if M.step(job, M.SLICE_MS) then
			view.paint_job = nil
			on_done()
		else
			vim.schedule(tick)
		end
	end
	vim.schedule(tick)
end

---@param job table
---@param budget number Milliseconds
---@return boolean finished
function M.step(job, budget)
	local deadline = now() + budget
	local count = 0
	while job.current <= #job.kinds do
		local kind = job.kinds[job.current]
		while kind.cursor <= #kind.items do
			local position = kind.cursor
			kind.cursor = position + 1
			if not kind.seen[position] then
				kind.put(job.buf, kind.items[position])
			end
			count = count + 1
			if count % 16 == 0 and now() > deadline then
				return false
			end
		end
		job.current = job.current + 1
	end
	return true
end

---Paints at once what a sliced paint still has to paint.
---@param view table
function M.flush(view)
	local job = view.paint_job
	if not job then
		return
	end
	view.paint_job = nil
	if vim.api.nvim_buf_is_valid(job.buf) then
		M.step(job, math.huge)
	end
	job.on_done()
end

---Shows `Loading…` on the first visible line of every window of the chat: drawn at once, cleared when the chat is ready.
---@param buf integer
function M.show_loading(buf)
	vim.api.nvim_buf_clear_namespace(buf, LOADING, 0, -1)
	local lines = vim.api.nvim_buf_line_count(buf)
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		local info = vim.fn.getwininfo(win)[1]
		local line = math.min(info and info.topline or 1, lines)
		vim.api.nvim_buf_set_extmark(buf, LOADING, line - 1, 0, {
			virt_text = { { " Loading… ", "KcrewNotice" } },
			virt_text_pos = "right_align",
		})
	end
end

---@param buf integer
function M.hide_loading(buf)
	if vim.api.nvim_buf_is_valid(buf) then
		vim.api.nvim_buf_clear_namespace(buf, LOADING, 0, -1)
	end
end

M.LOADING_NAMESPACE = LOADING

return M
