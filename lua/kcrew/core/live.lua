local bots = require("kcrew.core.bots")
local bus = require("kcrew.core.bus")
local chats = require("kcrew.core.chats")
local connection = require("kcrew.core.connection")
local frames = require("kcrew.api.frames")
local log = require("kcrew.log")
local members = require("kcrew.api.members")
local questions = require("kcrew.api.questions")
local sessions = require("kcrew.core.sessions")
local socket = require("kcrew.api.socket")

local M = {}

M.RENDER_MS = 33
M.REFRESH_MS = 250
M.MAX_BACKOFF_S = 15
M.DEGRADED_AFTER = 5
M.FALLBACK_POLL_MS = 5000

---@param ms integer
---@param fn fun()
M.defer = function(ms, fn)
	vim.defer_fn(fn, ms)
end

---@param ms integer
---@param fn fun()
M.poll_defer = function(ms, fn)
	vim.defer_fn(fn, ms)
end

---@alias KcrewLiveState "off"|"connecting"|"open"|"reconnecting"|"degraded"

---@class KcrewLiveStatus
---@field state KcrewLiveState
---@field attempts integer
---@field frames integer
---@field unknown table<string, integer>
---@field handle KcrewWsConnection?
---@field generation integer
---@field polling boolean True while the running conversations are read by polling

---@type KcrewLiveStatus
local status = { state = "off", attempts = 0, frames = 0, unknown = {}, generation = 0, polling = false }

---@type table<string, boolean>
local render_pending = {}
---@type table<string, boolean>
local refresh_pending = {}

---@return boolean
function M.is_open()
	return status.state == "open"
end

---@return KcrewLiveState
function M.state()
	return status.state
end

---@return table<string, integer>
function M.unknown()
	return vim.deepcopy(status.unknown)
end

---@return string
function M.describe()
	local text = "Live: " .. status.state
	if status.state == "open" then
		text = text .. string.format(" · %d frames", status.frames)
	elseif status.state == "reconnecting" or status.state == "degraded" then
		text = text .. string.format(" · attempt %d (reading by polling meanwhile)", status.attempts)
	end
	local names = vim.tbl_keys(status.unknown)
	table.sort(names)
	if #names > 0 then
		local parts = vim.tbl_map(function(name)
			return string.format("%s×%d", name, status.unknown[name])
		end, names)
		text = text .. " · unknown frames: " .. table.concat(parts, ", ")
	end
	return text
end

---@param slug string
local function schedule_render(slug)
	if render_pending[slug] then
		return
	end
	render_pending[slug] = true
	M.defer(M.RENDER_MS, function()
		render_pending[slug] = false
		bus.emit("chat:updated", slug)
	end)
end

---@param slug string
local function schedule_refresh(slug)
	if refresh_pending[slug] then
		return
	end
	refresh_pending[slug] = true
	M.defer(M.REFRESH_MS, function()
		refresh_pending[slug] = false
		chats.refresh(slug, function() end)
	end)
end

---@type table<string, fun(data: any)>
local HANDLERS = {}

HANDLERS.slots = function(data)
	local slots = members.decode_slots(data)
	for slot_key, state in pairs(slots) do
		local chat = chats.by_slot(slot_key)
		if chat then
			chats.apply_slot(chat, state)
		end
	end
	bots.apply_slots(slots)
	sessions.apply_slots(slots)
	for _, chat in ipairs(chats.loaded()) do
		if chat.question and not chat.approval then
			bots.mark(chat.slug, "question")
		end
	end
end

HANDLERS["question_card"] = function(data)
	local card = questions.decode(data)
	local chat = card and chats.by_slot(card.slot)
	if card and chat then
		chats.set_question(chat, card)
		bots.mark(chat.slug, "question")
	end
end

HANDLERS["shared_crew.decision"] = function(data)
	local decision = type(data) == "table" and data.decision
	if type(decision) ~= "table" or decision.state == "pending" or type(decision.session_key) ~= "string" then
		return
	end
	local chat = chats.by_slot(decision.session_key)
	if chat and decision.kind == "question" then
		chats.set_question(chat, nil)
	elseif chat then
		chats.sync_pending(chat.slug)
	end
end

HANDLERS["approval_resolved"] = function(data)
	local slot = frames.slot_of(data)
	local chat = slot and chats.by_slot(slot)
	if chat then
		chats.clear_approval(chat)
	end
end

---@param name string
---@param fn fun(chat: KcrewChat, data: table)
local function for_chat(name, fn)
	HANDLERS[name] = function(data)
		local slot = frames.slot_of(data)
		local chat = slot and chats.by_slot(slot)
		if chat then
			fn(chat, data)
		end
	end
end

for_chat("chat_message", function(chat)
	schedule_refresh(chat.slug)
end)

for_chat("chat_chunk", function(chat, data)
	if type(data.content) ~= "string" or type(data.seq) ~= "number" then
		return
	end
	chats.stream_chunk(chat, tostring(data.gen), data.seq, data.content)
	schedule_render(chat.slug)
end)

for_chat("chat_status", function(chat, data)
	if type(data.status) == "string" then
		chat.activity = data.status
		chat.running = true
		bus.emit("chat:phase", chat.slug)
		bus.emit("chat:receipt", chat.slug)
	end
end)

for_chat("tool_call", function(chat, data)
	local title = type(data.tool) == "string" and data.tool ~= "" and data.tool:sub(1, 60) or "a tool"
	chat.tool = { id = tostring(data.tool_call_id), title = title }
	chat.running = true
	bus.emit("chat:phase", chat.slug)
	schedule_refresh(chat.slug)
end)

for_chat("tool_result", function(chat, data)
	if data.final == true and chat.tool and chat.tool.id == tostring(data.tool_call_id) then
		chat.tool = nil
		bus.emit("chat:phase", chat.slug)
	end
	schedule_refresh(chat.slug)
end)

for _, name in ipairs({ "chat_message_update", "chat_segment" }) do
	for_chat(name, function(chat)
		schedule_refresh(chat.slug)
	end)
end

for_chat("chat_done", function(chat)
	chats.turn_done(chat.slug)
end)

---Frames of every slot say what it does: the running indicator lists conversations that are not open.
---@type table<string, fun(slot: string, data: table)>
local TRACK = {
	chat_status = function(slot, data)
		if type(data.status) == "string" then
			sessions.note(slot, "status", data.status)
		end
	end,
	tool_call = function(slot, data)
		local title = type(data.tool) == "string" and data.tool ~= "" and data.tool:sub(1, 60) or "a tool"
		sessions.note(slot, "tool", { id = tostring(data.tool_call_id), title = title })
	end,
	tool_result = function(slot, data)
		if data.final == true then
			sessions.note(slot, "tool_done", tostring(data.tool_call_id))
		end
	end,
	chat_chunk = function(slot)
		sessions.note(slot, "writing")
	end,
	chat_done = function(slot)
		sessions.note(slot, "done")
	end,
}

---@param text string
local function on_message(text)
	local frame = frames.decode(text)
	status.frames = status.frames + 1
	if not frame then
		status.unknown["(unreadable)"] = (status.unknown["(unreadable)"] or 0) + 1
		return
	end
	if not frames.KNOWN[frame.type] then
		if not status.unknown[frame.type] then
			log.info("live", "unknown frame type: " .. frame.type)
		end
		status.unknown[frame.type] = (status.unknown[frame.type] or 0) + 1
	end
	local slot = frames.slot_of(frame.data)
	if slot and TRACK[frame.type] then
		TRACK[frame.type](slot, frame.data)
	end
	local handler = HANDLERS[frame.type]
	if handler then
		local ok, err = pcall(handler, frame.data)
		if not ok then
			log.error("live", string.format("handler for %s failed: %s", frame.type, tostring(err)))
		end
	end
end

---@param new_state KcrewLiveState
local function set_state(new_state)
	local before = status.state
	status.state = new_state
	if before ~= new_state then
		bus.emit("live:state", new_state, before)
	end
end

M.READ_THROTTLE_S = 2

---@type table<string, integer>
local last_read = {}
---@type table<string, boolean> Slots whose read was held back by the throttle and is sent when it ends
local read_waits = {}
local subscribed = false

---At most one `slot_read` per slot every `READ_THROTTLE_S`; one held back is sent when the delay ends, so the last
---message of a burst (the end of an answer) is always marked read.
---@param slug string
---@param slot_key string
local function mark_read(slug, slot_key)
	local now = vim.uv.now() / 1000
	local since = last_read[slot_key] and now - last_read[slot_key]
	if since and since < M.READ_THROTTLE_S then
		if not read_waits[slot_key] then
			read_waits[slot_key] = true
			vim.defer_fn(function()
				if read_waits[slot_key] then
					read_waits[slot_key] = nil
					mark_read(slug, slot_key)
				end
			end, math.ceil((M.READ_THROTTLE_S - since) * 1000))
		end
		return
	end
	last_read[slot_key] = now
	if M.send({ type = "slot_read", slot = slot_key }) then
		bots.mark_read(slug)
	end
end

---@param message table
---@return boolean
function M.send(message)
	return status.handle ~= nil and status.handle.send_text(vim.json.encode(message))
end

local function resync()
	for _, chat in ipairs(chats.loaded()) do
		chats.refresh(chat.slug, function() end)
		chats.sync_pending(chat.slug)
	end
	bots.refresh(function() end)
	sessions.sync_running()
end

---Reads the running conversations while the WebSocket is down: it is the only source then.
---@param generation integer
local function poll_running(generation)
	status.polling = true
	M.poll_defer(M.FALLBACK_POLL_MS, function()
		if generation ~= status.generation or status.state == "open" then
			status.polling = false
			return
		end
		sessions.sync_running(function()
			if generation == status.generation then
				poll_running(generation)
			end
		end)
	end)
end

local connect

---@param generation integer
local function reconnect(generation)
	status.attempts = status.attempts + 1
	set_state(status.attempts >= M.DEGRADED_AFTER and "degraded" or "reconnecting")
	local delay = math.min(M.MAX_BACKOFF_S, 2 ^ (status.attempts - 1))
	M.defer(delay * 1000, function()
		if generation == status.generation then
			connect(generation)
		end
	end)
	if not status.polling then
		poll_running(generation)
	end
end

---@param generation integer
connect = function(generation)
	local opened = false
	status.handle = socket.open({
		on_open = function()
			if generation ~= status.generation then
				return
			end
			opened = true
			set_state("open")
			status.attempts = 0
			log.info("live", "websocket open")
			resync()
		end,
		on_message = function(text)
			if generation == status.generation then
				on_message(text)
			end
		end,
		on_close = function(code, reason)
			if generation ~= status.generation then
				return
			end
			log.info("live", string.format("websocket closed (%s) %s", tostring(code), tostring(reason)))
			if not opened and status.state == "connecting" then
				set_state("reconnecting")
			end
			reconnect(generation)
		end,
	})
end

---Starts the WebSocket once, when the gateway is usable. Safe to call again.
function M.ensure()
	if not subscribed then
		subscribed = true
		bus.on("chat:read", mark_read)
	end
	if status.state ~= "off" then
		return
	end
	local current = connection.state()
	if current ~= "online" and current ~= "online_readonly" then
		return
	end
	chats.set_live(M.is_open)
	status.state = "connecting"
	status.generation = status.generation + 1
	connect(status.generation)
end

function M.stop()
	status.generation = status.generation + 1
	if status.handle then
		status.handle.close()
	end
	status = { state = "off", attempts = 0, frames = 0, unknown = {}, generation = status.generation, polling = false }
	render_pending, refresh_pending, last_read, read_waits = {}, {}, {}, {}
	subscribed = false
end

M.reset = M.stop

return M
