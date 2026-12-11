local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.api.chat", function()
	local chat, client, requests, reply

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		chat = require("kcrew.api.chat")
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

	describe("decode_message", function()
		it("reads every message of the real history", function()
			local payload = support.json_fixture("slot_history.json")
			local page = chat.decode_history(payload)
			assert.are.equal(0, page.skipped)
			assert.are.equal(#payload.messages, #page.messages)
			local counts = {}
			for _, message in ipairs(page.messages) do
				counts[message.role] = (counts[message.role] or 0) + 1
				assert.are_not.equal("unknown", message.role)
				assert.is_truthy(message.id ~= "")
			end
			assert.is_true(counts.user > 0 and counts.assistant > 0 and counts.tool > 0)
			assert.is_true(counts.notice > 0 and counts.system > 0)
		end)

		it("keeps the order of the list, not the timestamps", function()
			local page = chat.decode_history({
				messages = {
					{ role = "user", content = "a", ts = "2026-12-11T12:00:05+00:00", meta = { mid = "1" } },
					{ role = "user", content = "b", ts = "2026-12-11T12:00:01+00:00", meta = { mid = "2" } },
				},
			})
			assert.are.same({ "1", "2" }, { page.messages[1].id, page.messages[2].id })
		end)

		it("decodes a tool call, a turn and a stop event", function()
			local page = chat.decode_history(support.json_fixture("slot_history.json"))
			local tool, assistant
			for _, message in ipairs(page.messages) do
				tool = tool or message.tool
				assistant = assistant or message.stats and message
			end
			assert.are.equal("List workspace entries", tool.title)
			assert.is_true(tool.done)
			assert.are.equal("auto", assistant.stats.model)
			assert.are.equal("number", type(assistant.stats.elapsed_ms))
			local stop
			for _, message in ipairs(page.messages) do
				stop = stop or message.stop
			end
			assert.are.same({ state = "stopped", outcome = "soft" }, stop)
		end)

		it("turns an unknown role into `unknown` and keeps the raw role", function()
			local message = chat.decode_message({ role = "hologram", content = "x" })
			assert.are.equal("unknown", message.role)
			assert.are.equal("hologram", message.raw_role)
			assert.are.equal("x", message.text)
		end)

		it("survives a missing content, a missing meta and an unreadable ts", function()
			local message = chat.decode_message({ role = "assistant", ts = "not a date" })
			assert.are.equal("", message.text)
			assert.is_nil(message.ts)
			assert.is_nil(message.stats)
			assert.is_truthy(message.id ~= "")
		end)

		it("falls back to `meta.id`, then to a content-based identity", function()
			assert.are.equal("abc", chat.decode_message({ role = "user", content = "x", meta = { id = "abc" } }).id)
			local first = chat.decode_message({ role = "user", content = "x", ts = "2026-12-11T12:00:00Z" })
			local second = chat.decode_message({ role = "user", content = "x", ts = "2026-12-11T12:00:00Z" })
			local other = chat.decode_message({ role = "user", content = "y", ts = "2026-12-11T12:00:00Z" })
			assert.are.equal(first.id, second.id)
			assert.are_not.equal(first.id, other.id)
		end)

		it("refuses a row that is not a table", function()
			assert.is_nil(chat.decode_message("nope"))
			assert.is_nil(chat.decode_message(nil))
		end)

		it("does not take a system line for a stop event unless its kind says so", function()
			assert.is_nil(chat.decode_message({ role = "system", content = '{"kind":"other"}' }).stop)
			assert.is_nil(chat.decode_message({ role = "system", content = "{broken" }).stop)
		end)
	end)

	describe("decode_history", function()
		it("reads the paging fields", function()
			local page = chat.decode_history(support.json_fixture("slot_history_page.json"), '"etag-1"')
			assert.are.equal(3, #page.messages)
			assert.are.equal(33, page.total)
			assert.is_true(page.has_more)
			assert.are.equal(4, page.next_before)
			assert.are.equal('"etag-1"', page.etag)
		end)

		it("counts the rows it cannot read", function()
			local page = chat.decode_history({ messages = { { role = "user" }, "junk", 3 } })
			assert.are.equal(1, #page.messages)
			assert.are.equal(2, page.skipped)
		end)

		it("rejects an answer without messages", function()
			local page, err = chat.decode_history({ total = 1 })
			assert.is_nil(page)
			assert.are.equal("E_PROTOCOL", err.code)
		end)
	end)

	describe("open_thread", function()
		it("returns the slot key of the bot", function()
			reply.response = { status = 200, headers = {}, json = support.json_fixture("thread.json") }
			local key
			chat.open_thread("mate", function(value)
				key = value
			end)
			assert.is_truthy(key:find("^member%-mate"))
			assert.are.equal("POST", requests[1].method)
			assert.are.equal("/api/members/mate/thread", requests[1].path)
		end)

		it("encodes the slug in the path", function()
			reply.response = { status = 200, headers = {}, json = { slot_key = "k" } }
			chat.open_thread("a/b c", function() end)
			assert.are.equal("/api/members/a%2Fb%20c/thread", requests[1].path)
		end)

		it("reports a refusal", function()
			reply.response = { status = 404, headers = {}, json = { error = "no" } }
			local key, err
			chat.open_thread("ghost", function(value, e)
				key, err = value, e
			end)
			assert.is_nil(key)
			assert.is_truthy(err.message:find("404", 1, true))
		end)
	end)

	describe("history", function()
		local function fetch(opts)
			local page, err, not_modified
			chat.history("member-mate.memory-x", opts, function(p, e, n)
				page, err, not_modified = p, e, n
			end)
			return page, err, not_modified
		end

		it("asks for a page and returns it with its validator", function()
			reply.response = {
				status = 200,
				headers = { etag = '"v1"' },
				json = support.json_fixture("slot_history_page.json"),
			}
			local page = fetch({ limit = 3, before = 4 })
			assert.are.equal('"v1"', page.etag)
			assert.are.equal("/api/chat/slots/member-mate.memory-x?limit=3&before=4", requests[1].path)
			assert.is_nil(requests[1].headers)
		end)

		it("sends the validator and reports a 304 without a page", function()
			reply.response = { status = 304, headers = {}, body = "" }
			local page, err, not_modified = fetch({ etag = '"v1"' })
			assert.is_nil(page)
			assert.is_nil(err)
			assert.is_true(not_modified)
			assert.are.equal('"v1"', requests[1].headers["If-None-Match"])
		end)

		it("reports another status as a protocol error", function()
			reply.response = { status = 500, headers = {} }
			local _, err = fetch({})
			assert.are.equal("E_PROTOCOL", err.code)
		end)

		it("passes a transport error through", function()
			reply.err = support.err("E_OFFLINE")
			local _, err = fetch({})
			assert.are.equal("E_OFFLINE", err.code)
		end)
	end)
end)
