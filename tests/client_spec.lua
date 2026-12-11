local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.gateway.client", function()
	local client, http, auth, sent, replies, minted, invalidated

	before_each(function()
		vim.env.KIROCREW_PORT = "5476"
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		client = require("kcrew.gateway.client")
		http = require("kcrew.gateway.http")
		auth = require("kcrew.gateway.auth")
		sent, replies, minted, invalidated = {}, {}, 0, 0
		auth.reset()
		auth.ensure = function(cb)
			if not auth.has_token() then
				minted = minted + 1
			end
			cb(true)
		end
		auth.mint = function(cb)
			minted = minted + 1
			cb(true)
		end
		auth.invalidate = function()
			invalidated = invalidated + 1
		end
		auth.headers = function(kind)
			if kind == "none" then
				return nil
			end
			return { Cookie = "mc_token_5476=T" .. minted }
		end
		http.request = function(opts, cb)
			table.insert(sent, opts)
			cb(table.remove(replies, 1))
		end
	end)

	---@param opts table
	---@return KcrewHttpResponse? response
	---@return KcrewGatewayError? err
	local function call(opts)
		local done, response, err = false, nil, nil
		client.request(opts, function(r, e)
			done, response, err = true, r, e
		end)
		support.wait(function()
			return done
		end)
		return response, err
	end

	local function ok(extra)
		return vim.tbl_extend("force", { status = 200, headers = {}, body = "{}" }, extra or {})
	end

	local function expired(status)
		return { status = status, headers = { ["x-auth-required"] = "true" }, body = "{}" }
	end

	it("sends an unauthenticated request without touching the token", function()
		replies = { ok() }
		call({ path = "/api/health", auth = "none" })
		assert.are.equal(0, minted)
		assert.is_nil(sent[1].headers.Cookie)
		assert.are.equal("http://127.0.0.1:5476/api/health", sent[1].url)
	end)

	it("adds the cookie for an authenticated request", function()
		replies = { ok() }
		call({ path = "/api/version", auth = "cookie", headers = { Accept = "x" } })
		assert.are.equal("mc_token_5476=T1", sent[1].headers.Cookie)
		assert.are.equal("x", sent[1].headers.Accept)
	end)

	it("replays once with a fresh token after a 403 with X-Auth-Required", function()
		replies = { expired(403), ok() }
		local response = call({ path = "/api/members", auth = "cookie" })
		assert.are.equal(200, response.status)
		assert.are.equal(2, #sent)
		assert.are.equal(1, invalidated)
		assert.are.equal("mc_token_5476=T2", sent[2].headers.Cookie)
	end)

	it("also replays after a 401 for the bearer kind", function()
		replies = { expired(401), ok() }
		local response = call({ path = "/v1/crew/info", auth = "bearer" })
		assert.are.equal(200, response.status)
		assert.are.equal(2, #sent)
	end)

	it("stops after a single replay", function()
		replies = { expired(403), expired(403), ok() }
		local response, err = call({ path = "/api/members", auth = "cookie" })
		assert.is_nil(response)
		assert.are.equal("E_AUTH", err.code)
		assert.are.equal(2, #sent)
	end)

	it("does not replay a 403 that is a real refusal", function()
		replies = { { status = 403, headers = {}, body = "{}" } }
		local response = call({ path = "/api/members", auth = "cookie" })
		assert.are.equal(403, response.status)
		assert.are.equal(1, #sent)
		assert.are.equal(0, invalidated)
	end)

	it("never replays an unauthenticated request", function()
		replies = { expired(403) }
		local response = call({ path = "/api/health", auth = "none" })
		assert.are.equal(403, response.status)
		assert.are.equal(1, #sent)
	end)

	it("returns the CLI error and sends nothing when no token can be issued", function()
		auth.ensure = function(cb)
			cb(nil, support.err("E_CLI", "no kirocrew"))
		end
		local _, err = call({ path = "/api/members", auth = "cookie" })
		assert.are.equal("E_CLI", err.code)
		assert.are.equal(0, #sent)
	end)

	it("returns the CLI error when the replacement token cannot be issued", function()
		replies = { expired(403) }
		auth.mint = function(cb)
			cb(nil, support.err("E_CLI", "token failed"))
		end
		local _, err = call({ path = "/api/members", auth = "cookie" })
		assert.are.equal("E_CLI", err.code)
		assert.are.equal(1, #sent)
	end)

	it("passes a transport error through", function()
		http.request = function(_, cb)
			cb(nil, support.err("E_OFFLINE"))
		end
		local _, err = call({ path = "/api/health", auth = "none" })
		assert.are.equal("E_OFFLINE", err.code)
	end)
end)
