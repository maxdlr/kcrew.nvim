local helpers = require("tests.helpers")
local support = require("tests.support")

describe(":Kcrew", function()
	local notified, restore, instance, gateway, launched

	before_each(function()
		vim.env.KIROCREW_PORT = "5476"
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
		launched = 0
		require("kcrew.api.app").launch = function(cb)
			launched = launched + 1
			gateway.offline = false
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

	it("reports an offline gateway when the app cannot be started", function()
		gateway.offline = true
		require("kcrew.config").setup({ app = { autostart = false } })
		vim.cmd("Kcrew status")
		wait_for_notification()
		assert.are.equal(1, #notified)
		assert.are.equal("Kcrew · Status", notified[1].title)
		assert.is_truthy(notified[1].message:find("Offline", 1, true))
		assert.is_truthy(notified[1].message:find("127.0.0.1:5476", 1, true))
		assert.are.equal(0, launched)
	end)

	it("starts the app when the gateway is offline, then reports the status", function()
		gateway.offline = true
		vim.cmd("Kcrew status")
		support.wait(function()
			return vim.tbl_contains(
				vim.tbl_map(function(n)
					return n.title
				end, notified),
				"Kcrew · Status"
			)
		end)
		assert.are.equal(1, launched)
		assert.is_truthy(notified[#notified].message:find("Online", 1, true))
	end)

	it("opens the launcher menu when given no subcommand", function()
		local shown
		package.loaded["honcho"] = {
			menu = function(title, items)
				shown = { title = title, items = items }
			end,
		}
		vim.cmd("Kcrew")
		support.wait(function()
			return shown ~= nil
		end)
		package.loaded["honcho"] = nil
		assert.are.equal("Kcrew", shown.title)
		assert.are.equal(0, launched)
	end)

	it("does not start the app for subcommands that do not need the gateway", function()
		gateway.offline = true
		vim.cmd("Kcrew log")
		vim.cmd("Kcrew mute off")
		assert.are.equal(0, launched)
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
		assert.are.same({
			"status",
			"log",
			"bots",
			"chat",
			"input",
			"stop",
			"next",
			"prev",
			"attention",
			"send",
			"mute",
			"menu",
			"chats",
			"new",
			"newchat",
			"resume",
			"inspect",
			"artifacts",
			"usage",
			"lessons",
			"crons",
		}, completion)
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

	it("names the <leader>k group for which-key when it is loaded, and maps nothing", function()
		local added
		package.loaded["which-key"] = {
			add = function(spec)
				added = spec
			end,
		}
		local before = #vim.api.nvim_get_keymap("n")
		require("kcrew").setup({})
		package.loaded["which-key"] = nil
		assert.are.same({ { "<leader>k", group = "Kcrew" } }, added)
		assert.are.equal(before, #vim.api.nvim_get_keymap("n"))
	end)

	it("does nothing for which-key when it is not loaded", function()
		package.loaded["which-key"] = nil
		assert.has_no.errors(function()
			require("kcrew").label_keys()
		end)
	end)
end)
