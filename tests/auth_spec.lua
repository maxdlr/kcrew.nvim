local helpers = require("tests.helpers")
local support = require("tests.support")

local TOKEN = "eyJhbGciOiJIUzI1NiJ9.TESTTOKEN-abc123_secret-value"

describe("kcrew.gateway.auth", function()
	local auth, log, calls, outcome

	before_each(function()
		vim.env.KIROCREW_PORT = "5476"
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		auth = require("kcrew.gateway.auth")
		log = require("kcrew.log")
		auth.reset()
		calls = {}
		outcome = { code = 0, stdout = TOKEN .. "\n", stderr = "" }
		auth.exepath = function(bin)
			return "/usr/bin/" .. bin
		end
		auth.system = function(cmd, _, on_exit)
			table.insert(calls, cmd)
			on_exit(outcome)
			return {}
		end
	end)

	after_each(function()
		auth.reset()
	end)

	---@return boolean? ok
	---@return KcrewGatewayError? err
	local function mint()
		local done, ok, err = false, nil, nil
		auth.mint(function(o, e)
			done, ok, err = true, o, e
		end)
		support.wait(function()
			return done
		end)
		return ok, err
	end

	it("asks the CLI for a bearer token and keeps it in memory", function()
		local ok = mint()
		assert.is_true(ok)
		assert.are.same({ "/usr/bin/kirocrew", "token", "--bearer" }, calls[1])
		assert.is_true(auth.has_token())
	end)

	it("builds the cookie header for /api with the port in the name", function()
		mint()
		assert.are.same({ Cookie = "mc_token_5476=" .. TOKEN }, auth.headers("cookie"))
	end)

	it("builds the bearer header for /v1", function()
		mint()
		assert.are.same({ Authorization = "Bearer " .. TOKEN }, auth.headers("bearer"))
	end)

	it("has no credentials for the none kind or before minting", function()
		assert.is_nil(auth.headers("cookie"))
		mint()
		assert.is_nil(auth.headers("none"))
	end)

	it("reuses the token instead of calling the CLI again", function()
		mint()
		local done = false
		auth.ensure(function()
			done = true
		end)
		support.wait(function()
			return done
		end)
		assert.are.equal(1, #calls)
	end)

	it("mints again after an invalidation", function()
		mint()
		auth.invalidate()
		assert.is_false(auth.has_token())
		mint()
		assert.are.equal(2, #calls)
	end)

	it("runs a single CLI call for concurrent requests", function()
		local pending
		auth.system = function(cmd, _, on_exit)
			table.insert(calls, cmd)
			pending = on_exit
			return {}
		end
		local results = {}
		for _ = 1, 3 do
			auth.mint(function(ok)
				table.insert(results, ok)
			end)
		end
		assert.are.equal(1, #calls)
		pending(outcome)
		support.wait(function()
			return #results == 3
		end)
		assert.are.same({ true, true, true }, results)
	end)

	it("names kirocrew_bin when the CLI is not in PATH", function()
		auth.exepath = function()
			return ""
		end
		local _, err = mint()
		assert.are.equal("E_CLI", err.code)
		assert.is_truthy(err.message:find("kirocrew_bin", 1, true))
		assert.are.equal(0, #calls)
	end)

	it("reports a failing CLI with its exit code", function()
		outcome = { code = 3, stdout = "", stderr = "gateway is not running\nmore" }
		local _, err = mint()
		assert.are.equal("E_CLI", err.code)
		assert.is_truthy(err.message:find("exit 3", 1, true))
		assert.is_truthy(err.message:find("gateway is not running", 1, true))
		assert.is_false(auth.has_token())
	end)

	it("reports an empty output", function()
		outcome = { code = 0, stdout = "\n", stderr = "" }
		local _, err = mint()
		assert.are.equal("E_CLI", err.code)
	end)

	it("refuses an output that does not look like a token, without echoing it", function()
		outcome = { code = 0, stdout = "this is not a token at all!\n", stderr = "" }
		local _, err = mint()
		assert.are.equal("E_PROTOCOL", err.code)
		assert.is_nil(err.message:find("not a token", 1, true))
	end)

	it("turns a CLI that cannot start into E_CLI", function()
		auth.system = function()
			error("spawn failed")
		end
		local _, err = mint()
		assert.are.equal("E_CLI", err.code)
	end)

	it("masks the token everywhere once it is known", function()
		mint()
		assert.is_nil(log.redact("header was " .. TOKEN .. " here"):find("TESTTOKEN", 1, true))
		local notified, restore = helpers.capture_notifications()
		require("kcrew.notify").notify("Test", "oops " .. TOKEN, vim.log.levels.ERROR)
		restore()
		assert.is_nil(notified[1].message:find("TESTTOKEN", 1, true))
	end)
end)
