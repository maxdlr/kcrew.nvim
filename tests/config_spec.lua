local helpers = require("tests.helpers")

describe("kcrew.config", function()
	local config, notified, restore

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.kcrew = nil
		config = require("kcrew.config")
		notified, restore = helpers.capture_notifications()
	end)

	after_each(function()
		restore()
		vim.g.kcrew = nil
	end)

	it("exposes the defaults of the spec", function()
		local errors = config.setup()
		local o = config.get()
		assert.are.same({}, errors)
		assert.are.equal("kirocrew", o.kirocrew_bin)
		assert.are.equal(5476, o.gateway.port)
		assert.are.equal(100, o.history.page)
		assert.are.equal(1000, o.chat.poll_ms)
		assert.is_true(o.chat.markdown)
		assert.is_true(o.app.autostart)
		assert.are.equal(30000, o.app.start_timeout_ms)
		assert.is_nil(o.default_bot)
		assert.are.equal(0, #notified)
	end)

	it("merges user options over the defaults", function()
		config.setup({ gateway = { port = 6000 }, chat = { poll_ms = 2000 } })
		local o = config.get()
		assert.are.equal(6000, o.gateway.port)
		assert.are.equal(2000, o.chat.poll_ms)
		assert.is_nil(o.chat.fold_tools)
	end)

	it("names the field and falls back to the default on a wrong type", function()
		local errors = config.setup({ gateway = { port = "x" } })
		assert.are.equal(1, #errors)
		assert.is_truthy(errors[1]:find("gateway.port", 1, true))
		assert.are.equal(5476, config.get().gateway.port)
		assert.are.equal(1, #notified)
		assert.are.equal(vim.log.levels.WARN, notified[1].level)
		assert.is_truthy(notified[1].message:find("gateway.port", 1, true))
	end)

	it("rejects a port out of range", function()
		local errors = config.setup({ gateway = { port = 70000 } })
		assert.are.equal(1, #errors)
		assert.is_truthy(errors[1]:find("between 1 and 65535", 1, true))
	end)

	it("rejects a non-integer number", function()
		local errors = config.setup({ history = { page = 10.5 } })
		assert.are.equal(1, #errors)
		assert.are.equal(100, config.get().history.page)
	end)

	it("lists the allowed values of an enum", function()
		local errors = config.setup({ style = { icons = "emoji" } })
		assert.are.equal(1, #errors)
		assert.is_truthy(errors[1]:find("nerd, ascii", 1, true))
		assert.are.equal("nerd", config.get().style.icons)
	end)

	it("reports unknown options with their full path", function()
		local errors = config.setup({ foo = 1, chat = { nope = true } })
		table.sort(errors)
		assert.are.equal(2, #errors)
		assert.is_truthy(errors[1]:find("chat.nope", 1, true))
		assert.is_truthy(errors[2]:find("foo", 1, true))
	end)

	it("warns about a removed option and keeps the rest of the setup", function()
		local errors = config.setup({
			presence = true,
			chat = { show_thinking = true, follow = "never", fold_tools = false, poll_ms = 2000 },
			style = { section_border_character = "> " },
		})
		table.sort(errors)
		assert.are.equal(5, #errors)
		for _, message in ipairs(errors) do
			assert.is_truthy(message:find("was removed", 1, true))
		end
		assert.are.equal(2000, config.get().chat.poll_ms)
		assert.is_nil(config.get().presence)
		assert.is_nil(config.get().chat.follow)
	end)

	it("rejects a group that is not a table", function()
		local errors = config.setup({ gateway = 5 })
		assert.are.equal(1, #errors)
		assert.is_truthy(errors[1]:find("must be a table", 1, true))
		assert.are.equal(5476, config.get().gateway.port)
	end)

	it("keeps valid fields next to invalid ones", function()
		config.setup({ gateway = { port = "x" }, history = { page = 20 } })
		assert.are.equal(20, config.get().history.page)
		assert.are.equal(5476, config.get().gateway.port)
	end)

	it("accepts default_bot as a non-empty string only", function()
		assert.are.same({}, config.setup({ default_bot = "reviewer" }))
		assert.are.equal("reviewer", config.get().default_bot)
		assert.are.equal(1, #config.setup({ default_bot = 3 }))
		assert.is_nil(config.get().default_bot)
	end)

	it("rejects a setup() argument that is not a table", function()
		local errors = config.setup("nope")
		assert.are.equal(1, #errors)
		assert.are.equal(5476, config.get().gateway.port)
	end)

	it("merges vim.g.kcrew, setup() winning", function()
		vim.g.kcrew = { history = { page = 50 }, chat = { poll_ms = 3000 } }
		config.setup({ history = { page = 20 } })
		assert.are.equal(20, config.get().history.page)
		assert.are.equal(3000, config.get().chat.poll_ms)
	end)

	it("restores the defaults on reset", function()
		config.setup({ gateway = { port = 6000 } })
		config.reset()
		assert.are.equal(5476, config.get().gateway.port)
	end)
end)
