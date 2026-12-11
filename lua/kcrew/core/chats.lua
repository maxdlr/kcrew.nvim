local app = require("kcrew.api.app")
local bots = require("kcrew.core.bots")
local bus = require("kcrew.core.bus")
local chat_api = require("kcrew.api.chat")
local config = require("kcrew.config")
local connection = require("kcrew.core.connection")
local scheduler = require("kcrew.core.scheduler")

local M = {}

---@class KcrewChat
---@field slug string
---@field slot_key string?
---@field messages KcrewMessage[] Oldest first
---@field ids table<string, boolean>
---@field total integer
---@field has_more boolean Older messages exist beyond the oldest loaded one
---@field next_before integer Cursor for the next older page
---@field running boolean
---@field etag string? Validator of the newest page
---@field loaded boolean
---@field receipt string? What happened to the last message sent (shown in the header)
---@field sending boolean
---@field grace integer Reads still made after a send even if the bot looks idle
---@field failures integer Consecutive failed background reads
---@field visible (fun(): boolean)? Tells whether a window shows the chat

---@type table<string, KcrewChat>
local chats = {}

local GRACE_READS = 3
local MAX_FAILURES = 3

---@type table<KcrewReceiptKind, string>
local RECEIPTS = { started = "sent", queued = "queued", steered = "injected", accepted = "sent" }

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
			next_before = 0,
			running = false,
			loaded = false,
			sending = false,
			grace = 0,
			failures = 0,
		}
	end
	return chats[slug]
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

---@param messages KcrewMessage[]
---@return table<string, boolean>
local function index(messages)
	local ids = {}
	for _, message in ipairs(messages) do
		ids[message.id] = true
	end
	return ids
end

---@param chat KcrewChat
---@param page KcrewHistoryPage Newest page
local function merge_newest(chat, page)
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
	end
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
				limit = config.get().history.page,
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

---@param slug string
---@param cb fun(chat: KcrewChat?, message: string?, added: integer?)
function M.load_older(slug, cb)
	local chat = M.get(slug)
	if not chat.slot_key or not chat.has_more then
		return cb(chat, nil, 0)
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
	set_receipt(chat, "sending…")
	local function fail(message)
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
				set_receipt(chat, RECEIPTS[receipt.kind])
				ensure_watch(slug)
				scheduler.kick(slug)
				cb(true, nil)
			end)
		end)
	end)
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
	chat_api.fresh_start(slug, function(ok, err)
		if not ok then
			return cb(false, err and err.message or "the conversation was not cleared")
		end
		chat.etag = nil
		chat.loaded = false
		M.refresh(slug, function(_, message)
			cb(true, message)
		end)
	end)
end

---@param slug string
---@param cb fun(ok: boolean?, message: string?)
function M.open_in_app(slug, cb)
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
