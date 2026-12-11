local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.core.chats", function()
	local chats, chat_api, connection, bots, pages, calls

	---@param ids string[]
	---@param extra table?
	---@return KcrewHistoryPage
	local function page(ids, extra)
		local messages = {}
		for _, id in ipairs(ids) do
			table.insert(messages, { id = id, role = "user", raw_role = "user", text = id })
		end
		return vim.tbl_extend("force", {
			messages = messages,
			skipped = 0,
			total = 10,
			has_more = false,
			next_before = 0,
			running = false,
			etag = '"e1"',
		}, extra or {})
	end

	---@param chat KcrewChat
	---@return string[]
	local function ids_of(chat)
		return vim.tbl_map(function(message)
			return message.id
		end, chat.messages)
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		chats = require("kcrew.core.chats")
		chat_api = require("kcrew.api.chat")
		connection = require("kcrew.core.connection")
		bots = require("kcrew.core.bots")
		require("kcrew.core.bus").reset()
		chats.reset()
		pages = {}
		calls = { thread = 0, history = {} }
		connection.state = function()
			return "online"
		end
		bots.list = function()
			return { { slug = "mate", slot_key = "slot-mate" }, { slug = "fresh" } }
		end
		chat_api.open_thread = function(_, cb)
			calls.thread = calls.thread + 1
			cb("slot-new")
		end
		chat_api.history = function(slot_key, opts, cb)
			table.insert(calls.history, { slot_key = slot_key, opts = opts })
			local reply = table.remove(pages, 1)
			if reply == "304" then
				return cb(nil, nil, true)
			end
			if reply and reply.err then
				return cb(nil, reply.err)
			end
			cb(reply, nil, false)
		end
	end)

	---@param slug string
	---@return KcrewChat? chat
	---@return string? message
	---@return boolean? changed
	local function refresh(slug)
		local done, chat, message, changed = false, nil, nil, nil
		chats.refresh(slug, function(c, m, ch)
			done, chat, message, changed = true, c, m, ch
		end)
		support.wait(function()
			return done
		end)
		return chat, message, changed
	end

	---@param slug string
	---@return integer? added
	local function load_older(slug)
		local done, added = false, nil
		chats.load_older(slug, function(_, _, count)
			done, added = true, count
		end)
		support.wait(function()
			return done
		end)
		return added
	end

	it("loads the newest page with the slot key of the roster", function()
		table.insert(pages, page({ "a", "b" }))
		local chat, _, changed = refresh("mate")
		assert.is_true(changed)
		assert.are.same({ "a", "b" }, ids_of(chat))
		assert.are.equal("slot-mate", calls.history[1].slot_key)
		assert.are.equal(0, calls.thread)
		assert.is_nil(calls.history[1].opts.etag)
	end)

	it("opens the thread first when the bot has no chat yet", function()
		table.insert(pages, page({ "a" }))
		refresh("fresh")
		assert.are.equal(1, calls.thread)
		assert.are.equal("slot-new", calls.history[1].slot_key)
	end)

	it("reports a thread error and keeps nothing", function()
		chat_api.open_thread = function(_, cb)
			cb(nil, support.err("E_PROTOCOL", "refused"))
		end
		local chat, message = refresh("fresh")
		assert.is_nil(chat)
		assert.are.equal("refused", message)
	end)

	it("sends the validator on the second refresh and reports nothing changed on 304", function()
		table.insert(pages, page({ "a" }))
		refresh("mate")
		table.insert(pages, "304")
		local chat, message, changed = refresh("mate")
		assert.is_nil(message)
		assert.is_false(changed)
		assert.are.equal('"e1"', calls.history[2].opts.etag)
		assert.are.equal(1, #chat.messages)
	end)

	it("keeps the displayed history when a refresh fails", function()
		table.insert(pages, page({ "a" }))
		refresh("mate")
		table.insert(pages, { err = support.err("E_OFFLINE", "offline") })
		local chat, message = refresh("mate")
		assert.is_nil(chat)
		assert.are.equal("offline", message)
		assert.are.equal(1, #chats.get("mate").messages)
	end)

	it("says why when the gateway is offline", function()
		connection.state = function()
			return "offline"
		end
		connection.connect = function(cb)
			cb({ state = "offline" })
		end
		connection.describe = function()
			return "Offline", vim.log.levels.WARN
		end
		local chat, message = refresh("mate")
		assert.is_nil(chat)
		assert.are.equal("Offline", message)
		assert.are.same({}, calls.history)
	end)

	describe("older pages", function()
		it("prepends the older page without duplicates or gaps", function()
			table.insert(pages, page({ "c", "d" }, { has_more = true, next_before = 5 }))
			refresh("mate")
			table.insert(pages, page({ "a", "b", "c" }))
			assert.are.equal(2, load_older("mate"))
			assert.are.same({ "a", "b", "c", "d" }, ids_of(chats.get("mate")))
			assert.are.equal(5, calls.history[2].opts.before)
			assert.is_false(chats.get("mate").has_more)
		end)

		it("does nothing when there is nothing older", function()
			table.insert(pages, page({ "a" }))
			refresh("mate")
			assert.are.equal(0, load_older("mate"))
			assert.are.equal(1, #calls.history)
		end)

		it("keeps the older messages already loaded when the newest page is refreshed", function()
			table.insert(pages, page({ "c", "d" }, { has_more = true, next_before = 5 }))
			refresh("mate")
			table.insert(pages, page({ "a", "b" }))
			load_older("mate")
			table.insert(pages, page({ "c", "d", "e" }, { has_more = true, next_before = 5, etag = '"e2"' }))
			local chat = refresh("mate")
			assert.are.same({ "a", "b", "c", "d", "e" }, ids_of(chat))
			assert.is_false(chat.has_more)
			assert.are.equal('"e2"', chat.etag)
		end)
	end)

	it("announces an update on the bus", function()
		local seen
		require("kcrew.core.bus").on("chat:updated", function(slug)
			seen = slug
		end)
		table.insert(pages, page({ "a" }))
		refresh("mate")
		assert.are.equal("mate", seen)
	end)

	describe("sending", function()
		local scheduler, sent

		before_each(function()
			scheduler = require("kcrew.core.scheduler")
			scheduler.reset()
			sent = {}
			chat_api.send = function(slot_key, text, cb)
				table.insert(sent, { slot_key = slot_key, text = text })
				cb(sent.receipt or { kind = "started" })
			end
			chat_api.stop = function(_, cb)
				cb(true)
			end
		end)

		---@param slug string
		---@param text string
		---@return boolean ok
		---@return string? message
		local function send(slug, text)
			local done, ok, message = false, nil, nil
			chats.send(slug, text, function(o, m)
				done, ok, message = true, o, m
			end)
			support.wait(function()
				return done
			end)
			return ok, message
		end

		it("sends to the slot of the bot and shows the receipt", function()
			table.insert(pages, page({ "a" }, { running = true }))
			local ok = send("mate", "hello")
			assert.is_true(ok)
			assert.are.same({ { slot_key = "slot-mate", text = "hello" } }, vim.list_slice(sent, 1, 1))
			assert.are.equal("sent", chats.get("mate").receipt)
			assert.is_true(chats.busy("mate"))
		end)

		it("labels a queued message and an injected one", function()
			table.insert(pages, page({ "a" }))
			sent.receipt = { kind = "queued", queue_id = "q" }
			send("mate", "x")
			assert.are.equal("queued", chats.get("mate").receipt)
			sent.receipt = { kind = "steered" }
			send("mate", "y")
			assert.are.equal("injected", chats.get("mate").receipt)
		end)

		it("does not take a message sent from here for one of another client", function()
			table.insert(pages, page({ "a" }))
			refresh("mate")
			chat_api.send = function(_, text, cb)
				table.insert(pages, {
					messages = { { id = "u1", role = "user", raw_role = "user", text = text } },
					skipped = 0,
					total = 2,
					has_more = false,
					next_before = 0,
					running = true,
					etag = '"n"',
				})
				refresh("mate")
				cb({ kind = "started" })
			end
			send("mate", "from nvim")
			assert.is_nil(chats.get("mate").messages[1].via)
			table.insert(pages, {
				messages = { { id = "u2", role = "user", raw_role = "user", text = "from the app" } },
				skipped = 0,
				total = 3,
				has_more = false,
				next_before = 0,
				running = true,
				etag = '"m"',
			})
			refresh("mate")
			local last = chats.get("mate").messages[#chats.get("mate").messages]
			assert.are.equal("another client", last.via)
			table.insert(pages, page({ "u2", "x" }))
			refresh("mate")
			assert.are.equal("another client", chats.get("mate").messages[1].via)
		end)

		it("shows the message at once as pending, then as sent, then lets the history replace it", function()
			table.insert(pages, page({ "a" }))
			refresh("mate")
			local seen
			chat_api.send = function(_, _, cb)
				seen = chats.pending_messages(chats.get("mate"))
				cb({ kind = "started" })
			end
			send("mate", "hello there")
			assert.are.equal(1, #seen)
			assert.are.equal("sending…", seen[1].pending)
			assert.are.equal("hello there", seen[1].text)
			local after = chats.pending_messages(chats.get("mate"))
			assert.are.equal("", after[1].pending)
			assert.are.equal(2, #chats.display(chats.get("mate")))
			table.insert(pages, {
				messages = { { id = "u1", role = "user", raw_role = "user", text = "hello   there\n" } },
				skipped = 0,
				total = 2,
				has_more = false,
				next_before = 0,
				running = true,
				etag = '"n"',
			})
			refresh("mate")
			assert.are.same({}, chats.pending_messages(chats.get("mate")))
			assert.is_nil(chats.get("mate").messages[#chats.get("mate").messages].via)
		end)

		it("labels a queued message as queued", function()
			table.insert(pages, page({ "a" }))
			sent.receipt = { kind = "queued", queue_id = "q" }
			send("mate", "later")
			assert.are.equal("queued", chats.pending_messages(chats.get("mate"))[1].pending)
		end)

		it("drops the pending message when the send fails", function()
			chat_api.send = function(_, _, cb)
				cb(nil, support.err("E_OFFLINE"))
			end
			send("mate", "lost")
			assert.are.same({}, chats.pending_messages(chats.get("mate")))
		end)

		it("keeps a place for the answer from the send until the bot writes", function()
			table.insert(pages, page({ "a" }))
			refresh("mate")
			local chat = chats.get("mate")
			assert.is_false(chats.wants_placeholder(chat))
			send("mate", "hello")
			assert.is_true(chats.wants_placeholder(chat))
			chats.stream_chunk(chat, "g", 1, "Hel")
			assert.is_false(chats.wants_placeholder(chat))
		end)

		it("keeps a place for the answer even when the last message of the history is an earlier answer", function()
			table.insert(pages, {
				messages = { { id = "a1", role = "assistant", raw_role = "assistant", text = "earlier" } },
				skipped = 0,
				total = 1,
				has_more = false,
				next_before = 0,
				running = false,
				etag = '"e"',
			})
			refresh("mate")
			local chat = chats.get("mate")
			assert.is_false(chats.wants_placeholder(chat))
			send("mate", "next question")
			assert.is_true(chats.wants_placeholder(chat))
		end)

		it("drops the place of the answer once the turn is over, even during the grace reads", function()
			table.insert(pages, {
				messages = { { id = "a1", role = "assistant", raw_role = "assistant", text = "done" } },
				skipped = 0,
				total = 1,
				has_more = false,
				next_before = 0,
				running = false,
				etag = '"e"',
			})
			refresh("mate")
			local chat = chats.get("mate")
			chat.grace = 3
			assert.is_false(chats.wants_placeholder(chat))
		end)

		it("keeps no place for the answer while a decision or an answer of the user is awaited", function()
			table.insert(pages, page({ "a" }))
			refresh("mate")
			local chat = chats.get("mate")
			send("mate", "hello")
			chat.approval = { tool = "touch x", request_id = "r", input = "" }
			assert.is_false(chats.wants_placeholder(chat))
		end)

		it("opens the thread of a bot without a chat before sending", function()
			table.insert(pages, page({ "a" }))
			send("fresh", "hello")
			assert.are.equal(1, calls.thread)
			assert.are.equal("slot-new", sent[1].slot_key)
		end)

		it("reports a failure, clears the receipt and allows a retry", function()
			chat_api.send = function(_, _, cb)
				cb(nil, support.err("E_OFFLINE", "offline"))
			end
			local ok, message = send("mate", "hello")
			assert.is_false(ok)
			assert.are.equal("offline", message)
			assert.is_nil(chats.get("mate").receipt)
			assert.is_false(chats.get("mate").sending)
		end)

		it("refuses a second send while one is in flight", function()
			local release
			chat_api.send = function(_, _, cb)
				release = cb
			end
			chats.send("mate", "one", function() end)
			local ok, message = send("mate", "two")
			assert.is_false(ok)
			assert.is_truthy(message:find("already", 1, true))
			release({ kind = "started" })
		end)

		it("refuses to send to a gateway that is read-only for the plugin", function()
			connection.state = function()
				return "online_readonly"
			end
			local ok, message = send("mate", "hello")
			assert.is_false(ok)
			assert.is_truthy(message:find("read-only", 1, true))
			assert.are.same({}, sent)
		end)

		it("keeps reading after a send even if the bot looks idle, then stops", function()
			scheduler.defer = function(_, fn)
				fn()
			end
			for _ = 1, 8 do
				table.insert(pages, page({ "a" }, { running = false, etag = '"x"' }))
			end
			send("mate", "hello")
			support.wait(function()
				return chats.get("mate").receipt == nil
			end)
			assert.is_true(#calls.history >= 3)
			assert.is_true(#calls.history <= 4)
			assert.is_false(chats.busy("mate"))
		end)

		it("keeps polling while the bot runs", function()
			local rounds = 0
			scheduler.defer = function(_, fn)
				rounds = rounds + 1
				if rounds < 5 then
					fn()
				end
			end
			for _ = 1, 4 do
				table.insert(pages, page({ "a" }, { running = true, etag = '"r"' }))
			end
			table.insert(pages, page({ "a", "b" }, { running = false, etag = '"done"' }))
			send("mate", "hello")
			support.wait(function()
				return chats.get("mate").etag == '"done"'
			end)
			assert.is_false(chats.get("mate").running)
		end)

		it("stops a running turn through the slot of the bot", function()
			table.insert(pages, page({ "a" }, { running = true }))
			refresh("mate")
			local stopped
			chat_api.stop = function(slot_key, cb)
				stopped = slot_key
				cb(true)
			end
			local done, ok = false, nil
			chats.stop("mate", function(o)
				done, ok = true, o
			end)
			support.wait(function()
				return done
			end)
			assert.is_true(ok)
			assert.are.equal("slot-mate", stopped)
			assert.are.equal("stopping…", chats.get("mate").receipt)
		end)

		it("says there is nothing to stop when the bot is idle", function()
			table.insert(pages, page({ "a" }))
			refresh("mate")
			local ok, message
			chats.stop("mate", function(o, m)
				ok, message = o, m
			end)
			assert.is_false(ok)
			assert.is_truthy(message:find("idle", 1, true))
		end)

		it("tells whether a tool call is unfinished", function()
			local chat = chats.get("mate")
			chat.messages = { { id = "t", role = "tool", tool = { done = false } } }
			assert.is_true(chats.tool_running(chat))
			chat.messages = { { id = "t", role = "tool", tool = { done = true } } }
			assert.is_false(chats.tool_running(chat))
		end)

		it("stops the background reads after three failures and says so once", function()
			scheduler.defer = function(_, fn)
				fn()
			end
			local errors = 0
			require("kcrew.core.bus").on("chat:error", function()
				errors = errors + 1
			end)
			table.insert(pages, page({ "a" }, { running = true }))
			refresh("mate")
			for _ = 1, 10 do
				table.insert(pages, { err = support.err("E_OFFLINE", "offline") })
			end
			chat_api.stop = function(_, cb)
				cb(true)
			end
			chats.stop("mate", function() end)
			support.wait(function()
				return errors > 0
			end)
			assert.are.equal(1, errors)
			assert.is_true(#calls.history <= 5)
		end)

		it("clears the context then reloads the history", function()
			table.insert(pages, page({ "a" }))
			refresh("mate")
			chat_api.fresh_start = function(_, cb)
				cb(true)
			end
			table.insert(pages, page({ "a", "z" }, { etag = '"e9"' }))
			local done, ok
			chats.fresh_start("mate", function(o)
				done, ok = true, o
			end)
			support.wait(function()
				return done
			end)
			assert.is_true(ok)
			assert.is_nil(calls.history[#calls.history].opts.etag)
			assert.are.same({ "a", "z" }, ids_of(chats.get("mate")))
		end)
	end)

	describe("decisions", function()
		local approvals, questions, decided, answered

		before_each(function()
			require("kcrew.core.scheduler").reset()
			approvals = require("kcrew.api.approvals")
			questions = require("kcrew.api.questions")
			decided, answered = {}, {}
			approvals.decide = function(slot_key, request_id, action, cb)
				table.insert(decided, { slot_key, request_id, action })
				cb(true)
			end
			questions.answer = function(slot_key, ask_id, answers, cb)
				table.insert(answered, { slot_key, ask_id, answers })
				cb(true)
			end
			questions.dismiss = function(slot_key, ask_id, cb)
				table.insert(answered, { slot_key, ask_id, "dismissed" })
				cb(true)
			end
			table.insert(pages, page({ "a" }))
			refresh("mate")
		end)

		local function pending()
			chats.apply_slot(chats.get("mate"), {
				approval = {
					tool = "touch x",
					input = '{"command":"touch x"}',
					kind = "",
					request_id = "4",
					request_mid = "",
					origin = "native",
				},
			})
		end

		---@param action "approved"|"rejected"
		---@return boolean ok
		---@return string? message
		local function decide(action)
			local done, ok, message = false, nil, nil
			chats.decide("mate", action, function(o, m)
				done, ok, message = true, o, m
			end)
			support.wait(function()
				return done
			end)
			return ok, message
		end

		it("sends the decision for the pending approval, and only then clears it", function()
			pending()
			assert.is_true((decide("approved")))
			assert.are.same({ { "slot-mate", "4", "approved" } }, decided)
			assert.is_nil(chats.get("mate").approval)
		end)

		it("sends a refusal as `rejected`", function()
			pending()
			decide("rejected")
			assert.are.equal("rejected", decided[1][3])
		end)

		it("refuses to decide when another approval replaced the one the user saw", function()
			pending()
			local done, ok, message
			chats.decide("mate", "approved", function(o, m)
				done, ok, message = true, o, m
			end, "3")
			assert.is_true(done)
			assert.is_false(ok)
			assert.is_truthy(message:find("different approval", 1, true))
			assert.are.same({}, decided)
		end)

		it("refuses to answer when another question replaced the one the user saw", function()
			chats.set_question(chats.get("mate"), { ask_id = "q2", slot = "slot-mate", questions = {} })
			local ok, message
			chats.answer("mate", {}, function(o, m)
				ok, message = o, m
			end, "q1")
			assert.is_false(ok)
			assert.is_truthy(message:find("different question", 1, true))
			assert.are.same({}, answered)
		end)

		it("never sends anything when nothing is pending", function()
			local ok, message = decide("approved")
			assert.is_false(ok)
			assert.is_truthy(message:find("Nothing", 1, true))
			assert.are.same({}, decided)
		end)

		it("keeps the approval visible when the decision fails", function()
			pending()
			approvals.decide = function(_, _, _, cb)
				cb(nil, support.err("E_PROTOCOL", "refused"))
			end
			local ok, message = decide("approved")
			assert.is_false(ok)
			assert.are.equal("refused", message)
			assert.are.equal("4", chats.get("mate").approval.request_id)
		end)

		it("refuses to decide on a read-only gateway", function()
			pending()
			connection.state = function()
				return "online_readonly"
			end
			local ok = decide("approved")
			assert.is_false(ok)
			assert.are.same({}, decided)
		end)

		it("asks for a second confirmation of a destructive command only", function()
			pending()
			assert.is_false(chats.needs_confirmation(chats.get("mate")))
			chats.apply_slot(chats.get("mate"), {
				approval = {
					tool = "rm",
					input = '{"command":"rm -rf build"}',
					kind = "",
					request_id = "5",
					request_mid = "",
					origin = "native",
				},
			})
			assert.is_true(chats.needs_confirmation(chats.get("mate")))
		end)

		it("asks for confirmation when a tool writes outside the project", function()
			chats.apply_slot(chats.get("mate"), {
				approval = {
					tool = "Write",
					input = vim.json.encode({ path = "/etc/hosts", content = "x" }),
					kind = "",
					request_id = "6",
					request_mid = "",
					origin = "native",
				},
			})
			assert.is_true(chats.needs_confirmation(chats.get("mate")))
		end)

		it("announces a pending approval and its disappearance on the bus", function()
			local seen = 0
			require("kcrew.core.bus").on("chat:updated", function()
				seen = seen + 1
			end)
			pending()
			pending()
			assert.are.equal(1, seen)
			chats.clear_approval(chats.get("mate"))
			assert.are.equal(2, seen)
			assert.is_nil(chats.get("mate").approval)
		end)

		it("answers a question with the chosen labels, then clears it", function()
			chats.set_question(chats.get("mate"), {
				ask_id = "q1",
				slot = "slot-mate",
				questions = { { question = "Color?", header = "", options = {}, multi = false } },
			})
			local done, ok
			chats.answer("mate", { ["Color?"] = "Blue" }, function(o)
				done, ok = true, o
			end)
			support.wait(function()
				return done
			end)
			assert.is_true(ok)
			assert.are.same({ { "slot-mate", "q1", { ["Color?"] = "Blue" } } }, answered)
			assert.is_nil(chats.get("mate").question)
		end)

		it("dismisses a question", function()
			chats.set_question(chats.get("mate"), { ask_id = "q1", slot = "slot-mate", questions = {} })
			chats.answer("mate", nil, function() end)
			assert.are.equal("dismissed", answered[1][3])
		end)

		it("says so when no question is waiting", function()
			local ok, message
			chats.answer("mate", { x = "y" }, function(o, m)
				ok, message = o, m
			end)
			assert.is_false(ok)
			assert.is_truthy(message:find("No question", 1, true))
		end)
	end)
end)
