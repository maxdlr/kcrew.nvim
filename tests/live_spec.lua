local fake = require("tests.fake_ws_server")
local helpers = require("tests.helpers")
local support = require("tests.support")

local SLOT = "member-mate.memory-member-mate-00000000000000000000000000000002"

describe("kcrew.core.live", function()
	local live, chats, bots, connection, server, refreshed, bots_refreshed, deferred, updates, synced_running

	---@param type_name string
	---@param data table
	---@return string
	local function frame(type_name, data)
		return vim.json.encode({ type = type_name, data = data })
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		server = fake.start()
		local endpoint = require("kcrew.gateway.endpoint")
		endpoint.getenv = function()
			return tostring(server.port)
		end
		local auth = require("kcrew.gateway.auth")
		auth.ensure = function(cb)
			cb(true)
		end
		auth.headers = function()
			return { Cookie = "mc_token_1=x" }
		end
		auth.invalidate = function() end
		connection = require("kcrew.core.connection")
		connection.state = function()
			return "online"
		end
		chats = require("kcrew.core.chats")
		bots = require("kcrew.core.bots")
		chats.reset()
		require("kcrew.core.bus").reset()
		live = require("kcrew.core.live")
		live.stop()
		refreshed, bots_refreshed, deferred, updates = {}, 0, {}, {}
		chats.refresh = function(slug, cb)
			table.insert(refreshed, slug)
			cb(chats.get(slug))
		end
		bots.refresh = function(cb)
			bots_refreshed = bots_refreshed + 1
			cb({})
		end
		chats.sync_pending = function() end
		synced_running = 0
		require("kcrew.core.sessions").sync_running = function(cb)
			synced_running = synced_running + 1
			if cb then
				cb()
			end
		end
		require("kcrew.core.bus").on("chat:updated", function(slug)
			table.insert(updates, slug)
		end)
		local chat = chats.get("mate")
		chat.slot_key = SLOT
		chat.loaded = true
	end)

	after_each(function()
		live.stop()
		server.stop()
	end)

	local function open()
		live.ensure()
		support.wait(function()
			return live.is_open()
		end)
	end

	---@param text string
	local function push(text)
		server.send_text(text)
	end

	it("opens the socket once the gateway is online, with the session cookie", function()
		open()
		assert.are.equal("GET /api/ws HTTP/1.1", server.requests[1].line)
		assert.are.equal("mc_token_1=x", server.requests[1].headers.cookie)
		live.ensure()
		assert.are.equal(1, server.connections)
	end)

	it("does nothing while the gateway is offline", function()
		connection.state = function()
			return "offline"
		end
		live.ensure()
		assert.are.equal("off", live.state())
		assert.are.equal(0, server.connections)
	end)

	it("reads the open chats and the roster again when it opens", function()
		open()
		support.wait(function()
			return #refreshed == 1 and bots_refreshed == 1
		end)
		assert.are.same({ "mate" }, refreshed)
	end)

	it("builds the streamed answer from the chunks, in order, ignoring duplicates", function()
		open()
		push(frame("chat_chunk", { slot = SLOT, content = "Hel", seq = 10, gen = "g1" }))
		push(frame("chat_chunk", { slot = SLOT, content = "lo", seq = 11, gen = "g1" }))
		push(frame("chat_chunk", { slot = SLOT, content = "lo", seq = 11, gen = "g1" }))
		support.wait(function()
			return chats.get("mate").stream and #chats.get("mate").stream.parts == 2
		end)
		assert.are.equal("Hello", chats.display(chats.get("mate"))[1].text)
		assert.is_true(chats.get("mate").running)
		support.wait(function()
			return #updates > 0
		end)
	end)

	it("starts a new stream when the generation changes", function()
		open()
		push(frame("chat_chunk", { slot = SLOT, content = "old", seq = 5, gen = "g1" }))
		push(frame("chat_chunk", { slot = SLOT, content = "new", seq = 1, gen = "g2" }))
		support.wait(function()
			return chats.get("mate").stream and chats.get("mate").stream.gen == "g2"
		end)
		assert.are.equal("new", chats.display(chats.get("mate"))[1].text)
	end)

	it("coalesces the repaints of a dense stream", function()
		open()
		local parts = {}
		for number = 1, 300 do
			table.insert(
				parts,
				require("kcrew.gateway.wsframe").encode(
					1,
					frame("chat_chunk", { slot = SLOT, content = "x", seq = number, gen = "g" })
				)
			)
		end
		server.send_raw(table.concat(parts))
		support.wait(function()
			return chats.get("mate").stream and #chats.get("mate").stream.parts == 300
		end)
		vim.wait(150)
		assert.is_true(#updates >= 1)
		assert.is_true(#updates < 30, #updates .. " repaints for 300 chunks")
	end)

	it("reads the history once at the end of a turn, and clears the stream", function()
		open()
		support.wait(function()
			return #refreshed == 1
		end)
		push(frame("chat_chunk", { slot = SLOT, content = "partial", seq = 1, gen = "g" }))
		support.wait(function()
			return chats.get("mate").stream ~= nil
		end)
		push(frame("chat_done", { slot = SLOT, turn = 2, turn_gen = "g" }))
		support.wait(function()
			return #refreshed == 2
		end)
		assert.is_nil(chats.get("mate").stream)
		assert.is_false(chats.get("mate").running)
	end)

	it("asks for one history read for a burst of tool frames", function()
		open()
		support.wait(function()
			return #refreshed == 1
		end)
		for _ = 1, 5 do
			push(frame("tool_call", { slot = SLOT, tool_call_id = "t" }))
		end
		push(frame("tool_result", { slot = SLOT, tool_call_id = "t", output = "x" }))
		support.wait(function()
			return #refreshed >= 2
		end)
		vim.wait(400)
		assert.are.equal(2, #refreshed)
	end)

	it("shows what the bot says it is doing", function()
		open()
		push(frame("chat_status", { slot = SLOT, status = "Thinking…" }))
		support.wait(function()
			return chats.get("mate").activity == "Thinking…"
		end)
	end)

	it("updates the bot states from a slots frame", function()
		local applied
		bots.apply_slots = function(slots)
			applied = slots
		end
		open()
		push(frame("slots", { { key = SLOT, running = true, pending_approval = true } }))
		support.wait(function()
			return applied ~= nil
		end)
		assert.is_true(applied[SLOT].pending_approval)
	end)

	it("counts the running conversations from a slots frame, bots' own chats left out", function()
		open()
		push(frame("slots", {
			{ key = "chat-1-1", running = true },
			{ key = "chat-2-2", running = true },
			{ key = "chat-3-3", running = false },
			{ key = SLOT, running = true },
		}))
		local sessions = require("kcrew.core.sessions")
		support.wait(function()
			return sessions.running_count() == 2
		end)
		push(frame("slots", { { key = "chat-1-1", running = false } }))
		support.wait(function()
			return sessions.running_count() == 0
		end)
	end)

	it("reads the running conversations once when it opens, and does not poll while it is open", function()
		local polls = {}
		live.poll_defer = function(ms, fn)
			table.insert(polls, { ms = ms, fn = fn })
		end
		open()
		support.wait(function()
			return synced_running == 1
		end)
		vim.wait(200)
		assert.are.equal(1, synced_running)
		assert.are.same({}, polls)
	end)

	it("ignores frames of a chat it does not know", function()
		open()
		push(frame("chat_chunk", { slot = "other", content = "x", seq = 1, gen = "g" }))
		push(frame("chat_status", { slot = SLOT, status = "after" }))
		support.wait(function()
			return chats.get("mate").activity == "after"
		end)
		assert.is_nil(chats.by_slot("other"))
	end)

	it("counts unknown and unreadable frames, shows them in the description, and never fails", function()
		open()
		push(frame("from_the_future", { a = 1 }))
		push(frame("from_the_future", {}))
		push("not json at all")
		push(frame("chat_status", { slot = SLOT, status = "ok" }))
		support.wait(function()
			return chats.get("mate").activity == "ok"
		end)
		assert.are.equal(2, live.unknown().from_the_future)
		assert.are.equal(1, live.unknown()["(unreadable)"])
		assert.is_truthy(live.describe():find("from_the_future×2", 1, true))
	end)

	it("replays a recorded turn: the streamed text matches the final message", function()
		open()
		for _, line in ipairs(vim.split(support.read_fixture("ws_turn_text.jsonl"), "\n")) do
			local record = vim.json.decode(line)
			if record.msg.type == "chat_chunk" or record.msg.type == "chat_done" then
				push(vim.json.encode(record.msg))
			end
			if record.msg.type == "chat_chunk" and record.msg.data.seq == 32 then
				support.wait(function()
					return chats.get("mate").stream and #chats.get("mate").stream.parts == 5
				end)
				assert.are.equal("Test received: I'm here and ready.", chats.display(chats.get("mate"))[1].text)
			end
		end
		support.wait(function()
			return chats.get("mate").stream == nil
		end)
	end)

	it("tells the gateway a chat is read, with the fields at the root, and not more than every 2 s", function()
		local marked = {}
		bots.mark_read = function(slug)
			table.insert(marked, slug)
		end
		open()
		chats.mark_read("mate")
		chats.mark_read("mate")
		support.wait(function()
			return #server.received == 1
		end)
		vim.wait(100)
		assert.are.equal(1, #server.received)
		assert.are.same({ type = "slot_read", slot = SLOT }, vim.json.decode(server.received[1].payload))
		assert.are.same({ "mate" }, marked)
	end)

	it("sends the read held back by the throttle when it ends, once for a burst", function()
		live.READ_THROTTLE_S = 0.2
		open()
		for _ = 1, 5 do
			chats.mark_read("mate")
		end
		support.wait(function()
			return #server.received == 1
		end)
		support.wait(function()
			return #server.received == 2
		end, 2000)
		vim.wait(400)
		assert.are.equal(2, #server.received)
		assert.are.same({ type = "slot_read", slot = SLOT }, vim.json.decode(server.received[2].payload))
	end)

	it("announces its state changes on the bus", function()
		local states = {}
		require("kcrew.core.bus").on("live:state", function(new, before)
			table.insert(states, before .. ">" .. new)
		end)
		open()
		assert.are.same({ "connecting>open" }, states)
	end)

	it("shows a question from its card, and removes it when the decision is resolved", function()
		local bot_marks = {}
		bots.mark = function(slug, value)
			table.insert(bot_marks, { slug, value })
		end
		open()
		push(frame("question_card", {
			ask_id = "q1",
			slot = SLOT,
			questions = { { question = "Color?", header = "C", options = { { label = "Red" } }, multiSelect = false } },
		}))
		support.wait(function()
			return chats.get("mate").question ~= nil
		end)
		assert.are.same({ { "mate", "question" } }, bot_marks)
		push(frame("shared_crew.decision", { decision = { kind = "question", state = "resolved", session_key = SLOT } }))
		support.wait(function()
			return chats.get("mate").question == nil
		end)
	end)

	it("takes the pending approval from a slots frame and drops it on approval_resolved", function()
		open()
		push(frame("slots", {
			{
				key = SLOT,
				pending_approval = true,
				pending_approval_info = { request_id = "4", tool = "touch x", tool_input = "{}" },
			},
		}))
		support.wait(function()
			return chats.get("mate").approval ~= nil
		end)
		assert.are.equal("4", chats.get("mate").approval.request_id)
		push(frame("approval_resolved", { slot = SLOT, id = "4", approved = true }))
		support.wait(function()
			return chats.get("mate").approval == nil
		end)
	end)

	it("reads what waits for the user again when a decision is resolved elsewhere", function()
		local synced = 0
		chats.sync_pending = function()
			synced = synced + 1
		end
		open()
		push(frame("shared_crew.decision", { decision = { kind = "approval", state = "resolved", session_key = SLOT } }))
		support.wait(function()
			return synced >= 1
		end)
	end)

	describe("losing the connection", function()
		before_each(function()
			live.defer = function(ms, fn)
				table.insert(deferred, { ms = ms, fn = fn })
			end
		end)

		it("goes to reconnecting, then reconnects and reads everything again", function()
			open()
			support.wait(function()
				return #refreshed == 1
			end)
			server.drop()
			support.wait(function()
				return live.state() == "reconnecting"
			end)
			local retry
			support.wait(function()
				retry = deferred[#deferred]
				return retry ~= nil
			end)
			assert.are.equal(1000, retry.ms)
			retry.fn()
			support.wait(function()
				return live.is_open()
			end)
			assert.are.equal(2, server.connections)
			support.wait(function()
				return #refreshed == 2
			end)
		end)

		it("polls the running conversations while the socket is down, and stops when it is back", function()
			local polls = {}
			live.poll_defer = function(ms, fn)
				table.insert(polls, { ms = ms, fn = fn })
			end
			open()
			support.wait(function()
				return synced_running == 1
			end)
			server.drop()
			support.wait(function()
				return #polls == 1
			end)
			assert.are.equal(live.FALLBACK_POLL_MS, polls[1].ms)
			polls[1].fn()
			assert.are.equal(2, synced_running)
			support.wait(function()
				return #polls == 2
			end)
			deferred[#deferred].fn()
			support.wait(function()
				return live.is_open()
			end)
			polls[2].fn()
			assert.are.equal(3, synced_running)
			assert.are.equal(2, #polls)
		end)

		it("backs off up to 15 s and becomes degraded after 5 failed attempts, while polling takes over", function()
			open()
			server.stop()
			local seen = {}
			for _ = 1, 6 do
				support.wait(function()
					return #deferred > #seen
				end, 5000)
				table.insert(seen, deferred[#seen + 1].ms)
				deferred[#seen].fn()
			end
			assert.are.same({ 1000, 2000, 4000, 8000, 15000, 15000 }, seen)
			assert.are.equal("degraded", live.state())
			assert.is_false(live.is_open())
		end)
	end)
end)
