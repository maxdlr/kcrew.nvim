local helpers = require("tests.helpers")
local support = require("tests.support")

describe("running indicator", function()
	local sessions, activity, kcrew

	---@param fields table?
	---@return KcrewSlotState
	local function slot(fields)
		return vim.tbl_extend("force", {
			running = true,
			dm = false,
			pending_approval = false,
			needs_input = false,
			unread = false,
			title = "",
		}, fields or {})
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		require("kcrew.config").get().style.icons = "ascii"
		sessions = require("kcrew.core.sessions")
		activity = require("kcrew.ui.activity")
		kcrew = require("kcrew")
		sessions.reset()
		activity.reset()
	end)

	describe("long form", function()
		it("is empty when nothing runs", function()
			assert.are.equal("", activity.running_text())
			assert.are.equal("", activity.running_short())
		end)

		it("shows the title, the step and the elapsed time of one session", function()
			sessions.apply_slots({ a = slot({ title = "fixes cleanup", started = os.time() - 72 }) })
			sessions.note("a", "tool", { id = "t1", title = "Run tests" })
			assert.is_truthy(activity.running_text():find("^[|/\\-] 1 running  fixes cleanup: Run tests 1m1[23]s$"))
		end)

		it("lists three sessions, the oldest turn first", function()
			local now = os.time()
			sessions.apply_slots({
				c = slot({ title = "third", started = now - 5 }),
				a = slot({ title = "first", started = now - 90 }),
				b = slot({ title = "second", started = now - 20 }),
			})
			sessions.note("b", "status", "Thinking…")
			sessions.note("c", "writing")
			local text = activity.running_text()
			assert.is_truthy(text:find("3 running  first 1m30s | second: Thinking 20s | third: writing 5s", 1, true))
		end)

		it("shows only the title when the step is unknown, and the step when the title is", function()
			sessions.apply_slots({ a = slot({ title = "only title" }), b = slot({}) })
			sessions.note("b", "status", "Thinking…")
			assert.is_truthy(activity.running_text():find("2 running  only title | Thinking$"))
		end)

		it("shows the count alone when nothing else is known", function()
			sessions.apply_slots({ a = slot(), b = slot() })
			assert.is_truthy(activity.running_text():find("^[|/\\-] 2 running$"))
		end)

		it("says what waits for the user over the tool", function()
			sessions.apply_slots({ a = slot({ title = "t", pending_approval = true }) })
			sessions.note("a", "tool", { id = "t1", title = "ls" })
			assert.is_truthy(activity.running_text():find("t: needs approval", 1, true))
		end)

		describe("fitting the width", function()
			local function three()
				local now = os.time()
				sessions.apply_slots({
					a = slot({ title = "fixes parser cleanup", started = now - 72 }),
					b = slot({ title = "research", started = now - 50 }),
					c = slot({ title = "release notes draft", started = now - 20 }),
				})
				sessions.note("a", "tool", { id = "t", title = "Run the whole test suite" })
				sessions.note("b", "status", "Thinking…")
				sessions.note("c", "writing")
			end

			it("drops the elapsed time first", function()
				three()
				local full = activity.running_text()
				assert.is_truthy(full:find("1m12s", 1, true))
				local text = activity.running_text(vim.fn.strdisplaywidth(full) - 1)
				assert.is_nil(text:find("%d+s"))
				assert.is_truthy(text:find("fixes parser cleanup", 1, true))
			end)

			it("shortens the titles next", function()
				three()
				local text = activity.running_text(100)
				assert.is_true(vim.fn.strdisplaywidth(text) <= 100)
				assert.is_truthy(text:find("3 running", 1, true))
				assert.is_nil(text:find("more", 1, true))
				assert.is_nil(text:find("fixes parser cleanup", 1, true))
			end)

			it("shows +N more at last, and the count alone when even that does not fit", function()
				three()
				local text = activity.running_text(50)
				assert.is_true(vim.fn.strdisplaywidth(text) <= 50)
				assert.is_truthy(text:find("%+%d more"))
				assert.is_truthy(activity.running_text(5):find("^[|/\\-] 3 running$"))
			end)
		end)
	end)

	describe("short form", function()
		it("keeps the count and the step of the first session, in the statusline and the title", function()
			sessions.apply_slots({
				a = slot({ title = "a long title that must not show", started = os.time() - 60 }),
				b = slot({ title = "b", started = os.time() - 10 }),
			})
			sessions.note("a", "tool", { id = "t1", title = "Run tests" })
			local short = activity.running_short()
			assert.is_truthy(short:find("^[|/\\-] 2 running: Run tests$"))
			assert.is_truthy(kcrew.statusline():find("^kcrew .* 2 running: Run tests$"))
			assert.is_truthy(kcrew.title():find("2 running: Run tests$"))
			assert.is_nil(short:find("long title", 1, true))
		end)
	end)

	describe("steps", function()
		it("follows a tool until it returns, then falls back to the status", function()
			sessions.apply_slots({ a = slot({ title = "t" }) })
			sessions.note("a", "status", "Thinking…")
			sessions.note("a", "tool", { id = "t1", title = "Run tests" })
			assert.is_truthy(activity.running_text():find("t: Run tests", 1, true))
			sessions.note("a", "tool_done", "other")
			assert.is_truthy(activity.running_text():find("t: Run tests", 1, true))
			sessions.note("a", "tool_done", "t1")
			assert.is_truthy(activity.running_text():find("t: Thinking", 1, true))
		end)

		it("forgets the step when the turn ends", function()
			sessions.apply_slots({ a = slot({ title = "t" }) })
			sessions.note("a", "tool", { id = "t1", title = "Run tests" })
			sessions.note("a", "done")
			assert.is_nil(activity.running_text():find("Run tests", 1, true))
			sessions.note("a", "tool", { id = "t2", title = "Other" })
			sessions.apply_slots({ a = slot({ running = false }) })
			sessions.apply_slots({ a = slot({ title = "t" }) })
			assert.is_nil(activity.running_text():find("Other", 1, true))
		end)

		it("does not list a bot's own chat", function()
			sessions.apply_slots({ a = slot({ title = "dm", dm = true }) })
			assert.are.equal("", activity.running_text())
		end)
	end)

	describe("slot rows", function()
		it("carry the title and the start of the turn", function()
			local slots = require("kcrew.api.members").decode_slots({
				{ key = "k", title = "Work", running = true, run_started_ts = 1796993631.088, unread_ts = "" },
				{ key = "i", title = "Idle", running = false, run_started_ts = 1796993631.088, unread_ts = "" },
			})
			assert.are.equal("Work", slots.k.title)
			assert.are.equal(1796993631, slots.k.started)
			assert.is_nil(slots.i.started)
		end)
	end)

	describe("frames", function()
		local fake = require("tests.fake_ws_server")
		local server, live, synced

		before_each(function()
			server = fake.start()
			require("kcrew.gateway.endpoint").getenv = function()
				return tostring(server.port)
			end
			local auth = require("kcrew.gateway.auth")
			auth.ensure = function(cb)
				cb(true)
			end
			auth.headers = function()
				return {}
			end
			require("kcrew.core.connection").state = function()
				return "online"
			end
			local chats = require("kcrew.core.chats")
			chats.reset()
			chats.refresh = function(_, cb)
				cb()
			end
			chats.sync_pending = function() end
			require("kcrew.core.bots").refresh = function(cb)
				cb({})
			end
			synced = 0
			sessions.sync_running = function(cb)
				synced = synced + 1
				if cb then
					cb()
				end
			end
			live = require("kcrew.core.live")
			live.stop()
		end)

		after_each(function()
			live.stop()
			server.stop()
		end)

		it("update the step of a session that is not open, with no further read", function()
			live.ensure()
			support.wait(function()
				return live.is_open()
			end)
			local reads = synced
			sessions.apply_slots({ ["chat-9"] = slot({ title = "research", started = os.time() - 30 }) })
			server.send_text(vim.json.encode({ type = "chat_status", data = { slot = "chat-9", status = "Thinking…" } }))
			support.wait(function()
				return activity.running_text():find("research: Thinking", 1, true) ~= nil
			end)
			server.send_text(
				vim.json.encode({ type = "tool_call", data = { slot = "chat-9", tool = "Run tests", tool_call_id = "t1" } })
			)
			support.wait(function()
				return activity.running_text():find("research: Run tests", 1, true) ~= nil
			end)
			server.send_text(vim.json.encode({ type = "chat_done", data = { slot = "chat-9" } }))
			support.wait(function()
				return activity.running_text():find("Run tests", 1, true) == nil
			end)
			assert.are.equal(reads, synced)
		end)
	end)
end)
