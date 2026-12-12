local helpers = require("tests.helpers")

describe("a quick chat", function()
	local calls, restore

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		calls = {}
		local _
		_, restore = helpers.capture_notifications()
		require("kcrew.core.sessions").create = function(opts, cb)
			table.insert(calls, { "create", vim.deepcopy(opts) })
			cb({ key = "chat-1-1", title = "chat-1-1" }, nil)
		end
		require("kcrew.ui.chat").open_conversation = function(key)
			table.insert(calls, { "open", key })
		end
		require("kcrew.ui.input").open = function(key)
			table.insert(calls, { "input", key })
		end
	end)

	after_each(function()
		restore()
	end)

	it("is created on the default agent, with no title, and opened with its box", function()
		require("kcrew").new_chat()
		assert.are.same({ { "create", {} }, { "open", "chat-1-1" }, { "input", "chat-1-1" } }, calls)
	end)

	it("keeps the agent menu and the title prompt when asked to pick", function()
		local asked = 0
		require("kcrew.ui.sessions").new = function()
			asked = asked + 1
		end
		require("kcrew").new_chat({ pick = true })
		assert.are.equal(1, asked)
		assert.are.same({}, calls)
	end)

	it("follows the bang of :Kcrew newchat", function()
		require("kcrew.core.starter").ensure = function(cb)
			cb()
		end
		local seen = {}
		require("kcrew").new_chat = function(opts)
			table.insert(seen, opts and opts.pick or false)
		end
		require("kcrew").command("newchat", nil, false)
		require("kcrew").command("newchat", nil, true)
		assert.are.same({ false, true }, seen)
	end)

	it("does not open anything when the gateway refuses", function()
		require("kcrew.core.sessions").create = function(_, cb)
			cb(nil, "refused")
		end
		require("kcrew").new_chat()
		assert.are.same({}, calls)
	end)

	it("leaves <C-n> of the chats picker on the agent menu", function()
		local text = table.concat(vim.fn.readfile(vim.fn.getcwd() .. "/lua/kcrew/ui/chats.lua"), "\n")
		assert.is_truthy(
			text:find("kcrew_new = function(picker)\n\t\t\t\tpicker:close()\n\t\t\t\tvim.schedule(ui.new)", 1, true)
		)
	end)
end)
