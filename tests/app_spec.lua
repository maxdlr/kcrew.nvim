local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.api.app", function()
	local app, opened, outcome

	before_each(function()
		helpers.unload({ "kcrew" })
		app = require("kcrew.api.app")
		opened, outcome = nil, { {} }
		app.open_url = function(url)
			opened = url
			return unpack(outcome)
		end
	end)

	---@param name string?
	---@return boolean? ok
	---@return KcrewGatewayError? err
	local function open(name)
		local done, ok, err = false, nil, nil
		app.open_member(name, function(o, e)
			done, ok, err = true, o, e
		end)
		support.wait(function()
			return done
		end)
		return ok, err
	end

	it("opens the bot through the kirocrew:// scheme, by name", function()
		assert.is_true((open("mate")))
		assert.are.equal("kirocrew://members?member=mate", opened)
	end)

	it("percent-encodes the name", function()
		open("a b&c=d")
		assert.are.equal("kirocrew://members?member=a%20b%26c%3Dd", opened)
	end)

	it("refuses an empty name without opening anything", function()
		for _, name in ipairs({ "" }) do
			local _, err = open(name)
			assert.are.equal("E_PROTOCOL", err.code)
		end
		local _, err = open(nil)
		assert.are.equal("E_PROTOCOL", err.code)
		assert.is_nil(opened)
	end)

	it("reports the reason when nothing can open the URL", function()
		outcome = { nil, "no handler" }
		local _, err = open("mate")
		assert.are.equal("E_CLI", err.code)
		assert.is_truthy(err.message:find("no handler", 1, true))
	end)

	it("turns a launcher that raises into E_CLI", function()
		app.open_url = function()
			error("boom")
		end
		local _, err = open("mate")
		assert.are.equal("E_CLI", err.code)
	end)

	describe("launch", function()
		local commands, exit

		before_each(function()
			commands = {}
			exit = { code = 0, stderr = "" }
			app.sysname = function()
				return "Darwin"
			end
			app.system = function(cmd, _, on_exit)
				table.insert(commands, cmd)
				on_exit(exit)
			end
		end)

		---@return boolean? ok
		---@return KcrewGatewayError? err
		local function launch()
			local done, ok, err = false, nil, nil
			app.launch(function(o, e)
				done, ok, err = true, o, e
			end)
			support.wait(function()
				return done
			end)
			return ok, err
		end

		it("opens the app by bundle id on macOS", function()
			assert.is_true((launch()))
			assert.are.same({ { "open", "-b", "com.amazon.kiro.crew" } }, commands)
		end)

		it("reports why the app could not be started", function()
			exit = { code = 1, stderr = "no such app\n" }
			local _, err = launch()
			assert.are.equal("E_CLI", err.code)
			assert.is_truthy(err.message:find("no such app", 1, true))
		end)

		it("turns a launcher that raises into E_CLI", function()
			app.system = function()
				error("boom")
			end
			local _, err = launch()
			assert.are.equal("E_CLI", err.code)
		end)

		it("uses the kirocrew:// scheme elsewhere", function()
			app.sysname = function()
				return "Linux"
			end
			assert.is_true((launch()))
			assert.are.equal("kirocrew://", opened)
			assert.are.same({}, commands)
		end)
	end)
end)
