local M = {}

M.SLOW_MS = 5000

---@param ms integer
---@param fn fun()
local function default_defer(ms, fn)
	vim.defer_fn(fn, ms)
end

M.defer = default_defer

---@class KcrewWatch
---@field poll fun(done: fun()) Reads the chat once, then calls `done`
---@field active fun(): boolean True while a turn runs (or is about to)
---@field visible fun(): boolean
---@field fast_ms integer
---@field live (fun(): boolean)? True while the WebSocket delivers the events: reads are then only a safety net

---@class KcrewWatchState
---@field watch KcrewWatch
---@field generation integer
---@field inflight boolean

---@type table<string, KcrewWatchState>
local watches = {}

---@param key string
---@param state KcrewWatchState
---@param generation integer
local function schedule_next(key, state, generation)
	local watch = state.watch
	if not watch.active() then
		return
	end
	local fast = watch.visible() and not (watch.live and watch.live())
	local delay = fast and watch.fast_ms or M.SLOW_MS
	M.defer(delay, function()
		if watches[key] ~= state or state.generation ~= generation or state.inflight then
			return
		end
		M.tick(key)
	end)
end

---@param key string
function M.tick(key)
	local state = watches[key]
	if not state or state.inflight then
		return
	end
	state.inflight = true
	state.generation = state.generation + 1
	local generation = state.generation
	state.watch.poll(function()
		state.inflight = false
		if watches[key] == state and state.generation == generation then
			schedule_next(key, state, generation)
		end
	end)
end

---Registers (or replaces) the watch of a chat. Nothing is requested until `kick`.
---Nothing is requested again once `active()` is false: an idle chat costs no request.
---@param key string
---@param watch KcrewWatch
function M.register(key, watch)
	watches[key] = { watch = watch, generation = 0, inflight = false }
end

---@param key string
function M.kick(key)
	local state = watches[key]
	if state and not state.inflight then
		M.tick(key)
	end
end

---@param key string
---@return boolean
function M.watching(key)
	return watches[key] ~= nil
end

---@param key string
function M.stop(key)
	watches[key] = nil
end

function M.reset()
	watches = {}
	M.defer = default_defer
end

return M
