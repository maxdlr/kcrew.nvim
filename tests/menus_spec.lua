local helpers = require("tests.helpers")

describe("kcrew.ui.menus", function()
	local menus

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		menus = require("kcrew.ui.menus")
	end)

	---@param items table[]
	---@return string[]
	local function labels(items)
		return vim.tbl_map(function(item)
			return item.label
		end, helpers.pickable(items))
	end

	local function noop() end

	---@param overrides table?
	---@return table
	local function chat_ctx(overrides)
		return vim.tbl_deep_extend("force", {
			approval = false,
			destructive = false,
			question = false,
			busy = false,
			message = nil,
			block = false,
			ref = false,
			refs = false,
			nav = { cycle = true, bots = 1, waiting = nil, muted = false },
		}, overrides or {})
	end

	local act = setmetatable({}, {
		__index = function()
			return noop
		end,
	})

	describe("navigation", function()
		it("offers only mute with a single bot and nothing waiting", function()
			local items = menus.navigation({ cycle = true, bots = 1, waiting = nil, muted = false })
			assert.are.same({ "Mute notifications" }, labels(items))
		end)

		it("offers next and previous bot from two bots on, and the waiting bot first", function()
			local items = menus.navigation({ cycle = true, bots = 3, waiting = { display = "Mate" }, muted = false })
			assert.are.same({ "Next bot waiting for me", "Next bot", "Previous bot", "Mute notifications" }, labels(items))
			assert.are.equal("Mate", items[1].desc)
		end)

		it("offers Unmute instead of Mute while muted, never both", function()
			local items = menus.navigation({ cycle = false, bots = 3, waiting = nil, muted = true })
			assert.are.same({ "Unmute notifications" }, labels(items))
		end)

		it("leaves next and previous out when the menu is not about the chat on screen", function()
			local items = menus.navigation({ cycle = false, bots = 3, waiting = nil, muted = false })
			assert.is_false(vim.tbl_contains(labels(items), "Next bot"))
		end)
	end)

	describe("chat_items", function()
		it("never hides anything behind a disabled item", function()
			local items = menus.chat_items(chat_ctx({ message = "user" }), act)
			for _, item in ipairs(items) do
				assert.is_nil(item.disabled, item.label)
			end
		end)

		it("leaves out the code block and file reference actions when the cursor is not on one", function()
			local list = labels(menus.chat_items(chat_ctx({ message = "assistant" }), act))
			for _, absent in ipairs({
				"Copy the code block",
				"Open the code block in a scratch buffer",
				"Open the file reference",
				"List the file references (quickfix)",
				"Stop the turn",
				"Approve the tool call",
				"Answer the question",
			}) do
				assert.is_false(vim.tbl_contains(list, absent), absent)
			end
			assert.are.equal("Copy the message", list[1])
		end)

		it("puts what waits for the user first", function()
			local list = labels(
				menus.chat_items(
					chat_ctx({ approval = true, question = true, busy = true, block = true, ref = true, message = "assistant" }),
					act
				)
			)
			assert.are.same(
				{ "Approve the tool call", "Refuse the tool call", "Always allow this command" },
				vim.list_slice(list, 1, 3)
			)
			assert.are.same({ "Answer the question", "Dismiss the question" }, vim.list_slice(list, 4, 5))
		end)

		it("does not offer Always allow for a destructive command", function()
			local list = labels(menus.chat_items(chat_ctx({ approval = true, destructive = true }), act))
			assert.is_false(vim.tbl_contains(list, "Always allow this command"))
		end)

		it("puts the file reference, then the code block, before the rest when the cursor is on them", function()
			local list = labels(menus.chat_items(chat_ctx({ ref = true, block = true, message = "assistant" }), act))
			assert.are.same({
				"Open the file reference",
				"Copy the code block",
				"Open the code block in a scratch buffer",
				"Copy the message",
			}, vim.list_slice(list, 1, 4))
		end)

		it("offers Stop the turn first when a turn runs and nothing else is pending", function()
			local list = labels(menus.chat_items(chat_ctx({ busy = true, message = "assistant" }), act))
			assert.are.equal("Stop the turn", list[1])
		end)

		it("works without a message under the cursor and ends with the app and the clean context", function()
			local list = labels(menus.chat_items(chat_ctx(), act))
			assert.are.equal("Write a message", list[1])
			assert.are.same({ "Open in the app", "Start from a clean context" }, vim.list_slice(list, #list - 1, #list))
		end)

		it("offers Fork from this message, and Search, in every chat", function()
			local list = labels(menus.chat_items(chat_ctx({ message = "user", fork = "message" }), act))
			assert.is_true(vim.tbl_contains(list, "Fork from this message"))
			assert.is_true(vim.tbl_contains(list, "Search the history"))
			local whole = labels(menus.chat_items(chat_ctx({ fork = "all" }), act))
			assert.is_true(vim.tbl_contains(whole, "Fork the conversation"))
			local none = labels(menus.chat_items(chat_ctx(), act))
			assert.is_false(vim.tbl_contains(none, "Fork the conversation"))
			assert.is_false(vim.tbl_contains(none, "Fork from this message"))
		end)

		it(
			"gives a conversation Rename, Change the model and Close, and a bot's chat the app and the clean context",
			function()
				local conversation = labels(menus.chat_items(chat_ctx({ conversation = true }), act))
				for _, label in ipairs({ "Rename", "Change the model", "Close the conversation" }) do
					assert.is_true(vim.tbl_contains(conversation, label), label)
				end
				for _, label in ipairs({ "Open in the app", "Start from a clean context" }) do
					assert.is_false(vim.tbl_contains(conversation, label), label)
				end
				local bot = labels(menus.chat_items(chat_ctx(), act))
				for _, label in ipairs({ "Rename", "Change the model", "Close the conversation" }) do
					assert.is_false(vim.tbl_contains(bot, label), label)
				end
				assert.is_true(vim.tbl_contains(bot, "Open in the app"))
			end
		)

		it("offers Inspect this bot in a bot's chat only", function()
			assert.is_true(vim.tbl_contains(labels(menus.chat_items(chat_ctx(), act)), "Inspect this bot"))
			assert.is_false(
				vim.tbl_contains(labels(menus.chat_items(chat_ctx({ conversation = true }), act)), "Inspect this bot")
			)
		end)

		it("runs the action given for each item", function()
			local called = {}
			local recorder = setmetatable({}, {
				__index = function(_, name)
					return function()
						table.insert(called, name)
					end
				end,
			})
			local items = menus.chat_items(chat_ctx({ message = "user", busy = true }), recorder)
			for _, item in ipairs(items) do
				if item.label == "Stop the turn" or item.label == "Write a message" then
					item.action()
				end
			end
			assert.are.same({ "stop", "write" }, called)
		end)
	end)

	describe("launcher_items", function()
		local bot = { slug = "mate", display = "Mate" }

		---@param overrides table?
		---@return table
		local function ctx(overrides)
			return vim.tbl_deep_extend("force", {
				nav = { cycle = false, bots = 2, waiting = nil, muted = false },
				bot = bot,
				file = false,
				diagnostics = false,
			}, overrides or {})
		end

		it("starts with the chat of the last bot, then the picker", function()
			local list = labels(menus.launcher_items(ctx()))
			assert.are.same({ "Chat", "New bot", "New chat", "New chat…", "Bots", "Chats" }, vim.list_slice(list, 1, 6))
		end)

		it("offers to reopen the last closed chat only when there is one", function()
			assert.is_false(vim.tbl_contains(labels(menus.launcher_items(ctx())), "Reopen the last closed chat"))
			assert.is_true(
				vim.tbl_contains(labels(menus.launcher_items(ctx({ closed = true }))), "Reopen the last closed chat")
			)
		end)

		it("starts with the bot that waits for the user", function()
			local list = labels(menus.launcher_items(ctx({ nav = { waiting = { display = "Ada" } } })))
			assert.are.equal("Next bot waiting for me", list[1])
			assert.are.equal("Chat", list[2])
		end)

		it("leaves out the chat and the message box when no bot was used yet", function()
			local list = labels(menus.launcher_items(ctx({ bot = false })))
			assert.are.equal("New bot", list[1])
			assert.is_true(vim.tbl_contains(list, "Bots"))
			assert.is_false(vim.tbl_contains(list, "Chat"))
			assert.is_false(vim.tbl_contains(list, "Write a message"))
		end)

		it("offers to send the file or the diagnostics only when the buffer has them", function()
			local none = labels(menus.launcher_items(ctx()))
			assert.is_false(vim.tbl_contains(none, "Send this file path to a bot"))
			assert.is_false(vim.tbl_contains(none, "Send the diagnostics to a bot"))
			local both = labels(menus.launcher_items(ctx({ file = true, diagnostics = true })))
			assert.is_true(vim.tbl_contains(both, "Send this file path to a bot"))
			assert.is_true(vim.tbl_contains(both, "Send the diagnostics to a bot"))
		end)

		it("ends with the status, the log and the health check", function()
			local list = labels(menus.launcher_items(ctx()))
			assert.are.same({ "Status", "Log", "Health" }, vim.list_slice(list, #list - 2, #list))
		end)
	end)

	describe("keys", function()
		---@param items table[]
		local function check(items)
			local seen = {}
			for _, item in ipairs(helpers.pickable(items)) do
				assert.is_truthy(item.key, "no key on " .. item.label)
				assert.are.equal(1, #item.key)
				assert.is_nil(("hjkiqgGz/?"):find(item.key, 1, true), item.key .. " is reserved by honcho")
				assert.is_nil(seen[item.key], "key " .. item.key .. " is used twice")
				seen[item.key] = true
			end
		end

		it("gives every item of the chat menu its own key, whatever the context", function()
			check(menus.chat_items(
				chat_ctx({
					approval = true,
					question = true,
					card = true,
					busy = true,
					options = "active",
					tool = true,
					ref = true,
					block = true,
					message = "assistant",
					refs = true,
					fork = "message",
					nav = { cycle = true, bots = 3, waiting = { display = "Ada" }, muted = false },
				}),
				act
			))
			check(menus.chat_items(chat_ctx({ conversation = true }), act))
		end)

		it("gives every item of the general menu its own key", function()
			check(menus.launcher_items({
				nav = { cycle = true, bots = 3, waiting = { display = "Ada" }, muted = false },
				bot = { slug = "mate", display = "Mate" },
				closed = true,
				file = true,
				diagnostics = true,
			}))
		end)

		it("keeps Inspect a submenu of the facets", function()
			local item
			for _, candidate in ipairs(menus.chat_items(chat_ctx(), act)) do
				if candidate.label == "Inspect this bot" then
					item = candidate
				end
			end
			assert.is_function(item.items)
			assert.is_nil(item.action)
		end)
	end)
end)
