local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.core.bots", function()
	local bots, connection, members, app, bus, listed

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		bots = require("kcrew.core.bots")
		connection = require("kcrew.core.connection")
		members = require("kcrew.api.members")
		app = require("kcrew.api.app")
		bus = require("kcrew.core.bus")
		bots.reset()
		connection.reset()
		bus.reset()
		listed = { { slug = "a", display = "A", state = "idle" } }
		members.list = function(cb)
			if listed.err then
				return cb(nil, listed.err)
			end
			cb(listed)
		end
	end)

	---@return KcrewBot[]? list
	---@return string? message
	local function refresh()
		local done, list, message = false, nil, nil
		bots.refresh(function(l, m)
			done, list, message = true, l, m
		end)
		support.wait(function()
			return done
		end)
		return list, message
	end

	it("starts empty", function()
		assert.are.same({}, bots.list())
		assert.is_nil(bots.loaded_at())
	end)

	it("connects first when it is offline, then loads", function()
		local connected = 0
		connection.connect = function(cb)
			connected = connected + 1
			cb({ state = "online" })
		end
		local list = refresh()
		assert.are.equal(1, connected)
		assert.are.equal("a", list[1].slug)
		assert.are.equal("a", bots.list()[1].slug)
		assert.is_truthy(bots.loaded_at())
	end)

	it("loads straight away when already online", function()
		connection.connect = function()
			error("must not reconnect")
		end
		connection.state = function()
			return "online"
		end
		assert.are.equal("a", refresh()[1].slug)
	end)

	it("still lists in read-only mode", function()
		connection.state = function()
			return "online_readonly"
		end
		assert.are.equal("a", refresh()[1].slug)
	end)

	it("returns the reason when the gateway is offline, and keeps the previous list", function()
		connection.connect = function(cb)
			cb({ state = "offline", reason = "gateway unreachable" })
		end
		connection.describe = function()
			return "Offline · gateway unreachable", vim.log.levels.WARN
		end
		bots.refresh(function() end)
		local list, message = refresh()
		assert.is_nil(list)
		assert.are.equal("Offline · gateway unreachable", message)
	end)

	it("returns the API message and keeps the previous list on a load error", function()
		connection.state = function()
			return "online"
		end
		refresh()
		listed = { err = support.err("E_TIMEOUT", "the gateway did not answer in time") }
		local list, message = refresh()
		assert.is_nil(list)
		assert.is_truthy(message:find("did not answer", 1, true))
		assert.are.equal("a", bots.list()[1].slug)
	end)

	it("announces the new list on the bus", function()
		connection.state = function()
			return "online"
		end
		local seen
		bus.on("bots:updated", function(list)
			seen = list
		end)
		refresh()
		assert.are.equal("a", seen[1].slug)
	end)

	it("opens a bot in the app by its name", function()
		local captured
		app.open_member = function(name, cb)
			captured = name
			cb(true)
		end
		local done, ok = false, nil
		bots.open_in_app({ name = "member-x" }, function(o)
			done, ok = true, o
		end)
		assert.is_true(done)
		assert.is_true(ok)
		assert.are.equal("member-x", captured)
	end)

	it("hands the error message of the app to the caller", function()
		app.open_member = function(_, cb)
			cb(nil, support.err("E_CLI", "no chat yet"))
		end
		local message
		bots.open_in_app({}, function(_, m)
			message = m
		end)
		assert.are.equal("no chat yet", message)
	end)

	describe("navigation", function()
		before_each(function()
			connection.state = function()
				return "online"
			end
		end)

		local function load(list)
			listed = list
			refresh()
		end

		local function bot(slug, extra)
			return vim.tbl_extend("force", { slug = slug, display = slug, state = "idle", unread = false }, extra or {})
		end

		it("orders the bots by display name, whatever their activity", function()
			load({ bot("c"), bot("A"), bot("b") })
			assert.are.same(
				{ "A", "b", "c" },
				vim.tbl_map(function(b)
					return b.slug
				end, bots.ordered())
			)
		end)

		it("goes to the next and previous bot, wrapping around", function()
			load({ bot("a"), bot("b"), bot("c") })
			assert.are.equal("b", bots.neighbor("a", 1).slug)
			assert.are.equal("a", bots.neighbor("c", 1).slug)
			assert.are.equal("c", bots.neighbor("a", -1).slug)
		end)

		it("starts from the ends when the current bot is unknown", function()
			load({ bot("a"), bot("b") })
			assert.are.equal("a", bots.neighbor(nil, 1).slug)
			assert.are.equal("b", bots.neighbor("zzz", -1).slug)
		end)

		it("has no neighbor when there is a single bot", function()
			load({ bot("a") })
			assert.is_nil(bots.neighbor("a", 1))
		end)

		it("finds the next bot that waits for the user, starting after the current one", function()
			load({ bot("a", { unread = true }), bot("b"), bot("c", { state = "approval" }), bot("d", { state = "busy" }) })
			assert.are.equal("c", bots.next_waiting("a").slug)
			assert.are.equal("a", bots.next_waiting("c").slug)
			assert.are.equal("c", bots.next_waiting("b").slug)
		end)

		it("counts a question and an unread message as waiting, but not a busy bot", function()
			load({ bot("a"), bot("b", { state = "question" }), bot("c", { state = "busy" }) })
			assert.are.equal("b", bots.next_waiting("a").slug)
			assert.is_nil(bots.next_waiting("b"))
		end)

		it("returns nothing when nobody waits", function()
			load({ bot("a"), bot("b") })
			assert.is_nil(bots.next_waiting("a"))
		end)
	end)
end)
