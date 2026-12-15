local bots = require("kcrew.core.bots")
local bus = require("kcrew.core.bus")
local chats = require("kcrew.core.chats")
local highlights = require("kcrew.ui.highlights")
local markdown = require("kcrew.ui.markdown")
local paint = require("kcrew.ui.chat.paint")
local notify = require("kcrew.notify").notify
local render = require("kcrew.ui.render")

local state = require("kcrew.ui.chat.state")
local window = require("kcrew.ui.chat.window")

local M = {}

---@type fun(buf: integer)
local render_smart

local views, buffers = state.views, state.buffers
local view_of, bot_name = state.view_of, state.bot_name

M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_chat")
M.HEADER_NAMESPACE = vim.api.nvim_create_namespace("kcrew_chat_header")
M.RULE_NAMESPACE = vim.api.nvim_create_namespace("kcrew_chat_rule")
M.SCHEME = "kcrew://bot/"
M.CONVERSATION_SCHEME = "kcrew://chat/"

---@type string?
M.last_slug = nil

---@class KcrewView
---@field slug string
---@field rendered KcrewRendered?
---@field loading_older boolean
---@field unseen boolean? New content arrived while the reader was not at the bottom
---@field layout_key string? Window width the last render was made for
---@field width_last integer? Last width seen, to tell a resize from a swing caused by the gutter
---@field width_before integer? The width seen before it
---@field width_lock integer? Width kept while the gutter swings: see `width_for`
---@field pending_key string? What the last render showed of the unconfirmed state (placeholder, pending messages)
---@field shown KcrewMessage[]? Messages the last render drew
---@field active_id string? Answer whose options were drawn as active
---@field render_key string? Options of the last render that change what every message looks like
---@field regions_key string? Markdown regions given to the parser
---@field dirty boolean? The chat changed while no window showed it: it is drawn when one does
---@field last_render number? Milliseconds (monotonic) when the last render ended
---@field render_scheduled boolean? A render is waiting for its frame
---@field stage table? The build of the whole chat, made in slices
---@field paint_job table? The paint of what is out of view, made in slices
---@field touched boolean? The chat changed while a sliced draw was running: it is drawn again after it

---@param slug string
---@return string
function M.uri(slug)
	return (chats.get(slug).conversation and M.CONVERSATION_SCHEME or M.SCHEME) .. slug
end

---@param name string
---@return string? id Slug of a bot, or slot key of a conversation
---@return boolean conversation
function M.parse(name)
	local slug = name:match("^kcrew://bot/([^/]+)$")
	if slug then
		return slug, false
	end
	return name:match("^kcrew://chat/([^/]+)$"), true
end

---@param slug string
---@return KcrewIdentity
function M.identity_of(slug)
	return { kind = chats.get(slug).conversation and "chat" or "bot", key = slug }
end

---@param buf integer
---@return KcrewIdentity? The chat a buffer shows
function M.identity(buf)
	local view = views[buf]
	return view and M.identity_of(view.slug) or nil
end

---@param slug string
---@return string Name shown for a bot or a conversation
function M.title(slug)
	return bot_name(slug)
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
---@param view KcrewView
local function paint_header(buf, view)
	local chat = chats.get(view.slug)
	local state = chats.busy(view.slug) and "busy" or "idle"
	for _, bot in ipairs(bots.list()) do
		if bot.slug == view.slug and bot.state ~= "idle" then
			state = bot.state
		end
	end
	local summary = string.format("  %s  %d messages", state, chat.total)
	if chat.receipt then
		summary = summary .. " · " .. chat.receipt
	end
	if chat.activity and chat.running then
		summary = summary .. " · " .. chat.activity
	end
	if view.unseen then
		summary = summary .. " · ↓ new messages"
	end
	vim.api.nvim_buf_clear_namespace(buf, M.HEADER_NAMESPACE, 0, -1)
	vim.api.nvim_buf_set_extmark(buf, M.HEADER_NAMESPACE, 0, 0, {
		virt_lines_above = true,
		virt_lines = { { { bot_name(view.slug), "KcrewHeader" }, { summary, "KcrewBotDim" } } },
	})
end

---@param win integer
---@param view KcrewView
---@return table
local function capture(win, view)
	local rendered = view.rendered
	if not rendered then
		return { bottom = true }
	end
	local info = vim.api.nvim_win_call(win, function()
		return { cursor = vim.fn.line("."), top = vim.fn.line("w0"), last = vim.fn.line("$") }
	end)
	if info.cursor >= info.last then
		return { bottom = true }
	end
	local function anchor(lnum)
		local span = render.span_at(rendered.index, lnum)
		return span and { id = span.id, offset = lnum - span.first } or nil
	end
	return { cursor = anchor(info.cursor), top = anchor(info.top) }
end

---@param rendered KcrewRendered
---@param anchor { id: string, offset: integer }?
---@return integer?
local function locate(rendered, anchor)
	if not anchor then
		return nil
	end
	for _, span in ipairs(rendered.index) do
		if span.id == anchor.id then
			return math.min(span.first + anchor.offset, span.last)
		end
	end
	return nil
end

---@param win integer
---@param view KcrewView
---@param anchor table
local function restore(win, view, anchor)
	local rendered = view.rendered
	if not rendered then
		return
	end
	if anchor.bottom then
		pcall(vim.api.nvim_win_set_cursor, win, { math.max(#rendered.lines, 1), 0 })
		return
	end
	local lnum, top = locate(rendered, anchor.cursor), locate(rendered, anchor.top)
	if lnum then
		vim.api.nvim_win_call(win, function()
			vim.fn.winrestview({ lnum = lnum, topline = top or lnum, col = 0 })
		end)
	end
end

---Columns left of the text. Neovim updates the width of a 'statuscolumn' (snacks') only when it draws the window,
---so a window that just got the chat may report it too narrow: it is computed here, for the last line, widest.
---@param win integer
---@return integer
local function gutter(win)
	local info = vim.fn.getwininfo(win)[1]
	local textoff = info and info.textoff or 6
	local statuscolumn = vim.wo[win].statuscolumn
	if statuscolumn == "" then
		return textoff
	end
	local last = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
	local ok, result = pcall(vim.api.nvim_eval_statusline, statuscolumn, { winid = win, use_statuscol_lnum = last })
	return ok and math.max(textoff, result.width) or textoff
end

---@param buf integer
---@return integer? Columns of text of the narrowest window that shows the chat (gutter excluded), in any tab: the
---tables and the pills fit in every one of them. A plain window behind a floating one that shows the chat (zen)
---is not seen, so it does not count.
local function chat_width(buf)
	local wins = vim.fn.win_findbuf(buf)
	---@type table<integer, boolean> Tabs where a floating window (a zen or zoom window) shows the chat
	local zoomed = {}
	for _, win in ipairs(wins) do
		if vim.api.nvim_win_get_config(win).relative ~= "" then
			zoomed[vim.api.nvim_win_get_tabpage(win)] = true
		end
	end
	local width
	for _, win in ipairs(wins) do
		local behind = zoomed[vim.api.nvim_win_get_tabpage(win)] and vim.api.nvim_win_get_config(win).relative == ""
		if not behind then
			width = math.min(width or math.huge, vim.api.nvim_win_get_width(win) - gutter(win))
		end
	end
	return width and math.max(width, 20) or nil
end

---@param width integer?
---@return string
local function layout_key(width)
	return tostring(width or "-")
end

---Draws the chat again when its window changed width: the pills of the options wrap to it.
---@param buf integer
function M.relayout(buf)
	local view = view_of(buf)
	if not view or not view.rendered or not vim.api.nvim_buf_is_valid(buf) or #vim.fn.win_findbuf(buf) == 0 then
		return
	end
	if view.dirty or view.layout_key ~= layout_key(M.width_for(buf, view)) then
		render_smart(buf)
	end
end

---Gap, in columns, within which a width that comes back is the same layout.
local WIDTH_SLACK = 2

---The width a chat is drawn for. The gutter can depend on what is drawn (the number column grows with the line
---count, a 'statuscolumn' with the relative numbers), and what is drawn on the width: a table that wraps at the
---edge adds lines, so the width can swing between two values at each draw and the chat flickers. When the width
---comes back to the one of two draws ago, the narrower of the two is kept until a real resize (past the slack).
---@param buf integer
---@param view KcrewView
---@return integer?
function M.width_for(buf, view)
	local width = chat_width(buf)
	if not width then
		return nil
	end
	local lock = view.width_lock
	if lock then
		if math.abs(width - lock) <= WIDTH_SLACK then
			return lock
		end
		view.width_lock = nil
	end
	local last, before = view.width_last, view.width_before
	if last and before and width == before and width ~= last and math.abs(width - last) <= WIDTH_SLACK then
		view.width_lock = math.min(width, last)
		return view.width_lock
	end
	if width ~= last then
		view.width_before, view.width_last = last, width
	end
	return width
end

---@param buf integer
---@param old string[] Lines of the buffer
---@param new string[] Lines to show
---@param from integer 1-based first line that may differ
local function write_from(buf, old, new, from)
	if vim.api.nvim_buf_line_count(buf) ~= #old then
		return write(buf, new)
	end
	local first, old_last, new_last = from, #old, #new
	while first <= old_last and first <= new_last and old[first] == new[first] do
		first = first + 1
	end
	while old_last >= first and new_last >= first and old[old_last] == new[new_last] do
		old_last, new_last = old_last - 1, new_last - 1
	end
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, first - 1, old_last, false, table.move(new, first, new_last, 1, {}))
	vim.bo[buf].modifiable = false
	vim.bo[buf].modified = false
end

---Gives the parser the regions of the answers, unless they are the ones it already has.
---@param view KcrewView
---@param buf integer
---@param rendered KcrewRendered
---@param around { [1]: integer, [2]: integer }? Only the answers that touch these lines: the rest follows later
local function scope(view, buf, rendered, around)
	local parts, regions = {}, {}
	for _, range in ipairs(rendered.markdown) do
		if not around or (range.last >= around[1] and range.first <= around[2]) then
			table.insert(parts, range.first .. "-" .. range.last)
			table.insert(regions, range)
		end
	end
	local key = (around and "v:" or "") .. table.concat(parts, ",")
	if key ~= view.regions_key then
		view.regions_key = key
		markdown.scope(buf, regions)
	end
end

---@param list KcrewMessage[]
---@param id string?
---@return integer? Position of the message, from the end
local function position_of(list, id)
	for position = #list, 1, -1 do
		if list[position].id == id then
			return position
		end
	end
	return nil
end

---@param view KcrewView
---@param list KcrewMessage[]
---@param active string? Answer whose options are active now
---@return integer? from Position of the first message that is not the one drawn before, when what comes before it can be kept
local function first_changed(view, list, active)
	local shown = view.shown
	if not shown then
		return nil
	end
	local from = 1
	while from <= #shown and from <= #list and shown[from] == list[from] do
		if list[from].role == "card" then
			return nil
		end
		from = from + 1
	end
	if from < 2 then
		return nil
	end
	if view.active_id ~= active then
		for _, id in ipairs({ view.active_id or false, active or false }) do
			local position = id and position_of(list, id) or nil
			if position and position < from then
				from = position
			end
		end
		if from < 2 then
			return nil
		end
	end
	return from
end

---@class KcrewPlan
---@field chat KcrewChat
---@field list KcrewMessage[]
---@field opts KcrewRenderOpts
---@field key string Options of the render that change what every message looks like
---@field active string? Answer whose options are active

---@param buf integer
---@param view KcrewView
---@return KcrewPlan
local function plan(buf, view)
	local chat = chats.get(view.slug)
	local list = chats.display(chat)
	local opts = {
		bot_name = bot_name(view.slug),
		bot_group = highlights.for_bot(view.slug),
		now = os.time(),
		approval = chat.approval,
		question = chat.question,
		cards = require("kcrew.core.cards").all(),
		hidden = chats.hidden(chat),
		can_load = chats.can_load_more(chat),
		placeholder = chats.wants_placeholder(chat),
		markdown = require("kcrew.config").get().chat.markdown,
		table_row_lines = require("kcrew.config").get().chat.table_row_lines,
		width = M.width_for(buf, view),
	}
	local key = table.concat({
		opts.bot_name,
		opts.hidden,
		tostring(opts.can_load),
		tostring(opts.markdown),
		tostring(opts.table_row_lines),
		layout_key(opts.width),
	}, "|")
	return { chat = chat, list = list, opts = opts, key = key, active = render.active_id(list) }
end

---@param view KcrewView
---@param p KcrewPlan
---@return KcrewRendered rendered
---@return KcrewTailInfo? tail
local function build_for(view, p)
	local previous = view.rendered
	local rendered, tail
	if previous and view.render_key == p.key then
		local from = first_changed(view, p.list, p.active)
		if from then
			rendered, tail = render.build_tail(previous, p.list, p.opts, from)
		end
	end
	return rendered or render.build(p.list, p.opts), tail
end

---What a sliced draw does when the last slice is done: the parser gets every answer, and what arrived meanwhile is drawn.
---@param buf integer
---@param view KcrewView
local function painted(buf, view)
	paint.hide_loading(buf)
	if view_of(buf) ~= view then
		return
	end
	if view.rendered and require("kcrew.config").get().chat.markdown then
		scope(view, buf, view.rendered)
	end
	if view.touched then
		view.touched = false
		render_smart(buf)
	end
end

---Stops what a draw left to do (the slices of a build or of a paint): a draw that starts now makes it useless.
---@param buf integer
---@param view KcrewView
local function settle(buf, view)
	view.stage = nil
	paint.flush(view)
	paint.hide_loading(buf)
end

---Writes a build to the buffer and paints it.
---@param buf integer
---@param view KcrewView
---@param p KcrewPlan
---@param rendered KcrewRendered
---@param tail KcrewTailInfo?
---@param sliced boolean Whether what is out of view may be painted in later slices
local function commit(buf, view, p, rendered, tail, sliced)
	local previous = view.rendered
	if #rendered.lines == 0 then
		rendered.lines = { "No messages yet." }
		tail = nil
	end
	local anchors = {}
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		anchors[win] = capture(win, view)
	end
	local previous_lines = previous and #previous.lines or 0
	for _, anchor in pairs(anchors) do
		if not anchor.bottom and #rendered.lines > previous_lines then
			view.unseen = true
		end
	end
	view.rendered = rendered
	view.shown = vim.list_slice(p.list)
	view.active_id = p.active
	view.render_key = p.key
	view.dirty = false
	view.layout_key = layout_key(p.opts.width)
	view.pending_key = tostring(chats.wants_placeholder(p.chat)) .. "|" .. #chats.pending_messages(p.chat)
	local from = { marks = 0, rules = 0, spans = 0 }
	if tail and previous then
		from = { marks = tail.marks, rules = tail.rules, spans = tail.spans }
		write_from(buf, previous.lines, rendered.lines, tail.first)
		vim.api.nvim_buf_clear_namespace(buf, M.NAMESPACE, tail.first - 1, -1)
		vim.api.nvim_buf_clear_namespace(buf, M.RULE_NAMESPACE, tail.first - 1, -1)
	else
		write(buf, rendered.lines)
		view.regions_key = nil
		vim.api.nvim_buf_clear_namespace(buf, M.NAMESPACE, 0, -1)
		vim.api.nvim_buf_clear_namespace(buf, M.RULE_NAMESPACE, 0, -1)
	end
	local markdown_on = require("kcrew.config").get().chat.markdown
	local heavy = sliced and paint.count(rendered, from) > paint.EAGER
	if not heavy then
		if markdown_on then
			scope(view, buf, rendered)
		end
		paint.paint(buf, rendered, from)
	end
	paint_header(buf, view)
	for win, anchor in pairs(anchors) do
		if vim.api.nvim_win_is_valid(win) then
			restore(win, view, anchor)
			vim.api.nvim_win_call(win, function()
				if vim.fn.line("w0") == 1 then
					vim.fn.winrestview({ topfill = 1 })
				end
			end)
		end
	end
	if heavy then
		if markdown_on then
			scope(view, buf, rendered, { paint.visible(buf) })
		end
		paint.start(view, buf, rendered, from, function()
			painted(buf, view)
		end)
	else
		paint.hide_loading(buf)
	end
	require("kcrew.ui.input.float").pad(buf)
	view.last_render = vim.uv.hrtime() / 1e6
end

---Draws the chat now, whatever it costs. Kept for what needs the result at once; what runs while the reader moves
---goes through `render_smart`.
---@param buf integer
function M.render(buf)
	local view = view_of(buf)
	if not view or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	settle(buf, view)
	local p = plan(buf, view)
	local rendered, tail = build_for(view, p)
	commit(buf, view, p, rendered, tail, false)
end

---Builds a whole chat in slices of a few milliseconds, then draws it. The chat shows what it showed before, and
---`Loading…`, until the build is done.
---@param buf integer
---@param view KcrewView
---@param p KcrewPlan
local function stage(buf, view, p)
	local job = {}
	view.stage = job
	view.touched = false
	paint.show_loading(buf)
	local total = #p.list
	local prefix_opts = setmetatable(
		{ placeholder = false, approval = false, question = false, active_id = p.active or false },
		{ __index = p.opts }
	)
	local built, count, step = nil, 0, 8
	local function slice()
		if view.stage ~= job or not vim.api.nvim_buf_is_valid(buf) then
			return
		end
		local started = vim.uv.hrtime() / 1e6
		local upto = math.min(count + step, total)
		local rendered, tail
		if upto >= total then
			if built then
				rendered, tail = render.build_tail(built, p.list, p.opts, count + 1)
			end
			rendered = rendered or render.build(p.list, p.opts)
			view.stage = nil
			commit(buf, view, p, rendered, nil, true)
			if view.touched and not view.paint_job then
				view.touched = false
				render_smart(buf)
			end
			return
		end
		local prefix = table.move(p.list, 1, upto, 1, {})
		if built then
			built = render.build_tail(built, prefix, prefix_opts, count + 1) or render.build(prefix, prefix_opts)
		else
			built = render.build(prefix, prefix_opts)
		end
		count = upto
		local spent = math.max(vim.uv.hrtime() / 1e6 - started, 0.1)
		step = math.max(2, math.min(200, math.floor(step * paint.SLICE_MS / spent)))
		vim.schedule(slice)
	end
	vim.schedule(slice)
end

---Draws the chat without holding the main thread: what changed at the end is drawn at once, a whole chat is built in
---slices behind a `Loading…`, and what is out of view is painted last.
---@param buf integer
render_smart = function(buf)
	local view = view_of(buf)
	if not view or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	if view.stage or view.paint_job then
		view.touched = true
		return
	end
	local p = plan(buf, view)
	if view.rendered and view.render_key == p.key then
		local from = first_changed(view, p.list, p.active)
		local rendered, tail
		if from then
			rendered, tail = render.build_tail(view.rendered, p.list, p.opts, from)
		end
		if rendered then
			return commit(buf, view, p, rendered, tail, true)
		end
	end
	if #p.list < M.ASYNC_MESSAGES then
		return M.render(buf)
	end
	stage(buf, view, p)
end

---Chats of at least this many messages are built in slices when they are drawn again from scratch.
M.ASYNC_MESSAGES = 40

---Longest wait between two draws of a chat: the updates that arrive meanwhile are drawn once.
M.FRAME_MS = 16

---Draws the chat at once, unless it was drawn less than a frame ago (the draw is then done once, when the frame
---ends) or no window shows it (it is drawn when one does).
---@param buf integer
local function request_render(buf)
	local view = view_of(buf)
	if not view or not vim.api.nvim_buf_is_valid(buf) or view.render_scheduled then
		return
	end
	if view.rendered and #vim.fn.win_findbuf(buf) == 0 then
		view.dirty = true
		return
	end
	local wait = view.last_render and (M.FRAME_MS - (vim.uv.hrtime() / 1e6 - view.last_render)) or 0
	if wait <= 0 then
		return render_smart(buf)
	end
	view.render_scheduled = true
	vim.defer_fn(function()
		view.render_scheduled = false
		if view_of(buf) == view and vim.api.nvim_buf_is_valid(buf) then
			request_render(buf)
		end
	end, math.ceil(wait))
end

---@param buf integer
---@param message string
local function paint_message(buf, message)
	local view = view_of(buf)
	if view then
		view.rendered, view.shown, view.render_key, view.regions_key = nil, nil, nil, nil
	end
	write(buf, { message })
	vim.api.nvim_buf_clear_namespace(buf, M.NAMESPACE, 0, -1)
	vim.api.nvim_buf_clear_namespace(buf, M.HEADER_NAMESPACE, 0, -1)
end

---@param cb fun()
local function with_roster(cb)
	if #bots.list() > 0 then
		return cb()
	end
	bots.refresh(function()
		cb()
	end)
end

---@param chat KcrewChat
---@return boolean
local function has_cards(chat)
	for _, message in ipairs(chat.messages) do
		if message.role == "card" and message.card then
			return true
		end
	end
	return false
end

---@param buf integer
function M.reload(buf)
	local view = view_of(buf)
	if not view then
		return
	end
	local chat = chats.get(view.slug)
	if not chat.loaded then
		paint_message(buf, "Loading…")
	end
	with_roster(function()
		chats.refresh(view.slug, function(_, message)
			require("kcrew.core.live").ensure()
			if not vim.api.nvim_buf_is_valid(buf) then
				return
			end
			if message then
				if not chat.loaded then
					return paint_message(buf, "Unable to load this chat: " .. message)
				end
				return notify("Chat", message, vim.log.levels.WARN)
			end
			if not view.rendered then
				render_smart(buf)
			end
			chats.sync_pending(view.slug)
			if has_cards(chat) then
				require("kcrew.core.cards").refresh()
			end
		end)
	end)
end

---@param buf integer
local function load_older(buf)
	local view = view_of(buf)
	if not view or view.loading_older or not chats.get(view.slug).has_more then
		return
	end
	view.loading_older = true
	chats.load_older(view.slug, function(_, message)
		view.loading_older = false
		if message then
			return notify("Chat", message, vim.log.levels.WARN)
		end
	end)
end

---Shows one more page of older messages, the cursor staying on the message it was on.
---@param buf integer
function M.load_more(buf)
	local view = view_of(buf)
	if not view or not view.rendered then
		return
	end
	local chat = chats.get(view.slug)
	if not chats.can_load_more(chat) then
		return notify(
			"Chat",
			string.format("The last %d messages are shown: read the rest in the app with go.", #chat.messages),
			vim.log.levels.INFO
		)
	end
	local first, second = view.rendered.index[1], view.rendered.index[2]
	if first and first.hint and second and vim.api.nvim_get_current_buf() == buf and vim.fn.line(".") <= first.last then
		vim.api.nvim_win_set_cursor(0, { second.first, 0 })
	end
	load_older(buf)
end

---@param buf integer
---@param slug string
function M.attach(buf, slug)
	if views[buf] then
		return
	end
	views[buf] = { slug = slug, loading_older = false }
	buffers[slug] = buf
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].modifiable = false
	vim.bo[buf].filetype = "kcrew"
	pcall(vim.treesitter.language.register, "markdown", "kcrew")
	pcall(vim.treesitter.start, buf, "markdown")
	require("kcrew.ui.chat.keymaps").attach(buf)
	require("kcrew.core.live").ensure()
	require("kcrew.core.presence").start()
	require("kcrew.ui.activity").start()
	chats.follow(slug, function()
		return #vim.fn.win_findbuf(buf) > 0
	end)
	local unsubscribe = {
		bus.on("chat:updated", function(updated)
			if updated == slug and vim.api.nvim_buf_is_valid(buf) then
				request_render(buf)
				if M.reading() == buf then
					chats.mark_read(slug)
				end
			end
		end),
		bus.on("chat:receipt", function(updated)
			local view = view_of(buf)
			if updated == slug and view and view.rendered and vim.api.nvim_buf_is_valid(buf) then
				paint_header(buf, view)
				local chat = chats.get(slug)
				local key = tostring(chats.wants_placeholder(chat)) .. "|" .. #chats.pending_messages(chat)
				if key ~= view.pending_key then
					request_render(buf)
				end
			end
		end),
		bus.on("cards:updated", function()
			local view = view_of(buf)
			if view and view.rendered and vim.api.nvim_buf_is_valid(buf) and has_cards(chats.get(slug)) then
				request_render(buf)
			end
		end),
		bus.on("session:title", function(key)
			local view = view_of(buf)
			if key == slug and view and view.rendered and vim.api.nvim_buf_is_valid(buf) then
				paint_header(buf, view)
			end
		end),
		bus.on("session:closed", function(key)
			if key == slug then
				vim.schedule(function()
					require("kcrew.ui.chat.window").close(slug)
				end)
			end
		end),
		bus.on("chat:error", function(failed, message)
			if failed == slug then
				notify("Chat", "Updates paused: " .. message .. " Press R to retry.", vim.log.levels.WARN)
			end
		end),
	}
	local group = vim.api.nvim_create_augroup("kcrew_chat_" .. buf, { clear = true })
	vim.api.nvim_create_autocmd("BufWinEnter", {
		group = group,
		buffer = buf,
		callback = function()
			window.apply(vim.api.nvim_get_current_win())
			M.relayout(buf)
			vim.defer_fn(function()
				M.relayout(buf)
			end, 100)
		end,
	})
	vim.api.nvim_create_autocmd("BufEnter", {
		group = group,
		buffer = buf,
		callback = function()
			if vim.api.nvim_get_mode().mode:sub(1, 1) == "i" and not require("kcrew.ui.focus").is_restoring() then
				vim.cmd.stopinsert()
			end
			if #vim.api.nvim_buf_get_keymap(buf, "n") == 0 then
				require("kcrew.log").warn("chat", "the keys of " .. slug .. " were missing: set again")
				require("kcrew.ui.chat.keymaps").attach(buf)
			end
			if view_of(buf) and view_of(buf).rendered then
				M.reload(buf)
				chats.mark_read(slug)
			end
		end,
	})
	vim.api.nvim_create_autocmd("CursorMoved", {
		group = group,
		buffer = buf,
		callback = function()
			local view = view_of(buf)
			local first = view and view.rendered and view.rendered.index[1]
			if vim.fn.line(".") <= (first and first.hint and 4 or 2) then
				load_older(buf)
			end
			if view and view.unseen and vim.fn.line(".") >= vim.fn.line("$") then
				view.unseen = false
				paint_header(buf, view)
			end
			require("kcrew.ui.input.float").keep_visible(vim.api.nvim_get_current_win())
		end,
	})
	vim.api.nvim_create_autocmd("WinScrolled", {
		group = group,
		callback = function(args)
			local win = tonumber(args.match)
			if not win or not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then
				return
			end
			vim.api.nvim_win_call(win, function()
				local view = vim.fn.winsaveview()
				if view.topline == 1 and view.topfill == 0 then
					vim.fn.winrestview({ topfill = 1 })
				end
			end)
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		group = group,
		buffer = buf,
		callback = function()
			for _, off in ipairs(unsubscribe) do
				off()
			end
			views[buf] = nil
			if buffers[slug] == buf then
				buffers[slug] = nil
			end
			require("kcrew.ui.input").release(slug)
		end,
	})
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		window.apply(win)
	end
end

---@param slug string
---@return integer
local function buffer_for(slug)
	local existing = buffers[slug]
	if existing and vim.api.nvim_buf_is_valid(existing) then
		return existing
	end
	local buf = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(buf, M.uri(slug))
	M.attach(buf, slug)
	return buf
end

---@param buf integer
---@param name string Buffer name opened by `:edit` or a session restore
function M.attach_uri(buf, name)
	local slug, conversation = M.parse(name)
	if not slug then
		return
	end
	highlights.setup()
	if conversation then
		chats.open_conversation(slug)
	end
	M.attach(buf, slug)
	M.reload(buf)
end

---@param fn fun(slug: string, win: integer)
function M.each_window(fn)
	for buf, view in pairs(views) do
		if vim.api.nvim_buf_is_valid(buf) then
			for _, win in ipairs(vim.fn.win_findbuf(buf)) do
				fn(view.slug, win)
			end
		end
	end
end

---@return integer? buf The chat you are reading: the one of the current window, or the one whose message box or
---bar of waiting bots has the focus. A chat shown while you are in another window is not being read.
function M.reading()
	local current = vim.api.nvim_get_current_win()
	local box = require("kcrew.ui.input.bar").box_of(current) or current
	local chat_win = vim.w[box].kcrew_chat_win
	local win = (chat_win and vim.api.nvim_win_is_valid(chat_win)) and chat_win or current
	local buf = vim.api.nvim_win_get_buf(win)
	return view_of(buf) and buf or nil
end

---Moves every window that shows the chat to its last line, as a conversation does when you speak.
---@param slug string
function M.scroll_to_bottom(slug)
	local buf = buffers[slug]
	if not buf or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local last = vim.api.nvim_buf_line_count(buf)
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		pcall(vim.api.nvim_win_set_cursor, win, { last, 0 })
		require("kcrew.ui.input.float").keep_visible(win)
	end
end

---@param slug string
---@return KcrewRendered? What the chat of that bot or conversation shows now
function M.rendered(slug)
	local buf = buffers[slug]
	local view = buf and view_of(buf)
	return view and view.rendered or nil
end

---@return string? Slug of the chat shown in the current buffer
function M.current_slug()
	local view = view_of(vim.api.nvim_get_current_buf())
	return view and view.slug or nil
end

---@param slug string
---@return integer? Window of the current tab that shows the chat
function M.window_for(slug)
	local buf = buffers[slug]
	if not buf or not vim.api.nvim_buf_is_valid(buf) then
		return nil
	end
	local current = vim.api.nvim_get_current_win()
	local linked = vim.w[current].kcrew_chat_win
	if linked and vim.api.nvim_win_is_valid(linked) and vim.api.nvim_win_get_buf(linked) == buf then
		return linked
	end
	if vim.api.nvim_win_get_buf(current) == buf then
		return current
	end
	for _, win in ipairs(vim.fn.win_findbuf(buf)) do
		if vim.api.nvim_win_get_tabpage(win) == vim.api.nvim_get_current_tabpage() then
			return win
		end
	end
end

---Opens the message menu of a chat, in the window that shows it.
---@param slug string
function M.open_menu(slug)
	local win = M.window_for(slug)
	if not win then
		return notify("Chat", "That chat is not shown beside its box.", vim.log.levels.WARN)
	end
	local origin = require("kcrew.ui.focus").capture()
	vim.api.nvim_set_current_win(win)
	require("kcrew.ui.chat.menu").open(vim.api.nvim_win_get_buf(win), origin)
end

---@param slug string
function M.stop(slug)
	require("kcrew.ui.chat.actions").stop(slug)
end

---@param kind "next"|"prev"|"attention"
---@param after fun(slug: string)? Called once the chat of that bot is open
---@param none fun()? Called when there is no such bot
function M.go(kind, after, none)
	local function pick()
		local from = M.current_slug() or M.last_slug
		local bot
		if kind == "attention" then
			bot = bots.next_waiting(from)
		else
			bot = bots.neighbor(from, kind == "next" and 1 or -1)
		end
		if not bot then
			local text = kind == "attention" and "No other bot is waiting for you." or "There is no other bot."
			if none then
				none()
			end
			return notify("Bots", text, vim.log.levels.INFO)
		end
		M.open(bot.slug)
		if after then
			after(bot.slug)
		end
	end
	if kind ~= "attention" and #bots.list() > 0 then
		return pick()
	end
	bots.refresh(function(_, message)
		if message and #bots.list() == 0 then
			return notify("Bots", message, vim.log.levels.WARN)
		end
		pick()
	end)
end

---@param buf integer
---@return integer? A window of the current tab that already shows the chat, the current one first
local function shown_in_tab(buf)
	local current = vim.api.nvim_get_current_win()
	if vim.api.nvim_win_get_buf(current) == buf then
		return current
	end
	for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
		if vim.api.nvim_win_get_buf(win) == buf then
			return win
		end
	end
end

---Opens a chat. When a window of the current tab already shows it, the cursor goes there and no other window
---changes; else the main window (or a new split, with `split`) shows it.
---@param slug string
---@param opts { split: boolean? }?
function M.open(slug, opts)
	highlights.setup()
	local buf = buffer_for(slug)
	local shown = not (opts and opts.split) and shown_in_tab(buf)
	if shown then
		vim.api.nvim_set_current_win(shown)
	else
		vim.api.nvim_set_current_win(window.main())
		if opts and opts.split then
			vim.cmd.vsplit()
		end
		vim.api.nvim_win_set_buf(0, buf)
	end
	window.apply(vim.api.nvim_get_current_win())
	M.relayout(buf)
	M.last_slug = slug
	M.reload(buf)
	require("kcrew.ui.input").sync()
end

---@param key string Slot key of a conversation
---@param opts { split: boolean? }?
function M.open_conversation(key, opts)
	chats.open_conversation(key)
	M.open(key, opts)
end

---Scrolls to a message, loading older pages while it is not there yet.
---@param slug string
---@param message_id string
---@param cb fun(found: boolean)?
function M.reveal(slug, message_id, cb)
	local attempts = 0
	local function finish(found)
		if cb then
			cb(found)
		end
	end
	local function step()
		local buf = buffers[slug]
		local view = buf and view_of(buf)
		if not buf or not view or not view.rendered then
			return finish(false)
		end
		for _, span in ipairs(view.rendered.index) do
			if span.id == message_id then
				local win = vim.fn.bufwinid(buf)
				if win ~= -1 then
					pcall(vim.api.nvim_win_set_cursor, win, { span.first, 0 })
					vim.api.nvim_win_call(win, function()
						vim.cmd("normal! zz")
					end)
				end
				return finish(true)
			end
		end
		attempts = attempts + 1
		if attempts > 20 or not chats.get(slug).has_more then
			return finish(false)
		end
		chats.load_older(slug, function(_, message, added)
			if message or added == 0 then
				return finish(false)
			end
			vim.schedule(step)
		end)
	end
	step()
end

vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
	group = vim.api.nvim_create_augroup("kcrew_chat_layout", { clear = true }),
	callback = function()
		for buf in pairs(views) do
			M.relayout(buf)
		end
	end,
})

---The gutter of a window (a 'statuscolumn' such as snacks', the width of the numbers) can change when the window is
---drawn, with no resize event: the chats are fitted again when Neovim waits for a key. Cheap: a chat is drawn again
---only when the width it was drawn for is not the width of its windows any more.
vim.api.nvim_create_autocmd("SafeState", {
	group = vim.api.nvim_create_augroup("kcrew_chat_layout_idle", { clear = true }),
	callback = function()
		for buf in pairs(views) do
			M.relayout(buf)
		end
	end,
})

---Entering the message box or the bar of a chat is reading it, as entering the chat is (its BufEnter does that).
vim.api.nvim_create_autocmd("WinEnter", {
	group = vim.api.nvim_create_augroup("kcrew_chat_read", { clear = true }),
	callback = function()
		local buf = M.reading()
		local view = buf and buf ~= vim.api.nvim_get_current_buf() and view_of(buf)
		if view then
			chats.mark_read(view.slug)
		end
	end,
})

function M.reset()
	state.reset()
	M.last_slug = nil
end

return M
