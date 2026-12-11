local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.core.starter", function()
	local starter, instance, app, notified, restore, state, launches

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		starter = require("kcrew.core.starter")
		instance = require("kcrew.api.instance")
		app = require("kcrew.api.app")
		starter.reset()
		starter.INTERVAL_MS = 1
		state = { err = support.err("E_OFFLINE"), probes = 0, up_after = 2 }
		launches = 0
		instance.probe = function(cb)
			state.probes = state.probes + 1
			if state.launched and state.probes >= state.up_after then
				state.err = nil
			end
			if state.err then
				return cb(nil, state.err)
			end
			cb({ version = "0.15.0", edition = "oss", id = "gw" })
		end
		app.launch = function(cb)
			launches = launches + 1
			state.launched = true
			state.probes = 0
			cb(state.launch_err == nil, state.launch_err)
		end
		notified, restore = helpers.capture_notifications()
	end)

	after_each(function()
		restore()
	end)

	---@return boolean
	local function ensure()
		local done = false
		starter.ensure(function()
			done = true
		end)
		support.wait(function()
			return done
		end)
		return done
	end

	it("does nothing when the gateway answers", function()
		state.err = nil
		ensure()
		assert.are.equal(0, launches)
		assert.are.equal(0, #notified)
	end)

	it("starts the app when the gateway is unreachable and waits until it answers", function()
		ensure()
		assert.are.equal(1, launches)
		assert.is_true(state.probes >= 2)
		assert.is_truthy(notified[#notified].message:find("is up", 1, true))
	end)

	it("does not start the app when something else is wrong with the gateway", function()
		state.err = support.err("E_PROTOCOL")
		ensure()
		assert.are.equal(0, launches)
	end)

	it("does not start the app when autostart is off", function()
		require("kcrew.config").setup({ app = { autostart = false } })
		ensure()
		assert.are.equal(0, launches)
	end)

	it("gives up after the timeout and still runs the callback", function()
		state.up_after = math.huge
		require("kcrew.config").setup({ app = { start_timeout_ms = 3000 } })
		starter.INTERVAL_MS = 1000
		starter.defer = function(fn)
			fn()
		end
		ensure()
		assert.are.equal(1, launches)
		assert.are.equal(vim.log.levels.WARN, notified[#notified].level)
	end)

	it("reports a launch failure and still runs the callback", function()
		state.launch_err = support.err("E_CLI", "the app could not be started")
		ensure()
		assert.are.equal(1, launches)
		assert.are.equal(vim.log.levels.WARN, notified[#notified].level)
	end)

	it("starts the app once for concurrent requests", function()
		local finished = 0
		for _ = 1, 3 do
			starter.ensure(function()
				finished = finished + 1
			end)
		end
		support.wait(function()
			return finished == 3
		end)
		assert.are.equal(1, launches)
	end)
end)
