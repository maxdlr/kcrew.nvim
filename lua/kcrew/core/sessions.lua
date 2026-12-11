local bus = require("kcrew.core.bus")
local connection = require("kcrew.core.connection")
local members = require("kcrew.api.members")
local sessions_api = require("kcrew.api.sessions")

local M = {}

---@class KcrewClosedSession
---@field key string
---@field history_key string
---@field title string

---@type { list: KcrewSession[], loaded_at: integer?, closed: KcrewClosedSession?, running: integer }
local state = { list = {}, loaded_at = nil, closed = nil, running = 0 }

---@return integer Conversations (not a bot's own chat) with a turn in progress
function M.running_count()
	return state.running
end

---@param count integer
local function set_running(count)
	if count ~= state.running then
		state.running = count
		bus.emit("sessions:running", count)
	end
end

---@return KcrewSession[]
function M.list()
	return state.list
end

---@param key string
---@return KcrewSession?
function M.get(key)
	for _, session in ipairs(state.list) do
		if session.key == key then
			return session
		end
	end
	return nil
end

---@param key string
---@return string? Title of the conversation when it is known
function M.title(key)
	local session = M.get(key)
	return session and session.title or nil
end

---@return KcrewClosedSession? The conversation closed last from this Neovim
function M.last_closed()
	return state.closed
end

---@param session KcrewSession
---@return integer
local function rank(session)
	if session.state == "approval" or session.state == "question" then
		return 0
	end
	return (session.state == "busy" or session.unread) and 1 or 2
end

---@return KcrewSession[] Waiting for the user first, then the most recently active
function M.ordered()
	local sorted = vim.list_slice(state.list)
	table.sort(sorted, function(a, b)
		if rank(a) ~= rank(b) then
			return rank(a) < rank(b)
		end
		return (a.last_active or 0) > (b.last_active or 0)
	end)
	return sorted
end

---@param sessions KcrewSession[]
local function set(sessions)
	state.list = sessions
	state.loaded_at = os.time()
	bus.emit("sessions:updated", sessions)
end

---@param cb fun(sessions: KcrewSession[]?, message: string?)
function M.refresh(cb)
	connection.ensure(function(ok, reason)
		if not ok then
			return cb(nil, reason)
		end
		sessions_api.list(function(sessions, err)
			if err or not sessions then
				return cb(nil, err and err.message or "the conversation list is unavailable")
			end
			set(sessions)
			cb(sessions, nil)
		end)
	end)
end

---@param slots table<string, KcrewSlotState> Decoded `slots` frame
function M.apply_slots(slots)
	local running = 0
	for _, slot in pairs(slots) do
		if slot.running and not slot.dm then
			running = running + 1
		end
	end
	set_running(running)
	local changed = false
	for _, session in ipairs(state.list) do
		local slot = slots[session.key]
		if slot then
			local next_state = slot.pending_approval and "approval"
				or slot.needs_input and "question"
				or slot.running and "busy"
				or "idle"
			if next_state ~= session.state or slot.unread ~= session.unread then
				session.state, session.unread = next_state, slot.unread
				changed = true
			end
		end
	end
	if changed then
		bus.emit("sessions:updated", state.list)
	end
end

---Reads the slot states once. A failed read forgets the count: nothing is claimed as running.
---@param cb fun()?
function M.sync_running(cb)
	members.slots(function(slots)
		if slots then
			M.apply_slots(slots)
		else
			set_running(0)
		end
		if cb then
			cb()
		end
	end)
end

---@param key string
function M.mark_read(key)
	local session = M.get(key)
	if session and session.unread then
		session.unread = false
		bus.emit("sessions:updated", state.list)
	end
end

---@generic T
---@param action fun(done: fun(value: T?, err: KcrewGatewayError?))
---@param on_ok fun(value: T)
---@param cb fun(value: T?, message: string?)
local function run(action, on_ok, cb)
	connection.ensure(function(ok, reason)
		if not ok then
			return cb(nil, reason)
		end
		action(function(value, err)
			if err or value == nil then
				return cb(nil, err and err.message or "the gateway did not answer")
			end
			on_ok(value)
			cb(value, nil)
		end)
	end)
end

---@param opts KcrewCreateOpts
---@param cb fun(session: KcrewSession?, message: string?)
function M.create(opts, cb)
	run(function(done)
		sessions_api.create(opts, done)
	end, function(session)
		table.insert(state.list, session)
		bus.emit("sessions:updated", state.list)
	end, cb)
end

---@param key string
---@param title string
---@param cb fun(title: string?, message: string?)
function M.rename(key, title, cb)
	run(function(done)
		sessions_api.rename(key, title, done)
	end, function(new_title)
		local session = M.get(key)
		if session then
			session.title = new_title
		end
		bus.emit("sessions:updated", state.list)
		bus.emit("session:title", key)
	end, cb)
end

---@param key string
---@param model string
---@param cb fun(deferred: boolean?, message: string?)
function M.set_model(key, model, cb)
	run(function(done)
		sessions_api.set_model(key, model, done)
	end, function()
		local session = M.get(key)
		if session then
			session.model = model
		end
		bus.emit("sessions:updated", state.list)
	end, cb)
end

---@param key string
---@param message_id string?
---@param cb fun(fork: KcrewFork?, message: string?)
function M.fork(key, message_id, cb)
	run(function(done)
		sessions_api.fork(key, message_id, done)
	end, function()
		M.refresh(function() end)
	end, cb)
end

---@param key string
---@param cb fun(workers: integer?, message: string?)
function M.close_preview(key, cb)
	run(function(done)
		sessions_api.close_preview(key, done)
	end, function() end, cb)
end

---@param key string
---@param cb fun(ok: boolean?, message: string?)
function M.close(key, cb)
	local session = M.get(key)
	run(function(done)
		sessions_api.close(key, done)
	end, function()
		if session then
			state.closed = { key = key, history_key = session.history_key, title = session.title }
		end
		state.list = vim.tbl_filter(function(candidate)
			return candidate.key ~= key
		end, state.list)
		bus.emit("sessions:updated", state.list)
		bus.emit("session:closed", key)
	end, cb)
end

---@param cb fun(closed: KcrewClosedSession?, message: string?)
function M.resume(cb)
	local closed = state.closed
	if not closed then
		return cb(nil, "No conversation was closed from this Neovim yet.")
	end
	run(function(done)
		sessions_api.resume(closed.key, closed.history_key, closed.title, function(ok, err)
			done(ok and closed or nil, err)
		end)
	end, function()
		state.closed = nil
		M.refresh(function() end)
	end, cb)
end

function M.reset()
	state = { list = {}, loaded_at = nil, closed = nil, running = 0 }
end

return M
