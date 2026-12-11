local helpers = require("tests.helpers")
local support = require("tests.support")

describe("loading states", function()
	local chats, activity, format

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		chats = require("kcrew.core.chats")
		format = require("kcrew.ui.format")
		activity = require("kcrew.ui.activity")
		chats.reset()
		activity.reset()
	end)

	describe("chats.phase", function()
		---@param fields table
		---@return KcrewPhase?
		local function phase(fields)
			local chat = chats.get("mate")
			for key, value in pairs(fields) do
				chat[key] = value
			end
			return chats.phase(chat)
		end

		it("is nil when nothing is going on", function()
			assert.is_nil(phase({}))
		end)

		it("shows sending first, then the wait for the bot", function()
			assert.are.equal("sending", phase({ sending = true }).kind)
			chats.get("mate").sending = false
			assert.are.equal("waiting", phase({ grace = 3 }).kind)
		end)

		it("shows thinking, with the words the bot gives", function()
			local current = phase({ running = true })
			assert.are.equal("thinking", current.kind)
			assert.are.equal("Thinking…", current.label)
			assert.are.equal("Reading files…", phase({ activity = "Reading files…" }).label)
		end)

		it("shows writing while chunks keep coming, and falls back to thinking when they stop", function()
			local chat = chats.get("mate")
			chats.stream_chunk(chat, "g", 1, "Hel")
			assert.are.equal("writing", chats.phase(chat).kind)
			chat.stream.last = chats.clock() - 5
			assert.are.equal("thinking", chats.phase(chat).kind)
		end)

		it("shows the tool that runs, and drops it when text resumes", function()
			local chat = chats.get("mate")
			chat.running = true
			chat.tool = { id = "t1", title = "ls -la" }
			local current = chats.phase(chat)
			assert.are.equal("tool", current.kind)
			assert.are.equal("Running ls -la", current.label)
			chats.stream_chunk(chat, "g", 1, "x")
			assert.are.equal("writing", chats.phase(chat).kind)
		end)

		it("puts what waits for the user above everything but sending and stopping", function()
			local chat = chats.get("mate")
			chat.running = true
			chat.tool = { id = "t", title = "x" }
			chat.approval = { tool = "x", input = "", kind = "", request_id = "1", request_mid = "", origin = "" }
			assert.are.equal("approval", chats.phase(chat).kind)
			chat.approval = nil
			chat.question = { ask_id = "q", slot = "s", questions = {} }
			assert.are.equal("question", chats.phase(chat).kind)
			chat.receipt = "stopping…"
			assert.are.equal("stopping", chats.phase(chat).kind)
		end)

		it("counts the seconds since the turn began, and forgets them when it ends", function()
			local chat = chats.get("mate")
			chat.running = true
			chats.begin_turn(chat)
			chat.turn_started = chats.clock() - 75
			assert.are.equal(75, chats.phase(chat).elapsed)
			chat.running = false
			assert.is_nil(chats.phase(chat))
			assert.is_nil(chat.turn_started)
		end)

		it("starts counting when the turn was started elsewhere", function()
			local chat = chats.get("mate")
			chat.running = true
			assert.are.equal(0, chats.phase(chat).elapsed)
		end)
	end)

	describe("text", function()
		it("animates the spinner and shows the elapsed time", function()
			local first = activity.text({ kind = "thinking", label = "Thinking…", elapsed = 4 }, 0)
			local second = activity.text({ kind = "thinking", label = "Thinking…", elapsed = 4 }, 1)
			assert.are_not.equal(first, second)
			assert.is_truthy(first:find("Thinking… · 4s", 1, true))
		end)

		it("falls back to ASCII frames when icons are ascii", function()
			require("kcrew.config").get().style.icons = "ascii"
			assert.is_truthy(activity.text({ kind = "waiting", label = "Waiting" }, 0):find("|", 1, true))
		end)

		it("formats the elapsed time", function()
			assert.are.equal("9s", format.elapsed(9))
			assert.are.equal("1m 05s", format.elapsed(65))
			assert.are.equal("12m 00s", format.elapsed(720))
		end)
	end)

	describe("indicator", function()
		local chat_api, connection, bots

		before_each(function()
			chat_api = require("kcrew.api.chat")
			connection = require("kcrew.core.connection")
			bots = require("kcrew.core.bots")
			connection.state = function()
				return "online"
			end
			bots.list = function()
				return { { slug = "mate", display = "Mate", slot_key = "slot-mate", state = "idle" } }
			end
			chat_api.history = function(_, _, cb)
				cb(
					{ messages = {}, skipped = 0, total = 0, has_more = false, next_before = 0, running = false, etag = '"e"' },
					nil,
					false
				)
			end
			vim.cmd("silent! %bwipeout!")
		end)

		after_each(function()
			activity.reset()
			vim.cmd("silent! %bwipeout!")
		end)

		it("floats over the chat while the bot is busy and goes away when it is idle", function()
			local ui = require("kcrew.ui.chat")
			ui.reset()
			ui.open("mate")
			support.wait(function()
				return vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] ~= "Loading…"
			end)
			local windows = #vim.api.nvim_tabpage_list_wins(0)
			local chat = chats.get("mate")
			chat.running = true
			assert.is_true(activity.paint())
			assert.are.equal(windows + 1, #vim.api.nvim_tabpage_list_wins(0))
			chat.running = false
			assert.is_false(activity.paint())
			assert.are.equal(windows, #vim.api.nvim_tabpage_list_wins(0))
		end)

		it("draws the loading state in the chat, where the answer will appear, and not in a float", function()
			local ui = require("kcrew.ui.chat")
			ui.reset()
			ui.open("mate")
			support.wait(function()
				return vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] ~= "Loading…"
			end)
			local buf = vim.api.nvim_get_current_buf()
			local windows = #vim.api.nvim_tabpage_list_wins(0)
			local chat = chats.get("mate")
			chat.running = true
			ui.render(buf)
			assert.is_true(activity.paint())
			local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
			assert.are.equal("  …", lines[#lines])
			assert.are.equal(windows, #vim.api.nvim_tabpage_list_wins(0))
			local marks = vim.api.nvim_buf_get_extmarks(buf, activity.INLINE_NAMESPACE, 0, -1, { details = true })
			assert.are.equal(1, #marks)
			assert.are.equal(#lines - 1, marks[1][2])
			assert.is_truthy(marks[1][4].virt_text[1][1]:find("Thinking…", 1, true))
			chat.running = false
			ui.render(buf)
			assert.is_false(activity.paint())
			assert.are.equal(0, #vim.api.nvim_buf_get_extmarks(buf, activity.INLINE_NAMESPACE, 0, -1, {}))
		end)

		it("puts a spinner beside the message that is being sent and shows it in the feed at once", function()
			local ui = require("kcrew.ui.chat")
			ui.reset()
			ui.open("mate")
			support.wait(function()
				return vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] ~= "Loading…"
			end)
			local buf = vim.api.nvim_get_current_buf()
			chat_api.send = function() end
			chats.send("mate", "hello feed", function() end)
			local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
			assert.is_truthy(text:find("hello feed", 1, true))
			activity.paint()
			local found = false
			for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, activity.INLINE_NAMESPACE, 0, -1, { details = true })) do
				found = found or mark[4].virt_text[1][1]:find("sending…", 1, true) ~= nil
			end
			assert.is_true(found)
		end)

		it("starts by itself when a message is being sent, and stops by itself", function()
			local ui = require("kcrew.ui.chat")
			ui.reset()
			ui.open("mate")
			support.wait(function()
				return vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] ~= "Loading…"
			end)
			local windows = #vim.api.nvim_tabpage_list_wins(0)
			local chat = chats.get("mate")
			chat.sending = true
			require("kcrew.core.bus").emit("chat:receipt", "mate")
			assert.are.equal(windows + 1, #vim.api.nvim_tabpage_list_wins(0))
			chat.sending = false
			support.wait(function()
				return #vim.api.nvim_tabpage_list_wins(0) == windows
			end)
		end)
	end)

	describe("live frames", function()
		it("tracks the tool that runs from the tool frames", function()
			local fake = require("tests.fake_ws_server")
			local server = fake.start()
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
			local live = require("kcrew.core.live")
			live.stop()
			chats.refresh = function(_, cb)
				cb()
			end
			chats.sync_pending = function() end
			require("kcrew.core.bots").refresh = function(cb)
				cb({})
			end
			local chat = chats.get("mate")
			chat.slot_key = "slot-x"
			chat.loaded = true
			live.ensure()
			support.wait(function()
				return live.is_open()
			end)
			server.send_text(
				vim.json.encode({ type = "tool_call", data = { slot = "slot-x", tool = "List files", tool_call_id = "t1" } })
			)
			support.wait(function()
				return chat.tool ~= nil
			end)
			assert.are.equal("List files", chat.tool.title)
			assert.are.equal("tool", chats.phase(chat).kind)
			server.send_text(
				vim.json.encode({ type = "tool_result", data = { slot = "slot-x", tool_call_id = "other", final = true } })
			)
			server.send_text(
				vim.json.encode({ type = "tool_result", data = { slot = "slot-x", tool_call_id = "t1", final = true } })
			)
			support.wait(function()
				return chat.tool == nil
			end)
			live.stop()
			server.stop()
		end)
	end)
end)
