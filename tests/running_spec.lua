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

	---@return string All the lines of the strip, for every chat
	local function lines()
		return table.concat(activity.running_lines(nil, 200, activity.MAX_LINES), "\n")
	end

	describe("strip lines", function()
		it("are none when nothing runs", function()
			assert.are.same({}, activity.running_lines(nil, 200, 5))
			assert.are.equal("", activity.running_short())
		end)

		it("show the title, the step and the elapsed time of one session", function()
			sessions.apply_slots({ a = slot({ title = "fixes cleanup", started = os.time() - 72 }) })
			sessions.note("a", "tool", { id = "t1", title = "Run tests" })
			assert.is_truthy(lines():find("^ [|/\\-] fixes cleanup: Run tests 1m1[23]s$"))
		end)

		it("give one line per session, the oldest turn first", function()
			local now = os.time()
			sessions.apply_slots({
				c = slot({ title = "third", started = now - 5 }),
				a = slot({ title = "first", started = now - 90 }),
				b = slot({ title = "second", started = now - 20 }),
			})
			sessions.note("b", "status", "Thinking…")
			sessions.note("c", "writing")
			local shown = activity.running_lines(nil, 200, 5)
			assert.are.equal(3, #shown)
			assert.is_truthy(shown[1]:find("first 1m30s$"))
			assert.is_truthy(shown[2]:find("second: Thinking 20s$"))
			assert.is_truthy(shown[3]:find("third: writing 5s$"))
		end)

		it("keep five lines at most, the last one counting the rest", function()
			local rows = {}
			for index = 1, 7 do
				rows["k" .. index] = slot({ title = "s" .. index, started = os.time() - 100 + index })
			end
			sessions.apply_slots(rows)
			local shown = activity.running_lines(nil, 200, 5)
			assert.are.equal(5, #shown)
			assert.is_truthy(shown[4]:find("s4", 1, true))
			assert.is_truthy(shown[5]:find("+3 more running", 1, true))
		end)

		it("are cut to the width of the window", function()
			sessions.apply_slots({ a = slot({ title = string.rep("long ", 20) }) })
			for _, line in ipairs(activity.running_lines(nil, 30, 5)) do
				assert.is_true(vim.api.nvim_strwidth(line) <= 30, line)
			end
		end)

		it("list only the conversations a chat created, directly or through its workers", function()
			sessions.apply_slots({
				w1 = slot({ title = "worker of mate", created_by = "dm-mate" }),
				w2 = slot({ title = "worker of its worker", created_by = "w1" }),
				c1 = slot({ title = "worker of case", created_by = "dm-case" }),
				mine = slot({ title = "my own tab", created_by = "" }),
			})
			local text = table.concat(activity.running_lines("dm-mate", 200, 5), "\n")
			assert.is_truthy(text:find("worker of mate", 1, true))
			assert.is_truthy(text:find("worker of its worker", 1, true))
			assert.is_nil(text:find("case", 1, true))
			assert.is_nil(text:find("my own tab", 1, true))
		end)

		it("show what waits for the user over the tool", function()
			sessions.apply_slots({ a = slot({ title = "t", pending_approval = true }) })
			sessions.note("a", "tool", { id = "t1", title = "ls" })
			assert.is_truthy(lines():find("t: needs approval", 1, true))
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
			assert.is_truthy(lines():find("t: Run tests", 1, true))
			sessions.note("a", "tool_done", "other")
			assert.is_truthy(lines():find("t: Run tests", 1, true))
			sessions.note("a", "tool_done", "t1")
			assert.is_truthy(lines():find("t: Thinking", 1, true))
		end)

		it("forgets the step when the turn ends", function()
			sessions.apply_slots({ a = slot({ title = "t" }) })
			sessions.note("a", "tool", { id = "t1", title = "Run tests" })
			sessions.note("a", "done")
			assert.is_nil(lines():find("Run tests", 1, true))
			sessions.note("a", "tool", { id = "t2", title = "Other" })
			sessions.apply_slots({ a = slot({ running = false }) })
			sessions.apply_slots({ a = slot({ title = "t" }) })
			assert.is_nil(lines():find("Other", 1, true))
		end)

		it("does not list a bot's own chat", function()
			sessions.apply_slots({ a = slot({ title = "dm", dm = true }) })
			assert.are.equal("", lines())
		end)
	end)

	describe("slot rows", function()
		it("carry the title and the start of the turn", function()
			local slots = require("kcrew.api.members").decode_slots({
				{
					key = "k",
					title = "Work",
					running = true,
					run_started_ts = 1796993631.088,
					unread_ts = "",
					created_by = "member-mate.x",
				},
				{ key = "i", title = "Idle", running = false, run_started_ts = 1796993631.088, unread_ts = "" },
			})
			assert.are.equal("member-mate.x", slots.k.created_by)
			local read = require("kcrew.api.members").decode_slots({
				{
					key = "r",
					unread_ts = "2026-12-11T12:25:48.398427+00:00",
					last_read_ts = "2026-12-11T12:25:48.398427+00:00",
				},
				{ key = "u", unread_ts = "2026-12-11T12:30:00+00:00", last_read_ts = "2026-12-11T12:25:48.398427+00:00" },
			})
			assert.is_false(read.r.unread)
			assert.is_true(read.u.unread)
			assert.are.equal("", slots.i.created_by)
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
				return lines():find("research: Thinking", 1, true) ~= nil
			end)
			server.send_text(
				vim.json.encode({ type = "tool_call", data = { slot = "chat-9", tool = "Run tests", tool_call_id = "t1" } })
			)
			support.wait(function()
				return lines():find("research: Run tests", 1, true) ~= nil
			end)
			server.send_text(vim.json.encode({ type = "chat_done", data = { slot = "chat-9" } }))
			support.wait(function()
				return lines():find("Run tests", 1, true) == nil
			end)
			assert.are.equal(reads, synced)
		end)
	end)
end)
