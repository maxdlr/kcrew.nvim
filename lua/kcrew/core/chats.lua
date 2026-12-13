local app = require("kcrew.api.app")
local bots = require("kcrew.core.bots")
local bus = require("kcrew.core.bus")
local approvals = require("kcrew.api.approvals")
local chat_api = require("kcrew.api.chat")
local config = require("kcrew.config")
local members = require("kcrew.api.members")
local questions = require("kcrew.api.questions")
local connection = require("kcrew.core.connection")
local scheduler = require("kcrew.core.scheduler")

local M = {}

---@class KcrewChat
---@field slug string Identity of the chat: the slug of a bot, or the slot key of a conversation
---@field conversation boolean? A conversation of its own, not a bot's DM
---@field slot_key string?
---@field messages KcrewMessage[] Oldest first
---@field ids table<string, boolean>
---@field total integer
---@field has_more boolean Older messages exist beyond the oldest loaded one
---@field extra integer Messages shown beyond `chat.max_messages`, added one page at a time by "load more"
---@field trimmed boolean Messages were dropped from memory: `next_before` no longer follows the oldest one kept
---@field next_before integer Cursor for the next older page
---@field running boolean
---@field etag string? Validator of the newest page
---@field loaded boolean
---@field receipt string? What happened to the last message sent (shown in the header)
---@field sending boolean
---@field grace integer Reads still made after a send even if the bot looks idle
---@field failures integer Consecutive failed background reads
---@field visible (fun(): boolean)? Tells whether a window shows the chat
---@field stream { gen: string, seq: integer, parts: string[], last: number? }? Answer being streamed by the WebSocket
---@field activity string? What the bot says it is doing ("Thinking…")
---@field sent { text: string, at: integer, state: "sending"|"sent"|"queued" }[] Messages sent from here: they are told from those of other clients, and shown as pending until the gateway lists them
---@field foreign table<string, boolean> Identities of user messages sent from another client
---@field approval KcrewApproval? Tool call waiting for the user
---@field question KcrewQuestionCard? Question waiting for the user
---@field deciding boolean A decision is being sent
---@field tool { id: string, title: string }? Tool call running right now (from the live frames)
---@field turn_started number? Seconds (monotonic) when the current turn began, for the elapsed time

---@type table<string, KcrewChat>
local chats = {}

---@type fun(): boolean
local live_open = function()
	return false
end

local SENT_WINDOW_S = 120

local GRACE_READS = 3
local MAX_FAILURES = 3

---@type table<KcrewReceiptKind, string>
local RECEIPTS = { started = "sent", queued = "queued", steered = "injected", accepted = "sent" }

local MAX_FETCH = 500

---@return integer? cap Most messages a chat shows once "load more" was used; nil without a limit
function M.cap()
	local max = config.get().chat.max_messages
	if max == 0 then
		return nil
	end
	return math.max(max, math.min(MAX_FETCH, max * 5))
end

---@param chat KcrewChat
---@return integer? limit Messages the chat keeps (buffer and memory); nil without a limit
function M.limit(chat)
	local max = config.get().chat.max_messages
	if max == 0 then
		return nil
	end
	return math.min(max + chat.extra, M.cap())
end

---@param chat KcrewChat
---@return integer Messages asked of the gateway for the newest page
local function fetch_limit(chat)
	local limit = M.limit(chat)
	return limit and math.min(limit, MAX_FETCH) or config.get().history.page
end

---@param chat KcrewChat
---@return integer Messages older than the oldest one kept
function M.hidden(chat)
	if not chat.has_more then
		return 0
	end
	return math.max(chat.total - #chat.messages, 1)
end

---@param chat KcrewChat
---@return boolean Whether "load more" can still show older messages
function M.can_load_more(chat)
	local limit, cap = M.limit(chat), M.cap()
	return chat.has_more and (limit == nil or cap == nil or limit < cap)
end

---@param message KcrewMessage
---@return boolean A card that still waits for a decision: it stays in memory
local function pending_card(message)
	if message.role ~= "card" or not message.card then
		return false
	end
	local card = require("kcrew.core.cards").get(message.card.id)
	return card ~= nil and card.status == "pending"
end

---Drops the oldest messages beyond the limit. The streamed partial answer and the cards that wait for a
---decision stay; what the user sent and the gateway has not listed yet is not in `messages`.
---@param chat KcrewChat
function M.trim(chat)
	local limit = M.limit(chat)
	if not limit or #chat.messages <= limit then
		return
	end
	local drop = #chat.messages - limit
	local kept, dropped = {}, 0
	for _, message in ipairs(chat.messages) do
		if dropped < drop and not message.streaming and not pending_card(message) then
			dropped = dropped + 1
			chat.ids[message.id] = nil
		else
			table.insert(kept, message)
		end
	end
	if dropped > 0 then
		chat.messages = kept
		chat.trimmed = true
		chat.has_more = true
	end
end

---@param slug string
---@return KcrewChat
function M.get(slug)
	if not chats[slug] then
		chats[slug] = {
			slug = slug,
			messages = {},
			ids = {},
			total = 0,
			has_more = false,
			extra = 0,
			trimmed = false,
			next_before = 0,
			running = false,
			loaded = false,
			sending = false,
			grace = 0,
			failures = 0,
			sent = {},
			foreign = {},
			deciding = false,
		}
	end
	return chats[slug]
end

---@param key string Slot key of a conversation that is not a bot's DM
---@return KcrewChat
function M.open_conversation(key)
	local chat = M.get(key)
	chat.conversation = true
	chat.slot_key = key
	return chat
end

---@param chat KcrewChat
---@return boolean
local function active(chat)
	return (chat.running or chat.grace > 0) and chat.failures < MAX_FAILURES
end

---@param chat KcrewChat
---@param text string?
local function set_receipt(chat, text)
	if chat.receipt == text then
		return
	end
	chat.receipt = text
	bus.emit("chat:receipt", chat.slug)
end

---@param slug string
local function ensure_watch(slug)
	if scheduler.watching(slug) then
		return
	end
	local chat = M.get(slug)
	scheduler.register(slug, {
		fast_ms = config.get().chat.poll_ms,
		live = function()
			return live_open()
		end,
		active = function()
			return active(chat)
		end,
		visible = function()
			return chat.visible == nil or chat.visible()
		end,
		poll = function(done)
			M.refresh(slug, function(_, message)
				if message then
					chat.failures = chat.failures + 1
					if chat.failures == MAX_FAILURES then
						bus.emit("chat:error", slug, message)
					end
				else
					chat.failures = 0
				end
				if not chat.running and chat.grace > 0 then
					chat.grace = chat.grace - 1
				end
				if not active(chat) and not chat.sending then
					set_receipt(chat, nil)
				end
				done()
			end)
		end,
	})
end

---@alias KcrewPhaseKind "sending"|"waiting"|"thinking"|"writing"|"tool"|"approval"|"question"|"stopping"

---@class KcrewPhase
---@field kind KcrewPhaseKind
---@field label string
---@field elapsed integer? Seconds since the turn began

---@return number Seconds since boot
local function clock()
	return vim.uv.hrtime() / 1e9
end

M.clock = clock

---@param chat KcrewChat
function M.begin_turn(chat)
	if not chat.turn_started then
		chat.turn_started = clock()
	end
end

---What the bot is doing right now, for the loading indicator. Nil when nothing is going on.
---@param chat KcrewChat
---@return KcrewPhase?
function M.phase(chat)
	local active = chat.running or chat.grace > 0 or chat.sending
	if not active and not chat.approval and not chat.question then
		chat.turn_started = nil
		return nil
	end
	M.begin_turn(chat)
	local elapsed = chat.turn_started and math.floor(clock() - chat.turn_started) or nil
	local function phase(kind, label)
		return { kind = kind, label = label, elapsed = elapsed }
	end
	if chat.sending then
		return phase("sending", "Sending…")
	end
	if chat.receipt == "stopping…" then
		return phase("stopping", "Stopping…")
	end
	if chat.approval then
		return phase("approval", "Waiting for your approval")
	end
	if chat.question then
		return phase("question", "Waiting for your answer")
	end
	if chat.tool then
		return phase("tool", "Running " .. chat.tool.title)
	end
	local stream = chat.stream
	if stream and #stream.parts > 0 and clock() - (stream.last or 0) < 2 then
		return phase("writing", "Writing…")
	end
	if chat.activity and chat.activity ~= "" then
		return phase("thinking", chat.activity)
	end
	if chat.running then
		return phase("thinking", "Thinking…")
	end
	return phase("waiting", "Waiting for the bot…")
end

---@param slug string
---@param visible fun(): boolean Tells whether a window shows the chat (slow cadence when not)
function M.follow(slug, visible)
	M.get(slug).visible = visible
	ensure_watch(slug)
end

---@param chat KcrewChat
---@return boolean True when a tool call of the last messages has not finished
function M.tool_running(chat)
	for position = #chat.messages, math.max(1, #chat.messages - 5), -1 do
		local tool = chat.messages[position].tool
		if tool and not tool.done then
			return true
		end
	end
	return false
end

---@param slug string
---@return boolean
function M.busy(slug)
	local chat = M.get(slug)
	return chat.running or chat.grace > 0
end

---@param fn fun(): boolean
function M.set_live(fn)
	live_open = fn
end

---@param slot_key string
---@return KcrewChat?
function M.by_slot(slot_key)
	for _, chat in pairs(chats) do
		if chat.slot_key == slot_key then
			return chat
		end
	end
	return nil
end

---@return KcrewChat[] Chats that have been read at least once
function M.loaded()
	local list = {}
	for _, chat in pairs(chats) do
		if chat.loaded then
			table.insert(list, chat)
		end
	end
	return list
end

---@param chat KcrewChat
---@param gen string
---@param seq integer
---@param content string
function M.stream_chunk(chat, gen, seq, content)
	local stream = chat.stream
	if not stream or stream.gen ~= gen then
		stream = { gen = gen, seq = -1, parts = {} }
		chat.stream = stream
	end
	if seq <= stream.seq then
		return
	end
	stream.seq = seq
	stream.last = clock()
	table.insert(stream.parts, content)
	chat.running = true
	chat.grace = 0
	chat.tool = nil
	M.begin_turn(chat)
end

---@param chat KcrewChat
function M.stream_end(chat)
	chat.stream = nil
	chat.activity = nil
	chat.tool = nil
end

---@type table<string, string>
local PENDING_LABELS = { sending = "sending…", queued = "queued", sent = "" }

---Messages sent from here that the history does not list yet: shown at once, before the gateway confirms them.
---@param chat KcrewChat
---@return KcrewMessage[]
function M.pending_messages(chat)
	local now = os.time()
	local list = {}
	for position, entry in ipairs(chat.sent) do
		if now - entry.at < SENT_WINDOW_S then
			table.insert(list, {
				id = string.format("local:%d:%d", entry.at, position),
				role = "user",
				raw_role = "user",
				text = entry.text,
				ts = entry.at,
				pending = PENDING_LABELS[entry.state],
			})
		end
	end
	return list
end

---Whether the answer of the bot is expected and nothing of it is on screen yet: a placeholder shows where it will appear.
---@param chat KcrewChat
---@return boolean
function M.wants_placeholder(chat)
	local phase = M.phase(chat)
	if not phase or not (phase.kind == "waiting" or phase.kind == "thinking" or phase.kind == "tool") then
		return false
	end
	if chat.stream and #chat.stream.parts > 0 then
		return false
	end
	local last = chat.messages[#chat.messages]
	if last and last.role == "assistant" then
		return not (last.streaming or (not chat.running and #M.pending_messages(chat) == 0))
	end
	return true
end

---@param chat KcrewChat
---@return KcrewMessage[] Messages to show: the history, with the streamed answer in place of the partial row, then the messages not confirmed yet
function M.display(chat)
	local pending = M.pending_messages(chat)
	local stream = chat.stream
	if not stream or #stream.parts == 0 then
		if #pending == 0 then
			return chat.messages
		end
		return vim.list_extend(vim.list_slice(chat.messages), pending)
	end
	local list = {}
	for _, message in ipairs(chat.messages) do
		if not message.streaming then
			table.insert(list, message)
		end
	end
	table.insert(list, {
		id = "stream",
		role = "assistant",
		raw_role = "assistant",
		text = table.concat(stream.parts),
		ts = os.time(),
		streaming = true,
	})
	return vim.list_extend(list, pending)
end

---@param chat KcrewChat
---@param state KcrewSlotState
function M.apply_slot(chat, state)
	local before = chat.approval and chat.approval.request_id
	local after = state.approval and state.approval.request_id
	chat.approval = state.approval
	if before ~= after then
		bus.emit("chat:updated", chat.slug)
	end
end

---@param chat KcrewChat
function M.clear_approval(chat)
	if chat.approval then
		chat.approval = nil
		bus.emit("chat:updated", chat.slug)
	end
end

---@param chat KcrewChat
---@param card KcrewQuestionCard?
function M.set_question(chat, card)
	local before = chat.question and chat.question.ask_id
	local after = card and card.ask_id
	chat.question = card
	if before ~= after then
		bus.emit("chat:updated", chat.slug)
	end
end

---Reads what waits for the user (approval, question) from the gateway.
---@param slug string
---@param cb fun()?
function M.sync_pending(slug, cb)
	local chat = M.get(slug)
	local pending = 2
	local function settle()
		pending = pending - 1
		if pending == 0 and cb then
			cb()
		end
	end
	members.slots(function(slots)
		local state = slots and chat.slot_key and slots[chat.slot_key]
		if state then
			M.apply_slot(chat, state)
		end
		settle()
	end)
	if not chat.slot_key then
		return settle()
	end
	questions.pending(chat.slot_key, function(card, err)
		if not err then
			M.set_question(chat, card)
		end
		settle()
	end)
end

---@param slug string
---@param action "approved"|"rejected"|"trust_command"
---@param cb fun(ok: boolean, message: string?)
---@param expected string? request_id the user saw; refused when another one is pending
function M.decide(slug, action, cb, expected)
	local chat = M.get(slug)
	local approval = chat.approval
	if not approval or not chat.slot_key then
		return cb(false, "Nothing is waiting for an approval.")
	end
	if expected and approval.request_id ~= expected then
		return cb(false, "A different approval arrived: nothing was decided. Review it first.")
	end
	if chat.deciding then
		return cb(false, "A decision is already being sent.")
	end
	if connection.state() == "online_readonly" then
		return cb(false, "this gateway version is read-only for kcrew: nothing was decided")
	end
	chat.deciding = true
	approvals.decide(chat.slot_key, approval.request_id, action, function(ok, err)
		chat.deciding = false
		if not ok then
			return cb(false, err and err.message or "the decision was not sent")
		end
		if chat.approval and chat.approval.request_id == approval.request_id then
			chat.approval = nil
		end
		chat.grace = GRACE_READS
		ensure_watch(slug)
		scheduler.kick(slug)
		bus.emit("chat:updated", slug)
		cb(true, nil)
	end)
end

---@param chat KcrewChat
---@return boolean
function M.needs_confirmation(chat)
	if not chat.approval then
		return false
	end
	return approvals.is_destructive(chat.approval, config.get().approval.confirm)
		or approvals.writes_outside(chat.approval, { vim.fn.getcwd() })
end

---@param slug string
---@param answers table<string, string>?
---@param cb fun(ok: boolean, message: string?)
---@param expected string? ask_id the user saw; refused when another one is pending
function M.answer(slug, answers, cb, expected)
	local chat = M.get(slug)
	local card = chat.question
	if not card or not chat.slot_key then
		return cb(false, "No question is waiting.")
	end
	if expected and card.ask_id ~= expected then
		return cb(false, "A different question arrived: nothing was answered. Review it first.")
	end
	if connection.state() == "online_readonly" then
		return cb(false, "this gateway version is read-only for kcrew: nothing was answered")
	end
	local function done(ok, err)
		if not ok then
			return cb(false, err and err.message or "the answer was not sent")
		end
		if chat.question and chat.question.ask_id == card.ask_id then
			M.set_question(chat, nil)
		end
		chat.grace = GRACE_READS
		ensure_watch(slug)
		scheduler.kick(slug)
		cb(true, nil)
	end
	if answers then
		questions.answer(chat.slot_key, card.ask_id, answers, done)
	else
		questions.dismiss(chat.slot_key, card.ask_id, done)
	end
end

---@param messages KcrewMessage[]
---@return table<string, boolean>
local function index(messages)
	local ids = {}
	for _, message in ipairs(messages) do
		ids[message.id] = true
	end
	return ids
end

---@param a string
---@param b string
---@return boolean Whether two texts only differ by their whitespace
local function same_text(a, b)
	local function normal(text)
		return (vim.trim(text):gsub("%s+", " "))
	end
	return normal(a) == normal(b)
end

---@param chat KcrewChat
---@param page KcrewHistoryPage Newest page
local function merge_newest(chat, page)
	local now = os.time()
	chat.sent = vim.tbl_filter(function(entry)
		return now - entry.at < SENT_WINDOW_S
	end, chat.sent)
	for _, message in ipairs(page.messages) do
		if message.role == "user" and chat.loaded and not chat.ids[message.id] and not chat.foreign[message.id] then
			local matched
			for position, entry in ipairs(chat.sent) do
				if same_text(entry.text, message.text) then
					matched = position
					break
				end
			end
			if matched then
				table.remove(chat.sent, matched)
			else
				chat.foreign[message.id] = true
			end
		end
		if chat.foreign[message.id] then
			message.via = "another client"
		end
	end
	local page_ids = index(page.messages)
	local kept = 0
	for position, message in ipairs(chat.messages) do
		if page_ids[message.id] then
			kept = position - 1
			break
		end
	end
	local keeps_older = kept > 0
	local older = keeps_older and vim.list_slice(chat.messages, 1, kept) or {}
	local merged = vim.list_extend(older, page.messages)
	chat.messages = merged
	chat.ids = index(merged)
	chat.total = page.total
	chat.running = page.running
	chat.etag = page.etag
	if not keeps_older then
		chat.has_more = page.has_more
		chat.next_before = page.next_before
		chat.trimmed = false
	end
	M.trim(chat)
end

---@param cb fun(ok: boolean, message: string?)
local function ensure_online(cb)
	local current = connection.state()
	if current == "online" or current == "online_readonly" then
		return cb(true, nil)
	end
	connection.connect(function(snapshot)
		if snapshot.state == "online" or snapshot.state == "online_readonly" then
			return cb(true, nil)
		end
		cb(false, connection.describe())
	end, { silent = true })
end

---@param chat KcrewChat
---@param cb fun(slot_key: string?, message: string?)
local function resolve_slot(chat, cb)
	if chat.slot_key then
		return cb(chat.slot_key, nil)
	end
	for _, bot in ipairs(bots.list()) do
		if bot.slug == chat.slug and bot.slot_key then
			chat.slot_key = bot.slot_key
			return cb(chat.slot_key, nil)
		end
	end
	chat_api.open_thread(chat.slug, function(key, err)
		if err or not key then
			return cb(nil, err and err.message or "the chat could not be opened")
		end
		chat.slot_key = key
		cb(key, nil)
	end)
end

---@param slug string
---@param cb fun(chat: KcrewChat?, message: string?, changed: boolean?)
function M.refresh(slug, cb)
	local chat = M.get(slug)
	ensure_online(function(ok, reason)
		if not ok then
			return cb(nil, reason)
		end
		resolve_slot(chat, function(slot_key, message)
			if not slot_key then
				return cb(nil, message)
			end
			chat_api.history(slot_key, {
				limit = fetch_limit(chat),
				etag = chat.loaded and chat.etag or nil,
			}, function(page, err, not_modified)
				if err then
					return cb(nil, err.message)
				end
				chat.failures = 0
				if not_modified or not page then
					if active(chat) then
						scheduler.kick(slug)
					end
					return cb(chat, nil, false)
				end
				merge_newest(chat, page)
				chat.loaded = true
				if chat.running then
					chat.grace = 0
				else
					chat.stream = nil
				end
				bus.emit("chat:updated", slug)
				if active(chat) then
					scheduler.kick(slug)
				end
				cb(chat, nil, true)
			end)
		end)
	end)
end

---Replaces the messages by a newest page that is bigger than what is kept: the gateway cursor of the older ones
---is not trusted once messages were dropped.
---@param chat KcrewChat
---@param cb fun(chat: KcrewChat?, message: string?, added: integer?)
local function reload_newest(chat, cb)
	chat_api.history(chat.slot_key, { limit = fetch_limit(chat) }, function(page, err)
		if err or not page then
			return cb(nil, err and err.message or "the older messages are unavailable")
		end
		local before = #chat.messages
		local ids = index(page.messages)
		local list = {}
		for _, message in ipairs(chat.messages) do
			if pending_card(message) and not ids[message.id] then
				table.insert(list, message)
			end
		end
		for _, message in ipairs(page.messages) do
			if chat.foreign[message.id] then
				message.via = "another client"
			end
			table.insert(list, message)
		end
		chat.messages = list
		chat.ids = index(list)
		chat.total = page.total
		chat.has_more = page.has_more
		chat.next_before = page.next_before
		chat.etag = nil
		chat.trimmed = false
		bus.emit("chat:updated", chat.slug)
		cb(chat, nil, math.max(#list - before, 0))
	end)
end

---Shows one more page of older messages, up to the cap of `chat.max_messages`.
---@param slug string
---@param cb fun(chat: KcrewChat?, message: string?, added: integer?)
function M.load_older(slug, cb)
	local chat = M.get(slug)
	if not chat.slot_key or not chat.has_more then
		return cb(chat, nil, 0)
	end
	local limit, cap = M.limit(chat), M.cap()
	if limit and cap then
		if limit >= cap then
			return cb(chat, nil, 0)
		end
		chat.extra = math.min(cap, limit + config.get().history.page) - config.get().chat.max_messages
		chat.etag = nil
		if chat.trimmed then
			return reload_newest(chat, cb)
		end
	end
	chat_api.history(chat.slot_key, {
		limit = config.get().history.page,
		before = chat.next_before,
	}, function(page, err)
		if err or not page then
			return cb(nil, err and err.message or "the older messages are unavailable")
		end
		local fresh = {}
		for _, message in ipairs(page.messages) do
			if not chat.ids[message.id] then
				table.insert(fresh, message)
				chat.ids[message.id] = true
			end
		end
		local added = #fresh
		vim.list_extend(fresh, chat.messages)
		chat.messages = fresh
		chat.has_more = page.has_more
		chat.next_before = page.next_before
		M.trim(chat)
		bus.emit("chat:updated", slug)
		cb(chat, nil, added)
	end)
end

---@param slug string
---@param text string
---@param cb fun(ok: boolean, message: string?)
function M.send(slug, text, cb)
	local chat = M.get(slug)
	if chat.sending then
		return cb(false, "a message is already being sent")
	end
	if connection.state() == "online_readonly" then
		return cb(false, "this gateway version is read-only for kcrew: nothing was sent")
	end
	chat.sending = true
	M.begin_turn(chat)
	local entry = { text = vim.trim(text), at = os.time(), state = "sending" }
	table.insert(chat.sent, entry)
	set_receipt(chat, "sending…")
	local function fail(message)
		chat.sent = vim.tbl_filter(function(candidate)
			return candidate ~= entry
		end, chat.sent)
		chat.sending = false
		set_receipt(chat, nil)
		cb(false, message)
	end
	ensure_online(function(ok, reason)
		if not ok then
			return fail(reason)
		end
		resolve_slot(chat, function(slot_key, message)
			if not slot_key then
				return fail(message)
			end
			chat_api.send(slot_key, text, function(receipt, err)
				if err or not receipt then
					return fail(err and err.message or "the message was not sent")
				end
				chat.sending = false
				chat.grace = GRACE_READS
				chat.failures = 0
				entry.state = receipt.kind == "queued" and "queued" or "sent"
				set_receipt(chat, RECEIPTS[receipt.kind])
				ensure_watch(slug)
				scheduler.kick(slug)
				cb(true, nil)
			end)
		end)
	end)
end

---@param slug string
function M.turn_done(slug)
	local chat = M.get(slug)
	chat.turn_started = nil
	chat.running = false
	chat.grace = 0
	M.stream_end(chat)
	set_receipt(chat, nil)
	bus.emit("chat:done", slug)
	M.refresh(slug, function() end)
end

---Tells the gateway the user is reading this chat (the app then shows it as read).
---@param slug string
function M.mark_read(slug)
	local chat = M.get(slug)
	if not chat.slot_key then
		return
	end
	bus.emit("chat:read", slug, chat.slot_key)
end

---@param slug string
---@param cb fun(ok: boolean, message: string?)
function M.stop(slug, cb)
	local chat = M.get(slug)
	if not chat.slot_key or not M.busy(slug) then
		return cb(false, "Nothing to stop: the bot is idle.")
	end
	chat_api.stop(chat.slot_key, function(ok, err)
		if not ok then
			return cb(false, err and err.message or "the turn was not stopped")
		end
		chat.grace = GRACE_READS
		chat.failures = 0
		set_receipt(chat, "stopping…")
		ensure_watch(slug)
		scheduler.kick(slug)
		cb(true, nil)
	end)
end

---@param slug string
---@param cb fun(ok: boolean, message: string?)
function M.fresh_start(slug, cb)
	local chat = M.get(slug)
	if chat.conversation then
		return cb(false, "Only a bot's chat can be cleared: fork or close this conversation instead.")
	end
	chat_api.fresh_start(slug, function(ok, err)
		if not ok then
			return cb(false, err and err.message or "the conversation was not cleared")
		end
		chat.etag = nil
		chat.loaded = false
		chat.extra = 0
		chat.trimmed = false
		M.refresh(slug, function(_, message)
			cb(true, message)
		end)
	end)
end

---@param slug string
---@param cb fun(ok: boolean?, message: string?)
function M.open_in_app(slug, cb)
	if M.get(slug).conversation then
		return cb(false, "The app link of a conversation is not supported yet.")
	end
	local name = slug
	for _, bot in ipairs(bots.list()) do
		if bot.slug == slug then
			name = bot.name
		end
	end
	app.open_member(name, function(ok, err)
		cb(ok, err and err.message or nil)
	end)
end

function M.reset()
	chats = {}
end

return M
