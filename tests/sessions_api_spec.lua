local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.api.sessions", function()
	local sessions, client, requests, reply

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		sessions = require("kcrew.api.sessions")
		client = require("kcrew.gateway.client")
		requests = {}
		reply = {}
		client.request = function(opts, cb)
			table.insert(requests, opts)
			if reply.err then
				return cb(nil, reply.err)
			end
			cb(reply.response)
		end
	end)

	---@param status integer
	---@param json any
	local function answer(status, json)
		reply.response = { status = status, json = json, headers = {} }
	end

	describe("decode_sessions", function()
		it("leaves out the bots' DMs and keeps the conversations", function()
			local rows = support.json_fixture("chat_slots.json")
			local list = sessions.decode_sessions(rows)
			for _, session in ipairs(list) do
				assert.is_nil(session.key:find("^member%-"))
			end
			local dms = 0
			for _, row in ipairs(rows) do
				if row.mode == "member" then
					dms = dms + 1
				end
			end
			assert.are.equal(#rows - dms, #list)
		end)

		it("reads the row of a new conversation", function()
			local session = sessions.decode_session(support.json_fixture("slot_created.json"))
			assert.is_truthy(session.key:find("^chat%-"))
			assert.are.equal("kcrew-test A", session.title)
			assert.are.equal("kirocrew", session.agent)
			assert.are.equal("template", session.agent_kind)
			assert.are.equal("idle", session.state)
			assert.is_false(session.unread)
			assert.are.equal("dashboard:" .. session.key, session.history_key)
		end)

		it("derives the state, the unread flag and the age", function()
			local base = { key = "chat-1", title = "", last_activity_ts = "2026-12-11T12:00:00+00:00" }
			local function with(extra)
				return sessions.decode_session(vim.tbl_extend("force", base, extra))
			end
			assert.are.equal("approval", with({ pending_approval = true, running = true }).state)
			assert.are.equal("question", with({ needs_input = true, running = true }).state)
			assert.are.equal("busy", with({ running = true }).state)
			assert.is_true(with({ unread_ts = "2026-12-11T12:00:00+00:00" }).unread)
			assert.is_false(
				with({ unread_ts = "2026-12-11T12:00:00+00:00", last_read_ts = "2026-12-11T12:00:00+00:00" }).unread
			)
			assert.is_false(
				with({ unread_ts = "2026-12-11T12:00:00.1+00:00", last_read_ts = "2026-12-11T12:00:05+00:00" }).unread
			)
			assert.is_true(
				with({ unread_ts = "2026-12-11T12:00:06.5+00:00", last_read_ts = "2026-12-11T12:00:05.999999+00:00" }).unread
			)
			assert.are.equal("chat-1", with({}).title)
			assert.are.equal(1796990400, with({}).last_active)
		end)

		it("does not take a DM for a conversation, by mode or by key", function()
			assert.is_nil(sessions.decode_session({ key = "member-x.y", mode = "" }))
			assert.is_nil(sessions.decode_session({ key = "chat-1", mode = "member" }))
		end)

		it("counts unreadable rows and tolerates a wrong payload", function()
			local list, skipped = sessions.decode_sessions({ { key = "chat-1" }, "x", { key = "" } })
			assert.are.equal(1, #list)
			assert.are.equal(2, skipped)
			local _, _, err = sessions.decode_sessions("nope")
			assert.are.equal("E_PROTOCOL", err.code)
		end)
	end)

	describe("decoders of the pickers", function()
		it("reads the models", function()
			local models = sessions.decode_models(support.json_fixture("models.json"))
			assert.are.equal("auto", models[1].name)
			assert.is_true(#models >= 4)
			assert.are.same({}, sessions.decode_models("x"))
		end)

		it("reads the agents and tells members from templates", function()
			local agents = sessions.decode_agents(support.json_fixture("agents.json"))
			assert.is_true(#agents >= 2)
			for _, agent in ipairs(agents) do
				assert.is_truthy(agent.kind == "member" or agent.kind == "template")
			end
			assert.are.same({}, sessions.decode_agents({}))
		end)

		it("reads the search hits", function()
			local hits, more = sessions.decode_hits(support.json_fixture("history_search.json"))
			assert.are.equal(2, #hits)
			assert.are.equal("assistant", hits[1].role)
			assert.is_truthy(hits[1].id)
			assert.are.equal("ok", hits[1].snippet)
			assert.is_false(more)
		end)
	end)

	describe("calls", function()
		it("lists the conversations from the slot list", function()
			answer(200, support.json_fixture("chat_slots.json"))
			local list
			sessions.list(function(value)
				list = value
			end)
			assert.are.equal("/api/chat/slots", requests[1].path)
			assert.is_true(#list >= 0)
		end)

		it("creates a conversation with the agent and the kind, and nothing else by default", function()
			answer(200, support.json_fixture("slot_created.json"))
			local created
			sessions.create({ title = "x", agent = "mate", agent_kind = "member" }, function(value)
				created = value
			end)
			assert.are.same({ title = "x", agent = "mate", agent_kind = "member" }, requests[1].json)
			assert.is_truthy(created.key)
			sessions.create({}, function() end)
			assert.are.same({}, requests[2].json)
		end)

		it("renames through the title route", function()
			answer(200, support.json_fixture("rename_response.json"))
			local title
			sessions.rename("chat-1-2", "kcrew-test A renamed", function(value)
				title = value
			end)
			assert.are.equal("PATCH", requests[1].method)
			assert.are.equal("/api/chat/slots/chat-1-2/title", requests[1].path)
			assert.are.equal("kcrew-test A renamed", title)
		end)

		it("changes the model of one conversation, and refuses an empty key", function()
			answer(200, support.json_fixture("set_model_response.json"))
			local deferred = "unset"
			sessions.set_model("chat-1-2", "auto", function(value)
				deferred = value
			end)
			assert.are.equal("/api/chat/slots/chat-1-2/model", requests[1].path)
			assert.is_false(deferred)
			local err
			sessions.set_model("", "auto", function(_, e)
				err = e
			end)
			support.wait(function()
				return err ~= nil
			end)
			assert.are.equal(1, #requests)
		end)

		it("never builds the route that changes every conversation", function()
			answer(200, {})
			for _, key in ipairs({ "", "chat-1" }) do
				sessions.set_model(key, "auto", function() end)
			end
			for _, request in ipairs(requests) do
				assert.are_not.equal("/api/chat/slots/model", request.path)
			end
		end)

		it("forks at a message, or the whole conversation", function()
			answer(200, support.json_fixture("fork_response.json"))
			local fork
			sessions.fork("chat-1-2", "m-1", function(value)
				fork = value
			end)
			assert.are.same({ at_message_id = "m-1" }, requests[1].json)
			assert.is_truthy(fork.key)
			sessions.fork("chat-1-2", nil, function() end)
			assert.are.same({}, requests[2].json)
		end)

		it("reports the refusal of an empty fork with its code", function()
			answer(400, support.json_fixture("fork_empty_error.json"))
			local err
			sessions.fork("chat-1-2", nil, function(_, e)
				err = e
			end)
			assert.is_truthy(err.message:find("no_messages_to_fork", 1, true))
		end)

		it("counts the workers that closing would take with it", function()
			answer(200, support.json_fixture("close_preview.json"))
			local workers
			sessions.close_preview("chat-1-2", function(value)
				workers = value
			end)
			assert.are.equal(0, workers)
		end)

		it("closes a conversation with DELETE, and never a bot's DM", function()
			answer(200, support.json_fixture("slot_close_response.json"))
			local ok
			sessions.close("chat-1-2", function(value)
				ok = value
			end)
			assert.are.equal("DELETE", requests[1].method)
			assert.is_true(ok)
			local err
			sessions.close("member-mate.x", function(_, e)
				err = e
			end)
			support.wait(function()
				return err ~= nil
			end)
			assert.are.equal(1, #requests)
		end)

		it("reopens a closed conversation by its history key", function()
			answer(200, support.json_fixture("slot_resume_response.json"))
			local ok
			sessions.resume("chat-1-2", "dashboard:chat-1-2", "t", function(value)
				ok = value
			end)
			assert.are.same({ key = "dashboard:chat-1-2", title = "t" }, requests[1].json)
			assert.is_true(ok)
		end)

		it("searches with an encoded query and a page cursor", function()
			answer(200, support.json_fixture("history_search.json"))
			local hits
			sessions.search("chat-1-2", "a b&c", 7, function(value)
				hits = value
			end)
			assert.is_truthy(requests[1].path:find("q=a%%20b%%26c"))
			assert.is_truthy(requests[1].path:find("before=7", 1, true))
			assert.are.equal(2, #hits)
		end)

		it("passes a transport error through", function()
			reply.err = support.err("E_OFFLINE")
			local err
			sessions.list(function(_, e)
				err = e
			end)
			assert.are.equal("E_OFFLINE", err.code)
		end)
	end)
end)
