local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.api.app", function()
	local app, captured, outcome

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		app = require("kcrew.api.app")
		captured, outcome = nil, { code = 0, stdout = "", stderr = "" }
		app.exepath = function(bin)
			return "/usr/bin/" .. bin
		end
		app.system = function(cmd, _, on_exit)
			captured = cmd
			on_exit(outcome)
			return {}
		end
	end)

	---@param slot_key string?
	---@return boolean? ok
	---@return KcrewGatewayError? err
	local function open(slot_key)
		local done, ok, err = false, nil, nil
		app.open(slot_key, function(o, e)
			done, ok, err = true, o, e
		end)
		support.wait(function()
			return done
		end)
		return ok, err
	end

	it("runs `kirocrew open` with the slot key", function()
		assert.is_true((open("member-mate.memory-x")))
		assert.are.same({ "/usr/bin/kirocrew", "open", "member-mate.memory-x" }, captured)
	end)

	it("refuses a bot that has no chat yet, without running anything", function()
		for _, key in ipairs({ "", vim.NIL }) do
			local _, err = open(key)
			assert.are.equal("E_PROTOCOL", err.code)
		end
		local _, err = open(nil)
		assert.is_truthy(err.message:find("no chat yet", 1, true))
		assert.is_nil(captured)
	end)

	it("names kirocrew_bin when the CLI is missing", function()
		app.exepath = function()
			return ""
		end
		local _, err = open("k")
		assert.are.equal("E_CLI", err.code)
		assert.is_truthy(err.message:find("kirocrew_bin", 1, true))
	end)

	it("reports a failing command with its exit code", function()
		outcome = { code = 2, stdout = "", stderr = "no desktop app\nmore" }
		local _, err = open("k")
		assert.are.equal("E_CLI", err.code)
		assert.is_truthy(err.message:find("exit 2", 1, true))
		assert.is_truthy(err.message:find("no desktop app", 1, true))
	end)

	it("turns a command that cannot start into E_CLI", function()
		app.system = function()
			error("spawn failed")
		end
		local _, err = open("k")
		assert.are.equal("E_CLI", err.code)
	end)
end)
