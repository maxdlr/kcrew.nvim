local bit = require("bit")
local fake = require("tests.fake_ws_server")
local helpers = require("tests.helpers")
local sha1 = require("kcrew.gateway.sha1")
local support = require("tests.support")
local wsframe = require("kcrew.gateway.wsframe")

local function hex(bytes)
	return (bytes:gsub(".", function(char)
		return string.format("%02x", char:byte())
	end))
end

describe("kcrew.gateway.sha1", function()
	it("matches the reference digests", function()
		assert.are.equal("a9993e364706816aba3e25717850c26c9cd0d89d", hex(sha1.digest("abc")))
		assert.are.equal("da39a3ee5e6b4b0d3255bfef95601890afd80709", hex(sha1.digest("")))
		assert.are.equal(
			"84983e441c3bd26ebaae4aa1f95129e5e54670f1",
			hex(sha1.digest("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))
		)
		assert.are.equal("34aa973cd4c4daa4f61eeb2bdbad27316534016f", hex(sha1.digest(string.rep("a", 1000000))))
	end)
end)

describe("kcrew.gateway.wsframe", function()
	local KEY = "\1\2\3\4"

	it("round-trips small, medium and large payloads", function()
		for _, size in ipairs({ 0, 5, 125, 126, 1000, 65535, 65536, 200000 }) do
			local payload = string.rep("x", size)
			local server_side = wsframe.new_parser({ require_mask = true })
			local frames = wsframe.feed(server_side, wsframe.encode(wsframe.OP.TEXT, payload, KEY))
			assert.are.equal(1, #frames)
			assert.are.equal(payload, frames[1].payload)
			local client_side = wsframe.new_parser()
			frames = wsframe.feed(client_side, wsframe.encode(wsframe.OP.TEXT, payload))
			assert.are.equal(payload, frames[1].payload)
		end
	end)

	it("masks a payload with the key", function()
		local frame = wsframe.encode(wsframe.OP.TEXT, "A", KEY)
		assert.are.equal(string.char(0x81, 0x81, 1, 2, 3, 4, bit.bxor(65, 1)), frame)
	end)

	it("waits for the rest of a frame fed byte by byte", function()
		local parser = wsframe.new_parser()
		local raw = wsframe.encode(wsframe.OP.TEXT, "hello world")
		local seen = {}
		for index = 1, #raw do
			local frames = wsframe.feed(parser, raw:sub(index, index))
			vim.list_extend(seen, frames)
		end
		assert.are.equal(1, #seen)
		assert.are.equal("hello world", seen[1].payload)
	end)

	it("returns several frames from one chunk", function()
		local parser = wsframe.new_parser()
		local frames = wsframe.feed(parser, wsframe.encode(1, "a") .. wsframe.encode(1, "b") .. wsframe.encode(1, "c"))
		assert.are.equal(3, #frames)
	end)

	it("refuses reserved bits, unknown opcodes and wrongly masked frames", function()
		local _, err = wsframe.feed(wsframe.new_parser(), string.char(0xC1, 0))
		assert.is_truthy(err:find("reserved", 1, true))
		_, err = wsframe.feed(wsframe.new_parser(), string.char(0x83, 0))
		assert.is_truthy(err:find("opcode", 1, true))
		_, err = wsframe.feed(wsframe.new_parser(), wsframe.encode(1, "x", KEY))
		assert.is_truthy(err:find("masked", 1, true))
		_, err = wsframe.feed(wsframe.new_parser({ require_mask = true }), wsframe.encode(1, "x"))
		assert.is_truthy(err:find("unmasked", 1, true))
	end)

	it("refuses an oversized frame and a fragmented control frame", function()
		local huge = string.char(0x81, 127, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF)
		local _, err = wsframe.feed(wsframe.new_parser(), huge)
		assert.is_truthy(err:find("too large", 1, true))
		_, err = wsframe.feed(wsframe.new_parser(), wsframe.encode(wsframe.OP.PING, "x", nil, false))
		assert.is_truthy(err:find("control", 1, true))
	end)

	it("keeps failing after a violation", function()
		local parser = wsframe.new_parser()
		wsframe.feed(parser, string.char(0xC1, 0))
		local _, err = wsframe.feed(parser, wsframe.encode(1, "ok"))
		assert.is_truthy(err)
	end)
end)

describe("kcrew.gateway.ws", function()
	local ws, server, events

	before_each(function()
		helpers.unload({ "kcrew" })
		ws = require("kcrew.gateway.ws")
		events = { open = false, messages = {}, closed = nil }
	end)

	after_each(function()
		if server then
			server.stop()
			server = nil
		end
	end)

	---@param opts KcrewFakeWsOpts?
	---@return KcrewWsConnection
	local function connect(opts)
		server = fake.start(opts)
		local mine = events
		return ws.connect(
			{ host = "127.0.0.1", port = server.port, path = "/api/ws", headers = { Cookie = "mc_token_1=abc" } },
			{
				on_open = function()
					mine.open = true
				end,
				on_message = function(text)
					table.insert(mine.messages, text)
				end,
				on_close = function(code, reason)
					mine.closed = { code = code, reason = reason }
				end,
			}
		)
	end

	it("computes the accept key of RFC 6455", function()
		assert.are.equal("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", ws.accept_for("dGhlIHNhbXBsZSBub25jZQ=="))
	end)

	it("completes the handshake and sends the request with its headers", function()
		connect()
		support.wait(function()
			return events.open
		end)
		local request = server.requests[1]
		assert.are.equal("GET /api/ws HTTP/1.1", request.line)
		assert.are.equal("websocket", request.headers.upgrade:lower())
		assert.are.equal("13", request.headers["sec-websocket-version"])
		assert.are.equal("mc_token_1=abc", request.headers.cookie)
		assert.is_nil(request.headers.origin)
	end)

	it("rejects a wrong accept key", function()
		connect({ bad_accept = true })
		support.wait(function()
			return events.closed
		end)
		assert.is_false(events.open)
		assert.is_truthy(events.closed.reason:find("accept", 1, true))
	end)

	it("rejects an answer that is not 101 and one that is not an upgrade", function()
		connect({ status = 403 })
		support.wait(function()
			return events.closed
		end)
		assert.is_truthy(events.closed.reason:find("403", 1, true))
		server.stop()
		events.closed = nil
		connect({ no_upgrade = true })
		support.wait(function()
			return events.closed
		end)
		assert.is_false(events.open)
	end)

	it("reports a refused connection", function()
		local port = require("tests.fake_server").closed_port()
		ws.connect({ host = "127.0.0.1", port = port, path = "/x" }, {
			on_open = function() end,
			on_message = function() end,
			on_close = function(_, reason)
				events.closed = { reason = reason }
			end,
		})
		support.wait(function()
			return events.closed
		end)
		assert.is_truthy(events.closed.reason:find("failed", 1, true))
	end)

	it("delivers text frames and reassembles fragments", function()
		connect()
		support.wait(function()
			return events.open
		end)
		server.send_text("one")
		server.send_frame(wsframe.OP.TEXT, "tw", false)
		server.send_frame(wsframe.OP.CONTINUATION, "o-", false)
		server.send_frame(wsframe.OP.CONTINUATION, "parts", true)
		support.wait(function()
			return #events.messages == 2
		end)
		assert.are.same({ "one", "two-parts" }, events.messages)
	end)

	it("answers a ping with the same payload in a masked pong", function()
		connect()
		support.wait(function()
			return events.open
		end)
		server.ping("are-you-there")
		support.wait(function()
			return #server.received == 1
		end)
		assert.are.equal(wsframe.OP.PONG, server.received[1].opcode)
		assert.are.equal("are-you-there", server.received[1].payload)
	end)

	it("pings the gateway while the connection is quiet", function()
		ws.PING_MS = 30
		connect()
		support.wait(function()
			return events.open
		end)
		support.wait(function()
			return #server.received >= 1
		end)
		assert.are.equal(wsframe.OP.PING, server.received[1].opcode)
	end)

	it("gives up on a gateway that never answers", function()
		ws.PING_MS = 30
		ws.IDLE_MS = 100
		connect()
		support.wait(function()
			return events.closed
		end)
		assert.is_truthy(events.closed.reason:find("stopped answering", 1, true))
	end)

	it("answers a ping that arrives between two fragments", function()
		connect()
		support.wait(function()
			return events.open
		end)
		server.send_frame(wsframe.OP.TEXT, "ab", false)
		server.ping("p")
		server.send_frame(wsframe.OP.CONTINUATION, "cd", true)
		support.wait(function()
			return #events.messages == 1 and #server.received == 1
		end)
		assert.are.equal("abcd", events.messages[1])
	end)

	it("sends masked text frames", function()
		local connection = connect()
		support.wait(function()
			return events.open
		end)
		assert.is_true(connection.send_text('{"type":"slot_read"}'))
		support.wait(function()
			return #server.received == 1
		end)
		assert.are.equal('{"type":"slot_read"}', server.received[1].payload)
	end)

	it("refuses to send before the handshake is done", function()
		local connection = connect()
		assert.is_false(connection.send_text("too early"))
	end)

	it("echoes a close from the server and reports its code", function()
		connect()
		support.wait(function()
			return events.open
		end)
		server.close(1001)
		support.wait(function()
			return events.closed
		end)
		assert.are.equal(1001, events.closed.code)
		support.wait(function()
			return #server.received == 1
		end)
		assert.are.equal(wsframe.OP.CLOSE, server.received[1].opcode)
	end)

	it("closes cleanly when asked, once", function()
		local connection = connect()
		support.wait(function()
			return events.open
		end)
		connection.close()
		connection.close()
		support.wait(function()
			return events.closed
		end)
		assert.are.equal(1000, events.closed.code)
		assert.is_false(connection.is_open())
	end)

	it("reports an abrupt loss of the connection", function()
		connect()
		support.wait(function()
			return events.open
		end)
		server.drop()
		support.wait(function()
			return events.closed
		end)
		assert.is_nil(events.closed.code)
	end)

	it("closes on a malformed frame with a protocol error", function()
		connect()
		support.wait(function()
			return events.open
		end)
		server.send_raw(string.char(0xC1, 0))
		support.wait(function()
			return events.closed
		end)
		assert.are.equal(1002, events.closed.code)
	end)

	it("closes when a new message starts inside a fragmented one", function()
		connect()
		support.wait(function()
			return events.open
		end)
		server.send_frame(wsframe.OP.TEXT, "a", false)
		server.send_frame(wsframe.OP.TEXT, "b", true)
		support.wait(function()
			return events.closed
		end)
		assert.are.equal(1002, events.closed.code)
	end)

	it("handles a burst of 5000 frames without losing one", function()
		connect()
		support.wait(function()
			return events.open
		end)
		local parts = {}
		for number = 1, 5000 do
			table.insert(parts, wsframe.encode(wsframe.OP.TEXT, '{"type":"chat_chunk","seq":' .. number .. "}"))
		end
		server.send_raw(table.concat(parts))
		support.wait(function()
			return #events.messages == 5000
		end, 8000)
		assert.are.equal('{"type":"chat_chunk","seq":5000}', events.messages[5000])
	end)
end)
