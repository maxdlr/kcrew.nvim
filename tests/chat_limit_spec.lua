local helpers = require("tests.helpers")
local support = require("tests.support")

describe("chat.max_messages", function()
	local chats, ui, chat_api, connection, bots, requests, total

	---@param first integer 0-based index of the first message
	---@param last integer 0-based index of the last message
	---@return KcrewHistoryPage
	local function slice(first, last)
		local messages = {}
		for index = first, last do
			table.insert(messages, {
				id = "m" .. index,
				role = index % 2 == 0 and "user" or "assistant",
				raw_role = index % 2 == 0 and "user" or "assistant",
				text = "text " .. index,
			})
		end
		return {
			messages = messages,
			skipped = 0,
			total = total,
			has_more = first > 0,
			next_before = first,
			running = false,
			etag = '"e' .. first .. '"',
		}
	end

	---@param slug string
	---@return string[]
	local function ids(slug)
		return vim.tbl_map(function(message)
			return message.id
		end, chats.get(slug).messages)
	end

	---@param max integer
	---@param page integer?
	local function configure(max, page)
		require("kcrew.config").setup({ chat = { max_messages = max }, history = { page = page or 100 } })
	end

	---@return integer buf
	local function open()
		ui.open("mate")
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return chats.get("mate").loaded and ui.rendered("mate") ~= nil
		end)
		return buf
	end

	---@param buf integer
	---@param id string
	---@return integer? lnum
	local function line_of(buf, id)
		for _, span in ipairs(ui.rendered("mate").index) do
			if span.id == id then
				return span.first
			end
		end
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		require("kcrew.config").reset()
		chats = require("kcrew.core.chats")
		ui = require("kcrew.ui.chat")
		chat_api = require("kcrew.api.chat")
		connection = require("kcrew.core.connection")
		bots = require("kcrew.core.bots")
		chats.reset()
		ui.reset()
		total = 30
		requests = {}
		connection.state = function()
			return "online"
		end
		bots.list = function()
			return { { slug = "mate", display = "Mate", slot_key = "slot-mate", state = "idle" } }
		end
		chat_api.history = function(_, opts, cb)
			table.insert(requests, opts)
			local last = opts.before and (opts.before - 1) or (total - 1)
			local first = math.max(0, last - (opts.limit or 100) + 1)
			cb(slice(first, last), nil, false)
		end
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		vim.cmd("silent! %bwipeout!")
	end)

	describe("option", function()
		it("accepts 0 and 5 or more, refuses less", function()
			assert.are.same({}, require("kcrew.config").setup({ chat = { max_messages = 0 } }))
			assert.are.same({}, require("kcrew.config").setup({ chat = { max_messages = 5 } }))
			local errors = require("kcrew.config").setup({ chat = { max_messages = 4 } })
			assert.are.equal(1, #errors)
			assert.are.equal(40, require("kcrew.config").get().chat.max_messages)
		end)
	end)

	describe("memory", function()
		it("keeps the last messages and asks the gateway for no more", function()
			configure(5)
			chats.refresh("mate", function() end)
			assert.are.same({ "m25", "m26", "m27", "m28", "m29" }, ids("mate"))
			assert.are.equal(5, requests[1].limit)
			assert.are.equal(25, chats.hidden(chats.get("mate")))
		end)

		it("trims what a longer list holds, never the streamed message nor a pending card", function()
			configure(5)
			require("kcrew.core.cards").all()["c1"] = { id = "c1", status = "pending" }
			local chat = chats.get("mate")
			chat.messages = {}
			for index = 1, 12 do
				local message = { id = "x" .. index, role = "assistant", raw_role = "assistant", text = "t" }
				if index == 1 then
					message.role = "card"
					message.card = { id = "c1" }
				end
				table.insert(chat.messages, message)
			end
			chat.messages[12].streaming = true
			chat.ids = {}
			chats.trim(chat)
			assert.are.same({ "x1", "x9", "x10", "x11", "x12" }, ids("mate"))
			assert.is_true(chat.has_more)
			assert.is_true(chat.trimmed)
		end)

		it("does nothing without a limit", function()
			configure(0)
			chats.refresh("mate", function() end)
			assert.are.equal(30, #chats.get("mate").messages)
			assert.is_false(chats.get("mate").trimmed)
			assert.are.equal(0, chats.hidden(chats.get("mate")))
		end)

		it("shows one more page, up to the cap", function()
			configure(5, 10)
			chats.refresh("mate", function() end)
			local added
			chats.load_older("mate", function(_, _, count)
				added = count
			end)
			assert.are.equal(10, added)
			assert.are.equal(15, #chats.get("mate").messages)
			assert.are.equal("m15", chats.get("mate").messages[1].id)
			chats.load_older("mate", function() end)
			assert.are.equal(25, #chats.get("mate").messages)
			chats.load_older("mate", function(_, _, count)
				added = count
			end)
			assert.are.equal(0, added)
			assert.are.equal(25, #chats.get("mate").messages)
			assert.is_false(chats.can_load_more(chats.get("mate")))
		end)

		it("follows new messages and still trims", function()
			configure(5)
			chats.refresh("mate", function() end)
			total = 32
			chats.refresh("mate", function() end)
			assert.are.same({ "m27", "m28", "m29", "m30", "m31" }, ids("mate"))
			assert.are.equal(27, chats.hidden(chats.get("mate")))
		end)
	end)

	describe("buffer", function()
		it("tells how many messages are hidden on the first line", function()
			configure(5)
			local buf = open()
			local lines = vim.api.nvim_buf_get_lines(buf, 0, 3, false)
			assert.are.equal("  25 older messages hidden · <CR> load more · go open in the app", lines[1])
			assert.are.equal("", lines[2])
			assert.are.equal("▎ Mate", lines[3])
		end)

		it("shows no hint when nothing is hidden", function()
			configure(40)
			total = 3
			local buf = open()
			assert.are.equal("▎ You", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
		end)

		it("loads one more page on <CR>, the cursor staying on the same message", function()
			configure(5, 10)
			local buf = open()
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			support.wait(function()
				return #chats.get("mate").messages == 15
			end)
			support.wait(function()
				return ui.rendered("mate").index[2].id == "m15"
			end)
			assert.are.equal(
				"  15 older messages hidden · <CR> load more · go open in the app",
				vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
			)
			assert.are.equal(line_of(buf, "m25"), vim.fn.line("."))
		end)

		it("keeps the cursor on its message when older ones load", function()
			configure(5, 10)
			local buf = open()
			vim.api.nvim_win_set_cursor(0, { line_of(buf, "m27"), 0 })
			ui.load_more(buf)
			support.wait(function()
				return #chats.get("mate").messages == 15
			end)
			assert.are.equal(line_of(buf, "m27"), vim.fn.line("."))
		end)

		it("drops the load-more offer at the cap and says so", function()
			configure(5, 10)
			local buf = open()
			chats.get("mate").extra = 20
			chats.refresh("mate", function() end)
			support.wait(function()
				return #chats.get("mate").messages == 25
			end)
			support.wait(function()
				return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "  5 older messages hidden · go open in the app"
			end)
		end)

		it("opens the chat in the app with go on the hint", function()
			configure(5)
			local buf = open()
			local opened
			chats.open_in_app = function(slug)
				opened = slug
			end
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			vim.api.nvim_feedkeys("go", "x", false)
			assert.are.equal("mate", opened)
			assert.is_truthy(buf)
		end)

		it("keeps the cursor on its message when a trim happens during streaming", function()
			configure(5)
			local buf = open()
			vim.api.nvim_win_set_cursor(0, { line_of(buf, "m28"), 0 })
			total = 33
			chats.refresh("mate", function() end)
			support.wait(function()
				return ui.rendered("mate").index[2].id == "m28"
			end)
			assert.are.equal(line_of(buf, "m28"), vim.fn.line("."))
		end)
	end)
end)
