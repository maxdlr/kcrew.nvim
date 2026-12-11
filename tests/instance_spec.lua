local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.api.instance", function()
	local instance, client, reply

	before_each(function()
		vim.env.KIROCREW_PORT = "5476"
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		instance = require("kcrew.api.instance")
		client = require("kcrew.gateway.client")
		reply = nil
		client.request = function(opts, cb)
			reply.opts = opts
			if reply.err then
				return cb(nil, reply.err)
			end
			cb(reply.response)
		end
	end)

	---@param response table
	local function json(response)
		return { status = 200, headers = {}, body = "", json = response }
	end

	---@param fn fun(cb: function)
	---@return any value
	---@return KcrewGatewayError? err
	local function call(fn)
		local done, value, err = false, nil, nil
		fn(function(v, e)
			done, value, err = true, v, e
		end)
		support.wait(function()
			return done
		end)
		return value, err
	end

	describe("probe", function()
		it("reads the version of a real gateway answer, without a token", function()
			reply = { response = json(support.json_fixture("health.json")) }
			local inst = call(instance.probe)
			assert.are.same({ version = "0.15.0", edition = "oss", id = inst.id }, inst)
			assert.is_truthy(inst.id ~= "")
			assert.are.equal("/api/health", reply.opts.path)
			assert.are.equal("none", reply.opts.auth)
		end)

		it("refuses something that is not Kiro Crew", function()
			reply = { response = json({ ok = true, app = "other", version = "1.0.0" }) }
			local _, err = call(instance.probe)
			assert.are.equal("E_PROTOCOL", err.code)
			assert.are.equal("Gateway", err.category)
		end)

		it("refuses an answer without a version", function()
			reply = { response = json({ ok = true, app = "kirocrew" }) }
			local _, err = call(instance.probe)
			assert.are.equal("E_PROTOCOL", err.code)
		end)

		it("refuses a body that is not JSON", function()
			reply = { response = { status = 200, headers = {}, body = "<html>" } }
			local _, err = call(instance.probe)
			assert.are.equal("E_PROTOCOL", err.code)
		end)

		it("refuses a non-200 status", function()
			reply = { response = { status = 500, headers = {}, body = "", json = { app = "kirocrew", version = "0.15.0" } } }
			local _, err = call(instance.probe)
			assert.are.equal("E_PROTOCOL", err.code)
		end)

		it("tolerates a missing edition and id", function()
			reply = { response = json({ app = "kirocrew", version = "0.15.0" }) }
			local inst = call(instance.probe)
			assert.are.same({ version = "0.15.0", edition = "", id = "" }, inst)
		end)

		it("passes a transport error through", function()
			reply = { err = support.err("E_OFFLINE") }
			local _, err = call(instance.probe)
			assert.are.equal("E_OFFLINE", err.code)
		end)
	end)

	describe("verify", function()
		it("accepts the version answer of an authenticated call", function()
			reply = { response = json(support.json_fixture("version.json")) }
			assert.is_true((call(instance.verify)))
			assert.are.equal("/api/version", reply.opts.path)
			assert.are.equal("cookie", reply.opts.auth)
		end)

		it("reports a rejected token as E_AUTH", function()
			reply = { response = { status = 403, headers = {}, body = "" } }
			local _, err = call(instance.verify)
			assert.are.equal("E_AUTH", err.code)
		end)

		it("reports another status as E_PROTOCOL with the status", function()
			reply = { response = { status = 500, headers = {}, body = "" } }
			local _, err = call(instance.verify)
			assert.are.equal("E_PROTOCOL", err.code)
			assert.is_truthy(err.message:find("500", 1, true))
		end)
	end)

	describe("authenticate", function()
		local auth, calls

		before_each(function()
			auth = require("kcrew.gateway.auth")
			calls = { invalidate = 0 }
			auth.ensure = function(cb)
				if reply.ensure_err then
					return cb(nil, reply.ensure_err)
				end
				cb(true)
			end
			auth.invalidate = function()
				calls.invalidate = calls.invalidate + 1
			end
		end)

		it("gets a token, then proves it works", function()
			reply = { response = json(support.json_fixture("version.json")) }
			assert.is_true((call(instance.authenticate)))
			assert.are.equal(0, calls.invalidate)
		end)

		it("stops at the token error without calling the gateway", function()
			reply = { ensure_err = support.err("E_CLI", "no kirocrew") }
			local _, err = call(instance.authenticate)
			assert.are.equal("E_CLI", err.code)
			assert.is_nil(reply.opts)
		end)

		it("drops the token when the gateway rejects it", function()
			reply = { response = { status = 403, headers = {}, body = "" } }
			local _, err = call(instance.authenticate)
			assert.are.equal("E_AUTH", err.code)
			assert.are.equal(1, calls.invalidate)
		end)

		it("keeps the token on a non-auth failure", function()
			reply = { response = { status = 500, headers = {}, body = "" } }
			call(instance.authenticate)
			assert.are.equal(0, calls.invalidate)
		end)
	end)

	it("exposes the address and port it talks to", function()
		assert.are.equal(5476, instance.port())
		assert.are.equal("127.0.0.1:5476", instance.address())
	end)
end)
