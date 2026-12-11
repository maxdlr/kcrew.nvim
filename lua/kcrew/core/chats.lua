local app = require("kcrew.api.app")
local bots = require("kcrew.core.bots")
local bus = require("kcrew.core.bus")
local chat_api = require("kcrew.api.chat")
local config = require("kcrew.config")
local connection = require("kcrew.core.connection")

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

---@type table<string, KcrewChat>
local chats = {}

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
		}
	end
	return chats[slug]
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
				if not_modified or not page then
					return cb(chat, nil, false)
				end
				merge_newest(chat, page)
				chat.loaded = true
				bus.emit("chat:updated", slug)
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
