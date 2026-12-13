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
		local asked = 0
		require("kcrew.ui.sessions").new = function()
			asked = asked + 1
		end
		local closed = false
		local picked = require("kcrew.ui.pickers").options({
			title = "Chats",
			open = function() end,
			menu = function() end,
			new = require("kcrew.ui.sessions").new,
			new_desc = "New chat",
			refresh = function() end,
		})
		picked.actions.kcrew_new({
			close = function()
				closed = true
			end,
		})
		vim.wait(100, function()
			return asked > 0
		end)
		assert.is_true(closed)
		assert.are.equal(1, asked)
		assert.are.equal("kcrew_new", picked.win.list.keys["<C-n>"][1])
	end)

	it("gives the range to :Kcrew send only, never to the other subcommands", function()
		require("kcrew.core.starter").ensure = function(cb)
			cb()
		end
		local kcrew = require("kcrew")
		local chat_args, send_args
		kcrew.chat = function(...)
			chat_args = { n = select("#", ...), ... }
		end
		kcrew.send = function(...)
			send_args = { n = select("#", ...), ... }
		end
		local range = { line1 = 2, line2 = 4 }
		kcrew.command("chat bot", range)
		kcrew.command("send selection", range)
		assert.are.same({ n = 1, "bot" }, chat_args)
		assert.are.same({ n = 2, "selection", range }, send_args)
	end)
end)
