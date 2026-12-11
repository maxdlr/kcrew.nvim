local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.core.sessions", function()
	local sessions, api, connection, bus, notified, restore

	---@param key string
	---@param extra table?
	---@return KcrewSession
	local function session(key, extra)
		return vim.tbl_extend("force", {
			key = key,
			title = key,
			agent = "kirocrew",
			agent_kind = "template",
			model = "auto",
			state = "idle",
			unread = false,
			last_message = "",
			last_active = 100,
			history_key = "dashboard:" .. key,
			forked_from = "",
		}, extra or {})
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		sessions = require("kcrew.core.sessions")
		api = require("kcrew.api.sessions")
		connection = require("kcrew.core.connection")
		bus = require("kcrew.core.bus")
		bus.reset()
		sessions.reset()
		connection.state = function()
			return "online"
		end
		notified, restore = helpers.capture_notifications()
	end)

	after_each(function()
		restore()
	end)

	it("refreshes from the gateway and tells the listeners", function()
		api.list = function(cb)
			cb({ session("chat-1"), session("chat-2") })
		end
		local updated = 0
		bus.on("sessions:updated", function()
			updated = updated + 1
		end)
		local list
		sessions.refresh(function(value)
			list = value
		end)
		assert.are.equal(2, #list)
		assert.are.equal(2, #sessions.list())
		assert.are.equal(1, updated)
	end)

	it("reports why it cannot refresh when the gateway is unreachable", function()
		connection.state = function()
			return "offline"
		end
		connection.connect = function(cb)
			cb({ state = "offline" })
		end
		local message
		sessions.refresh(function(_, reason)
			message = reason
		end)
		assert.is_truthy(message)
	end)

	it("puts what waits for the user first, then the most recent", function()
		api.list = function(cb)
			cb({
				session("old", { last_active = 10 }),
				session("recent", { last_active = 90 }),
				session("asks", { state = "approval", last_active = 1 }),
				session("busy", { state = "busy", last_active = 5 }),
			})
		end
		sessions.refresh(function() end)
		local keys = vim.tbl_map(function(s)
			return s.key
		end, sessions.ordered())
		assert.are.same({ "asks", "busy", "recent", "old" }, keys)
	end)

	it("follows the state frames of the gateway", function()
		api.list = function(cb)
			cb({ session("chat-1") })
		end
		sessions.refresh(function() end)
		sessions.apply_slots({
			["chat-1"] = { running = true, pending_approval = false, needs_input = false, unread = true },
		})
		assert.are.equal("busy", sessions.get("chat-1").state)
		assert.is_true(sessions.get("chat-1").unread)
		sessions.mark_read("chat-1")
		assert.is_false(sessions.get("chat-1").unread)
	end)

	describe("running conversations", function()
		---@param running boolean
		---@param dm boolean?
		---@return KcrewSlotState
		local function slot(running, dm)
			return { running = running, dm = dm or false, pending_approval = false, needs_input = false, unread = false }
		end

		it("counts the conversations with a turn in progress, not the bots' own chats", function()
			sessions.apply_slots({ a = slot(true), b = slot(true), c = slot(false), d = slot(true, true) })
			assert.are.equal(2, sessions.running_count())
		end)

		it("tells the listeners only when the count changes", function()
			local seen = {}
			bus.on("sessions:running", function(count)
				table.insert(seen, count)
			end)
			sessions.apply_slots({ a = slot(true) })
			sessions.apply_slots({ a = slot(true) })
			sessions.apply_slots({ a = slot(false) })
			assert.are.same({ 1, 0 }, seen)
		end)

		it("reads the slot list on demand, and forgets the count when it cannot", function()
			local members = require("kcrew.api.members")
			members.slots = function(cb)
				cb({ a = slot(true) })
			end
			local done = 0
			sessions.sync_running(function()
				done = done + 1
			end)
			assert.are.equal(1, sessions.running_count())
			members.slots = function(cb)
				cb(nil, support.err("E_OFFLINE"))
			end
			sessions.sync_running()
			assert.are.equal(0, sessions.running_count())
			assert.are.equal(1, done)
		end)
	end)

	it("renames in the store and tells the chat windows", function()
		api.list = function(cb)
			cb({ session("chat-1") })
		end
		sessions.refresh(function() end)
		api.rename = function(_, title, cb)
			cb(title)
		end
		local renamed
		bus.on("session:title", function(key)
			renamed = key
		end)
		sessions.rename("chat-1", "New title", function() end)
		assert.are.equal("New title", sessions.title("chat-1"))
		assert.are.equal("chat-1", renamed)
	end)

	it("remembers the last closed conversation and reopens it once", function()
		api.list = function(cb)
			cb({ session("chat-1", { title = "Plan" }) })
		end
		sessions.refresh(function() end)
		api.close = function(_, cb)
			cb(true)
		end
		local closed_key
		bus.on("session:closed", function(key)
			closed_key = key
		end)
		sessions.close("chat-1", function() end)
		assert.are.equal("chat-1", closed_key)
		assert.is_nil(sessions.get("chat-1"))
		assert.are.same({ key = "chat-1", history_key = "dashboard:chat-1", title = "Plan" }, sessions.last_closed())
		local resumed
		api.resume = function(key, history_key, title, cb)
			resumed = { key, history_key, title }
			cb(true)
		end
		sessions.resume(function() end)
		assert.are.same({ "chat-1", "dashboard:chat-1", "Plan" }, resumed)
		assert.is_nil(sessions.last_closed())
		local _, message
		sessions.resume(function(value, m)
			_, message = value, m
		end)
		assert.is_truthy(message:find("No conversation was closed", 1, true))
	end)

	it("keeps the conversation in the store when the gateway refuses to close it", function()
		api.list = function(cb)
			cb({ session("chat-1") })
		end
		sessions.refresh(function() end)
		api.close = function(_, cb)
			cb(nil, support.err("E_PROTOCOL", "refused"))
		end
		local message
		sessions.close("chat-1", function(_, m)
			message = m
		end)
		assert.are.equal("refused", message)
		assert.is_truthy(sessions.get("chat-1"))
		assert.is_nil(sessions.last_closed())
	end)

	it("adds a created conversation to the list", function()
		api.create = function(_, cb)
			cb(session("chat-9"))
		end
		local created
		sessions.create({}, function(value)
			created = value
		end)
		assert.are.equal("chat-9", created.key)
		assert.is_truthy(sessions.get("chat-9"))
	end)
end)

describe("kcrew.ui.sessions", function()
	local ui, sessions, api, items_of

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		ui = require("kcrew.ui.sessions")
		sessions = require("kcrew.core.sessions")
		api = require("kcrew.api.sessions")
		sessions.reset()
		items_of = function(items)
			return vim.tbl_map(function(item)
				return item.label
			end, require("tests.helpers").pickable(items))
		end
	end)

	it("lists the default agent first, then the agents of the gateway", function()
		local agents = api.decode_agents(support.json_fixture("agents.json"))
		local labels = items_of(ui.agent_items(agents))
		assert.are.equal("Default agent", labels[1])
		assert.are.equal(#agents + 1, #labels)
	end)

	it("marks the current model and sends the picked one", function()
		local models = api.decode_models(support.json_fixture("models.json"))
		local picked
		local items = ui.model_items(models, "auto", function(model)
			picked = model.name
		end)
		assert.are.equal("current", items[1].desc)
		items[2].action()
		assert.are.equal(models[2].name, picked)
	end)

	it("offers Open, Rename, Change the model, Fork and Close for a conversation of the picker", function()
		local items = ui.menu_items({ key = "chat-1", title = "T", model = "auto" })
		assert.are.same({ "Open", "Rename", "Change the model", "Fork the conversation", "Close" }, items_of(items))
	end)

	it("describes a search hit by author, date and text", function()
		local segments = ui.format_hit({ index = 1, role = "assistant", snippet = "a  b\nc", ts = 0 })
		assert.are.equal("Bot ", segments[1][1]:gsub("%s+$", " "))
		assert.are.equal("a b c", segments[3][1])
	end)
end)

describe("kcrew.ui.chats", function()
	local ui

	before_each(function()
		helpers.unload({ "kcrew" })
		ui = require("kcrew.ui.chats")
		ui.now = function()
			return 1000
		end
	end)

	it("builds one item per conversation, matched on title, agent and last message", function()
		local items = ui.to_items({
			{
				key = "chat-1",
				title = "Plan",
				agent = "mate",
				last_message = "hello",
				state = "idle",
				unread = false,
				model = "auto",
			},
		})
		assert.are.equal(1, #items)
		assert.is_truthy(items[1].text:find("Plan", 1, true))
		assert.is_truthy(items[1].text:find("hello", 1, true))
	end)

	it("shows the unread mark, the state in words and the age", function()
		local segments = ui.format({
			session = {
				key = "chat-1",
				title = "Plan",
				agent = "mate",
				model = "auto",
				state = "approval",
				unread = true,
				last_active = 940,
			},
		})
		assert.are.equal("● ", segments[1][1])
		assert.is_truthy(segments[3][1]:find("approval", 1, true))
		assert.are.equal("1 min", segments[6][1])
	end)
end)
