local fake = require("tests.fake_server")
local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.gateway.http", function()
	local http, server

	before_each(function()
		helpers.unload({ "kcrew" })
		http = require("kcrew.gateway.http")
	end)

	after_each(function()
		if server then
			server.close()
			server = nil
		end
	end)

	---@param opts table
	---@return KcrewHttpResponse? response
	---@return KcrewGatewayError? err
	local function run(opts)
		local done, response, err = false, nil, nil
		http.request(opts, function(r, e)
			done, response, err = true, r, e
		end)
		support.wait(function()
			return done
		end, 8000)
		return response, err
	end

	describe("with the real curl", function()
		it("reads a JSON answer, lowercases the header names", function()
			server = fake.start(function()
				return { headers = { ["Content-Type"] = "application/json", ["X-Request-Id"] = "abc" }, body = '{"ok":true}' }
			end)
			local response = run({ url = "http://127.0.0.1:" .. server.port .. "/api/health" })
			assert.are.equal(200, response.status)
			assert.are.equal("abc", response.headers["x-request-id"])
			assert.are.same({ ok = true }, response.json)
		end)

		it("sends the headers it is given, from stdin", function()
			server = fake.start(function()
				return { body = "{}" }
			end)
			run({
				url = "http://127.0.0.1:" .. server.port .. "/x",
				headers = { Cookie = "mc_token_1=SECRET-VALUE-123", ["If-None-Match"] = 'W/"1"' },
			})
			assert.are.equal("mc_token_1=SECRET-VALUE-123", server.requests[1].headers["cookie"])
			assert.are.equal('W/"1"', server.requests[1].headers["if-none-match"])
		end)

		it("round-trips a JSON body full of awkward characters", function()
			server = fake.start(function()
				return { body = "{}" }
			end)
			local payload =
				{ text = 'quote " backslash \\ newline \n tab \t at @file $HOME `cmd` 100% ünïcode 😀', n = 3 }
			run({ method = "POST", url = "http://127.0.0.1:" .. server.port .. "/api/chat", json = payload })
			assert.are.equal("POST", server.requests[1].method)
			assert.are.equal("application/json", server.requests[1].headers["content-type"])
			assert.are.same(payload, vim.json.decode(server.requests[1].body))
		end)

		it("returns a 304 with its ETag and no body", function()
			server = fake.start(function()
				return { status = 304, headers = { ETag = 'W/"abc"' } }
			end)
			local response = run({ url = "http://127.0.0.1:" .. server.port .. "/h" })
			assert.are.equal(304, response.status)
			assert.are.equal('W/"abc"', response.headers["etag"])
			assert.are.equal("", response.body)
		end)

		it("keeps the X-Auth-Required header of a 403", function()
			server = fake.start(function()
				return {
					status = 403,
					headers = { ["Content-Type"] = "application/json", ["X-Auth-Required"] = "true" },
					body = '{"error":"token expired","code":"forbidden"}',
				}
			end)
			local response = run({ url = "http://127.0.0.1:" .. server.port .. "/api/members" })
			assert.are.equal(403, response.status)
			assert.are.equal("true", response.headers["x-auth-required"])
			assert.are.equal("forbidden", response.json.code)
		end)

		it("reports a refused connection as E_OFFLINE", function()
			local _, err = run({ url = "http://127.0.0.1:" .. fake.closed_port() .. "/x" })
			assert.are.equal("E_OFFLINE", err.code)
		end)

		it("reports a slow gateway as E_TIMEOUT", function()
			server = fake.start(function()
				return { hang = true }
			end)
			local _, err = run({ url = "http://127.0.0.1:" .. server.port .. "/x", timeout_s = 1 })
			assert.are.equal("E_TIMEOUT", err.code)
		end)

		it("reports a non-HTTP answer as E_PROTOCOL", function()
			server = fake.start(function()
				return { raw = "garbage without any structure\r\n\r\n" }
			end)
			local _, err = run({ url = "http://127.0.0.1:" .. server.port .. "/x" })
			assert.are.equal("E_PROTOCOL", err.code)
		end)
	end)

	describe("secrets", function()
		local original

		before_each(function()
			original = http.system
		end)

		after_each(function()
			http.system = original
		end)

		it("never puts a header value or the body in argv", function()
			local captured
			http.system = function(cmd, opts, on_exit)
				captured = { cmd = cmd, opts = opts }
				on_exit({ code = 0, stdout = "HTTP/1.1 200 OK\r\n\r\n", stderr = "" })
				return {}
			end
			run({
				method = "POST",
				url = "http://127.0.0.1:1/x",
				headers = { Cookie = "mc_token_1=TOP-SECRET-TOKEN" },
				json = { message = "private words" },
			})
			local argv = table.concat(captured.cmd, " ")
			assert.is_nil(argv:find("TOP-SECRET-TOKEN", 1, true))
			assert.is_nil(argv:find("private words", 1, true))
			assert.is_truthy(captured.opts.stdin:find("TOP-SECRET-TOKEN", 1, true))
			assert.is_truthy(captured.opts.stdin:find("private words", 1, true))
		end)

		it("refuses a header that tries to inject a line", function()
			local _, err = run({ url = "http://127.0.0.1:1/x", headers = { Cookie = "a\r\nX-Evil: 1" } })
			assert.are.equal("E_PROTOCOL", err.code)
		end)

		it("turns a missing curl into E_CLI", function()
			http.system = function()
				error("ENOENT: no such file or directory")
			end
			local _, err = run({ url = "http://127.0.0.1:1/x" })
			assert.are.equal("E_CLI", err.code)
		end)

		it("redacts a token echoed back in a curl error", function()
			local log = require("kcrew.log")
			log.add_secret("LEAKED-SECRET-VALUE-9")
			http.system = function(_, _, on_exit)
				on_exit({ code = 55, stdout = "", stderr = "send failure LEAKED-SECRET-VALUE-9 oops" })
				return {}
			end
			local _, err = run({ url = "http://127.0.0.1:1/x" })
			assert.is_nil(err.message:find("LEAKED-SECRET-VALUE-9", 1, true))
			log.clear_secrets()
		end)
	end)

	describe("parse", function()
		it("skips an interim 100 Continue block", function()
			local response =
				http.parse("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n[1]")
			assert.are.equal(200, response.status)
			assert.are.same({ 1 }, response.json)
		end)

		it("rejects text that is not an HTTP response", function()
			local response, err = http.parse("nope")
			assert.is_nil(response)
			assert.are.equal("E_PROTOCOL", err.code)
		end)

		it("keeps the body undecoded when the JSON is invalid", function()
			local response = http.parse("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{broken")
			assert.is_nil(response.json)
			assert.are.equal("{broken", response.body)
		end)
	end)

	describe("request_detached", function()
		---@param opts table
		---@return KcrewHttpResponse? response
		---@return KcrewGatewayError? err
		local function detached(opts)
			local done, response, err = false, nil, nil
			http.request_detached(opts, function(r, e)
				done, response, err = true, r, e
			end)
			support.wait(function()
				return done
			end, 8000)
			return response, err
		end

		it("cuts an event stream as soon as its headers arrive", function()
			server = fake.start(function()
				return {
					stream = 'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\ndata: {"type": "chunk"}\n\n',
				}
			end)
			local response = detached({ method = "POST", url = "http://127.0.0.1:" .. server.port .. "/api/chat", json = {} })
			assert.are.equal(200, response.status)
			assert.is_true(response.streaming)
			support.wait(function()
				return server.state.disconnected
			end)
		end)

		it("returns a JSON answer whole", function()
			server = fake.start(function()
				return { status = 202, headers = { ["Content-Type"] = "application/json" }, body = '{"ok":true,"queued":true}' }
			end)
			local response = detached({ method = "POST", url = "http://127.0.0.1:" .. server.port .. "/api/chat", json = {} })
			assert.are.equal(202, response.status)
			assert.is_nil(response.streaming)
			assert.are.same({ ok = true, queued = true }, response.json)
		end)

		it("returns an error status whole", function()
			server = fake.start(function()
				return { status = 403, headers = { ["Content-Type"] = "application/json" }, body = '{"error":"no"}' }
			end)
			local response = detached({ method = "POST", url = "http://127.0.0.1:" .. server.port .. "/api/chat" })
			assert.are.equal(403, response.status)
		end)

		it("reports a refused connection", function()
			local _, err = detached({ url = "http://127.0.0.1:" .. fake.closed_port() .. "/x" })
			assert.are.equal("E_OFFLINE", err.code)
		end)
	end)

	it("escapes a value for the curl configuration", function()
		assert.are.equal('"a\\"b\\\\c\\nd"', http.quote('a"b\\c\nd'))
	end)
end)
