local helpers = require("tests.helpers")

describe("kcrew.core.presence", function()
	local presence, bots, bus, connection, chats, notified, restore, clock

	---@param slug string
	---@param state string
	---@param extra table?
	local function bot(slug, state, extra)
		return vim.tbl_extend("force", { slug = slug, display = slug:upper(), state = state, unread = false }, extra or {})
	end

	---@param list table[]
	local function publish(list)
		bots.list = function()
			return list
		end
		bus.emit("bots:updated", list)
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		presence = require("kcrew.core.presence")
		bots = require("kcrew.core.bots")
		bus = require("kcrew.core.bus")
		connection = require("kcrew.core.connection")
		chats = require("kcrew.core.chats")
		presence.reset()
		bus.reset()
		clock = 1000
		presence.now = function()
			return clock
		end
		connection.state = function()
			return "online"
		end
		notified, restore = helpers.capture_notifications()
		presence.start()
	end)

	after_each(function()
		restore()
	end)

	describe("statusline", function()
		it("is empty when everything is calm", function()
			publish({ bot("a", "idle"), bot("b", "idle") })
			assert.are.equal("", presence.statusline())
		end)

		it("counts busy bots, approvals, questions and unread chats", function()
			publish({
				bot("a", "busy"),
				bot("b", "approval"),
				bot("c", "question"),
				bot("d", "idle", { unread = true }),
				bot("e", "busy"),
			})
			assert.are.equal("kcrew ● 2 busy ! 1 ? 1 ✉ 1", presence.statusline())
		end)

		it("shows a cross when the gateway is offline", function()
			connection.state = function()
				return "offline"
			end
			assert.are.equal("kcrew ✗", presence.statusline())
		end)
	end)

	describe("notifications", function()
		it("says nothing for the first snapshot of the roster", function()
			publish({ bot("a", "approval") })
			assert.are.same({}, notified)
		end)

		it("announces one approval, without repeating it at each update", function()
			publish({ bot("a", "idle") })
			publish({ bot("a", "approval") })
			publish({ bot("a", "approval") })
			publish({ bot("a", "approval", { unread = true }) })
			assert.are.equal(1, #notified)
			assert.are.equal("A is waiting for your approval.", notified[1].message)
		end)

		it("announces a question", function()
			publish({ bot("a", "idle") })
			publish({ bot("a", "question") })
			assert.are.equal("A has a question for you.", notified[1].message)
		end)

		it("holds back the same notification inside the anti-spam window, then allows it", function()
			publish({ bot("a", "idle") })
			publish({ bot("a", "approval") })
			publish({ bot("a", "idle") })
			publish({ bot("a", "approval") })
			assert.are.equal(1, #notified)
			clock = clock + presence.SPAM_WINDOW_S + 1
			publish({ bot("a", "idle") })
			publish({ bot("a", "approval") })
			assert.are.equal(2, #notified)
		end)

		it("honours the options per kind", function()
			require("kcrew.config").get().notify.approval = false
			publish({ bot("a", "idle") })
			publish({ bot("a", "approval") })
			assert.are.same({}, notified)
		end)

		it("announces a reply only when the chat is not on screen", function()
			publish({ bot("mate", "idle") })
			local chat = chats.get("mate")
			chat.visible = function()
				return true
			end
			bus.emit("chat:done", "mate")
			assert.are.same({}, notified)
			chat.visible = function()
				return false
			end
			bus.emit("chat:done", "mate")
			assert.are.equal(1, #notified)
			assert.are.equal("MATE replied.", notified[1].message)
		end)

		it("never puts message content in a notification", function()
			publish({ bot("mate", "idle") })
			chats.get("mate").messages = { { id = "1", role = "assistant", text = "SECRET reply text" } }
			bus.emit("chat:done", "mate")
			for _, entry in ipairs(notified) do
				assert.is_nil(entry.message:find("SECRET", 1, true))
			end
		end)

		it("warns once when live updates are down, and once when they are back", function()
			bus.emit("live:state", "degraded", "reconnecting")
			bus.emit("live:state", "degraded", "degraded")
			assert.are.equal(1, #notified)
			clock = clock + 100
			bus.emit("live:state", "open", "degraded")
			assert.are.equal(2, #notified)
		end)
	end)

	describe("mute", function()
		it("silences the toasts for a while, then lifts by itself, without touching the statusline", function()
			presence.mute(1800)
			publish({ bot("a", "idle") })
			publish({ bot("a", "approval") })
			assert.are.same({}, notified)
			assert.are.equal("kcrew ! 1", presence.statusline())
			clock = clock + 1801
			publish({ bot("a", "idle") })
			publish({ bot("a", "question") })
			assert.are.equal(1, #notified)
		end)

		it("is lifted by `off` and by a zero duration", function()
			presence.mute(60)
			presence.mute(0)
			assert.is_false(presence.muted())
		end)

		it("follows the notify.mute option", function()
			require("kcrew.config").get().notify.mute = true
			assert.is_true(presence.muted())
		end)

		it("parses durations", function()
			assert.are.equal(1800, presence.parse_duration("30m"))
			assert.are.equal(7200, presence.parse_duration("2h"))
			assert.are.equal(45, presence.parse_duration("45s"))
			assert.are.equal(0, presence.parse_duration("off"))
			local seconds, err = presence.parse_duration("soon")
			assert.is_nil(seconds)
			assert.is_truthy(err)
		end)

		it("is driven by :Kcrew mute", function()
			vim.g.loaded_kcrew = nil
			pcall(vim.api.nvim_del_user_command, "Kcrew")
			vim.cmd("runtime plugin/kcrew.lua")
			vim.cmd("Kcrew mute 30m")
			assert.is_true(presence.muted())
			assert.is_truthy(notified[#notified].message:find("muted for 30m", 1, true))
			vim.cmd("Kcrew mute 10x")
			assert.is_truthy(notified[#notified].message:find("expected a duration", 1, true))
			vim.cmd("Kcrew mute off")
			assert.is_false(presence.muted())
		end)
	end)

	it("exposes the statusline and the title through the main module", function()
		publish({ bot("a", "busy") })
		assert.are.equal("kcrew ● 1 busy", require("kcrew").statusline())
		assert.are.equal("", require("kcrew").title())
	end)

	it("adds the running conversations to the statusline, with or without other counts", function()
		local sessions = require("kcrew.core.sessions")
		sessions.apply_slots({ ["chat-1"] = { running = true, dm = false } })
		assert.is_truthy(require("kcrew").statusline():find("^kcrew .* 1 running$"))
		publish({ bot("a", "busy") })
		assert.is_truthy(require("kcrew").statusline():find("^kcrew ● 1 busy .* 1 running$"))
		sessions.reset()
	end)
end)
