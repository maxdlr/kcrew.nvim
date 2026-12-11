local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.core.connection", function()
	local connection, instance, bus, notified, restore, health

	before_each(function()
		vim.env.KIROCREW_PORT = "5476"
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		connection = require("kcrew.core.connection")
		instance = require("kcrew.api.instance")
		bus = require("kcrew.core.bus")
		connection.reset()
		bus.reset()
		health = { version = "0.15.0" }
		instance.probe = function(cb)
			if health.err then
				return cb(nil, health.err)
			end
			cb({ version = health.version, edition = "oss", id = "gw" })
		end
		instance.authenticate = function(cb)
			if health.auth_err then
				return cb(nil, health.auth_err)
			end
			cb(true)
		end
		notified, restore = helpers.capture_notifications()
	end)

	after_each(function()
		restore()
	end)

	---@param opts table?
	---@return KcrewConnectionSnapshot
	local function connect(opts)
		local snapshot
		connection.connect(function(s)
			snapshot = s
		end, opts)
		support.wait(function()
			return snapshot ~= nil
		end)
		return snapshot
	end

	it("starts offline and says it was never connected", function()
		assert.are.equal("offline", connection.state())
		assert.is_truthy(connection.describe():find("not connected yet", 1, true))
	end)

	it("goes online on a tested gateway", function()
		local snapshot = connect()
		assert.are.equal("online", snapshot.state)
		assert.are.equal("0.15.0", snapshot.instance.version)
		assert.are.equal(5476, snapshot.port)
		assert.are.equal(1, #notified)
		assert.is_truthy(notified[1].message:find("Online · Kiro Crew 0.15.0 · port 5476", 1, true))
		assert.are.equal(vim.log.levels.INFO, notified[1].level)
	end)

	it("goes offline when the gateway is unreachable, naming the address and the fix", function()
		health.err = support.err("E_OFFLINE")
		local snapshot = connect()
		assert.are.equal("offline", snapshot.state)
		assert.is_truthy(snapshot.reason:find("127.0.0.1:5476", 1, true))
		assert.is_truthy(snapshot.reason:find("start the Kiro Crew app", 1, true))
		assert.are.equal(1, #notified)
		assert.are.equal(vim.log.levels.WARN, notified[1].level)
	end)

	it("says it is not a Kiro Crew gateway when something else answers", function()
		health.err = require("kcrew.gateway.errors").new("E_PROTOCOL", "Gateway", "not kirocrew")
		local snapshot = connect()
		assert.is_truthy(snapshot.reason:find("not a Kiro Crew gateway", 1, true))
	end)

	it("notifies once per state change, not once per attempt", function()
		health.err = support.err("E_OFFLINE")
		connect()
		connect()
		connect()
		assert.are.equal(1, #notified)
		health.err = nil
		connect()
		assert.are.equal(2, #notified)
		connect()
		assert.are.equal(2, #notified)
	end)

	it("stays quiet in silent mode", function()
		connect({ silent = true })
		assert.are.equal(0, #notified)
		assert.are.equal("online", connection.state())
	end)

	it("goes read-only on an older gateway", function()
		health.version = "0.9.0"
		local snapshot = connect()
		assert.are.equal("online_readonly", snapshot.state)
		assert.is_truthy(snapshot.reason:find("not supported", 1, true))
		assert.is_truthy(snapshot.reason:find("0.15", 1, true))
		assert.are.equal(vim.log.levels.WARN, notified[1].level)
	end)

	it("goes read-only on another major version", function()
		health.version = "1.0.0"
		assert.are.equal("online_readonly", connect().state)
	end)

	it("goes read-only on an unreadable version", function()
		health.version = "banana"
		assert.are.equal("online_readonly", connect().state)
	end)

	it("stays online on a newer gateway and warns once per version", function()
		health.version = "0.16.2"
		local snapshot = connect()
		assert.are.equal("online", snapshot.state)
		local warnings = vim.tbl_filter(function(n)
			return n.title == "Kcrew · Version"
		end, notified)
		assert.are.equal(1, #warnings)
		connect()
		warnings = vim.tbl_filter(function(n)
			return n.title == "Kcrew · Version"
		end, notified)
		assert.are.equal(1, #warnings)
		assert.is_truthy(connection.describe():find("newer than the tested series", 1, true))
	end)

	it("goes offline with the CLI message when no token can be issued", function()
		health.auth_err = support.err("E_CLI", "`kirocrew` not found in PATH; set `kirocrew_bin` in setup()")
		local snapshot = connect()
		assert.are.equal("offline", snapshot.state)
		assert.is_truthy(snapshot.reason:find("kirocrew_bin", 1, true))
	end)

	it("goes offline with the gateway's message when the token is rejected", function()
		health.auth_err = support.err("E_AUTH", "the gateway rejected the token")
		local snapshot = connect()
		assert.are.equal("offline", snapshot.state)
		assert.is_truthy(snapshot.reason:find("rejected the token", 1, true))
	end)

	it("runs a single probe for concurrent connects and answers every caller", function()
		local probes, pending = 0, nil
		instance.probe = function(cb)
			probes = probes + 1
			pending = cb
		end
		local answers = {}
		for _ = 1, 3 do
			connection.connect(function(s)
				table.insert(answers, s.state)
			end)
		end
		assert.are.equal(1, probes)
		pending({ version = "0.15.0", edition = "oss", id = "gw" })
		support.wait(function()
			return #answers == 3
		end)
		assert.are.same({ "online", "online", "online" }, answers)
	end)

	it("publishes the transitions on the bus", function()
		local seen = {}
		bus.on("connection:state", function(snapshot)
			table.insert(seen, snapshot.state)
		end)
		connect()
		assert.are.same({ "authenticating", "online" }, seen)
	end)
end)
