local helpers = require("tests.helpers")
local support = require("tests.support")

describe(":Kcrew", function()
	local notified, restore, instance, gateway

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		instance = require("kcrew.api.instance")
		gateway = { version = "0.15.0" }
		instance.probe = function(cb)
			if gateway.offline then
				return cb(nil, support.err("E_OFFLINE"))
			end
			cb({ version = gateway.version, edition = "oss", id = "gw" })
		end
		instance.authenticate = function(cb)
			cb(true)
		end
		notified, restore = helpers.capture_notifications()
	end)

	after_each(function()
		restore()
	end)

	local function wait_for_notification()
		support.wait(function()
			return #notified > 0
		end)
	end

	it("defaults to the status subcommand and reports an offline gateway", function()
		gateway.offline = true
		vim.cmd("Kcrew")
		wait_for_notification()
		assert.are.equal(1, #notified)
		assert.are.equal("Kcrew · Status", notified[1].title)
		assert.is_truthy(notified[1].message:find("Offline", 1, true))
		assert.is_truthy(notified[1].message:find("127.0.0.1:5476", 1, true))
	end)

	it("reports the gateway version when it is online, in a single notification", function()
		vim.cmd("Kcrew status")
		wait_for_notification()
		assert.are.equal(1, #notified)
		assert.are.equal("Kcrew · Status", notified[1].title)
		assert.is_truthy(notified[1].message:find("Online · Kiro Crew 0.15.0 · port 5476", 1, true))
		assert.are.equal(vim.log.levels.INFO, notified[1].level)
	end)

	it("warns in the status when the gateway is not supported", function()
		gateway.version = "0.9.0"
		vim.cmd("Kcrew status")
		wait_for_notification()
		assert.is_truthy(notified[1].message:find("Read-only", 1, true))
		assert.are.equal(vim.log.levels.WARN, notified[1].level)
	end)

	it("reports an unknown subcommand and lists the available ones", function()
		vim.cmd("Kcrew nope")
		assert.are.equal(vim.log.levels.ERROR, notified[1].level)
		assert.is_truthy(notified[1].message:find("nope", 1, true))
		assert.is_truthy(notified[1].message:find("status, log, bots", 1, true))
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
		assert.are.same(
			{ "status", "log", "bots", "chat", "input", "stop", "next", "prev", "attention", "sidebar", "send", "mute" },
			completion
		)
	end)

	it("tells the user when there is no bot to write to or stop", function()
		vim.cmd("Kcrew stop")
		vim.cmd("Kcrew input")
		assert.are.equal(2, #notified)
		assert.is_truthy(notified[1].message:find("No bot yet", 1, true))
	end)

	it("filters the subcommands by what is typed", function()
		assert.are.same({ "bots" }, vim.fn.getcompletion("Kcrew b", "cmdline"))
	end)

	it("completes the bot slugs after `chat`", function()
		require("kcrew.core.bots").list = function()
			return { { slug = "mate" }, { slug = "default" } }
		end
		assert.are.same({ "mate" }, vim.fn.getcompletion("Kcrew chat m", "cmdline"))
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
