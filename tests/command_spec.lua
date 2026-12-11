local helpers = require("tests.helpers")

describe(":Kcrew", function()
	local notified, restore

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		notified, restore = helpers.capture_notifications()
	end)

	after_each(function()
		restore()
	end)

	it("defaults to the status subcommand", function()
		vim.cmd("Kcrew")
		assert.are.equal(1, #notified)
		assert.is_truthy(notified[1].message:find("Not connected", 1, true))
		assert.are.equal("Kcrew · Status", notified[1].title)
	end)

	it("runs a named subcommand", function()
		vim.cmd("Kcrew status")
		assert.is_truthy(notified[1].message:find("Not connected", 1, true))
	end)

	it("reports an unknown subcommand and lists the available ones", function()
		vim.cmd("Kcrew nope")
		assert.are.equal(vim.log.levels.ERROR, notified[1].level)
		assert.is_truthy(notified[1].message:find("nope", 1, true))
		assert.is_truthy(notified[1].message:find("status, log", 1, true))
	end)

	it("says so when there is no log file yet", function()
		local log = require("kcrew.log")
		log.path = function()
			return vim.fn.tempname() .. "/missing.log"
		end
		vim.cmd("Kcrew log")
		assert.is_truthy(notified[1].message:find("No log file yet", 1, true))
	end)

	it("completes the subcommands", function()
		local completion = vim.fn.getcompletion("Kcrew ", "cmdline")
		assert.are.same({ "status", "log" }, completion)
	end)

	it("applies setup() options to the logger", function()
		local log = require("kcrew.log")
		local dir = vim.fn.tempname()
		log.path = function()
			return dir .. "/kcrew.log"
		end
		assert.is_false(log.debug("test", "before setup"))
		local errors = require("kcrew").setup({ log = { level = "debug" }, gateway = { port = "x" } })
		assert.are.equal(1, #errors)
		assert.is_true(log.debug("test", "after setup"))
		vim.fn.delete(dir, "rf")
	end)

	it("loads the plugin file only once", function()
		assert.is_true(vim.g.loaded_kcrew)
	end)
end)
