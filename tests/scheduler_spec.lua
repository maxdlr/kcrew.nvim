local helpers = require("tests.helpers")

describe("kcrew.core.scheduler", function()
	local scheduler, delays, queue, polls, state

	---@param run boolean
	local function flush(run)
		local pending = queue
		queue = {}
		if run then
			for _, fn in ipairs(pending) do
				fn()
			end
		end
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		scheduler = require("kcrew.core.scheduler")
		delays, queue, polls = {}, {}, 0
		state = { active = true, visible = true, hold = false }
		scheduler.defer = function(ms, fn)
			table.insert(delays, ms)
			table.insert(queue, fn)
		end
		scheduler.register("a", {
			fast_ms = 1000,
			active = function()
				return state.active
			end,
			visible = function()
				return state.visible
			end,
			poll = function(done)
				polls = polls + 1
				if not state.hold then
					done()
				else
					state.release = done
				end
			end,
		})
	end)

	it("requests nothing until it is kicked", function()
		assert.are.equal(0, polls)
		assert.are.same({}, delays)
	end)

	it("reads at once, then every second while the bot is active and visible", function()
		scheduler.kick("a")
		assert.are.equal(1, polls)
		assert.are.same({ 1000 }, delays)
		flush(true)
		assert.are.equal(2, polls)
		assert.are.same({ 1000, 1000 }, delays)
	end)

	it("slows down to 5 s when no window shows the chat", function()
		state.visible = false
		scheduler.kick("a")
		assert.are.same({ 5000 }, delays)
	end)

	it("stops requesting once the bot is idle", function()
		scheduler.kick("a")
		state.active = false
		flush(true)
		assert.are.equal(2, polls)
		assert.are.same({ 1000 }, delays)
		flush(true)
		assert.are.equal(2, polls)
	end)

	it("restarts on a kick after it stopped", function()
		state.active = false
		scheduler.kick("a")
		assert.are.equal(1, polls)
		assert.are.same({}, delays)
		state.active = true
		scheduler.kick("a")
		assert.are.equal(2, polls)
		assert.are.same({ 1000 }, delays)
	end)

	it("never runs two reads at once", function()
		state.hold = true
		scheduler.kick("a")
		scheduler.kick("a")
		scheduler.kick("a")
		assert.are.equal(1, polls)
		state.hold = false
		state.release()
		assert.are.same({ 1000 }, delays)
	end)

	it("drops a timer that fires after the watch was stopped", function()
		scheduler.kick("a")
		scheduler.stop("a")
		flush(true)
		assert.are.equal(1, polls)
		assert.is_false(scheduler.watching("a"))
	end)

	it("ignores a kick for an unknown chat", function()
		scheduler.kick("unknown")
		assert.are.equal(0, polls)
	end)
end)
