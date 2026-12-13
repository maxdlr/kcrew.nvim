local helpers = require("tests.helpers")
local support = require("tests.support")

describe("focus after a menu, a picker, a prompt or an info float", function()
	local chat_ui, input, chat_api, connection, bots, restore_notify, inserts, real_cmd

	---@return KcrewHistoryPage
	local function page()
		local messages = {}
		for index = 1, 6 do
			table.insert(messages, {
				id = "m" .. index,
				role = index % 2 == 1 and "user" or "assistant",
				raw_role = index % 2 == 1 and "user" or "assistant",
				text = "message " .. index,
			})
		end
		return {
			messages = messages,
			skipped = 0,
			total = #messages,
			has_more = false,
			next_before = 0,
			running = false,
			etag = '"e1"',
		}
	end

	---@return boolean Whether a picker or a menu of honcho is on screen
	local function picker_open()
		for _, win in ipairs(vim.api.nvim_list_wins()) do
			if vim.bo[vim.api.nvim_win_get_buf(win)].filetype:find("^snacks_picker") then
				return true
			end
		end
		return false
	end

	---Waits for a picker to show, then closes it the way the user would.
	---@param keys string
	local function press_in_picker(keys)
		support.wait(picker_open)
		vim.api.nvim_feedkeys(vim.keycode(keys), "x", false)
		support.wait(function()
			return not picker_open()
		end)
		vim.wait(150, function()
			return false
		end, 10)
	end

	---@class KcrewTestSpot
	---@field win integer
	---@field cursor integer[]
	---@field mode string

	---@return KcrewTestSpot
	local function spot()
		return {
			win = vim.api.nvim_get_current_win(),
			cursor = vim.api.nvim_win_get_cursor(0),
			mode = vim.api.nvim_get_mode().mode,
		}
	end

	---Opens the chat of `mate` and its message box, with a text in the box.
	---@return integer chat_win
	---@return integer input_win
	local function setup_windows()
		chat_ui.open("mate")
		local chat_buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return chat_ui.rendered("mate") ~= nil
		end)
		local chat_win = vim.api.nvim_get_current_win()
		input.open("mate")
		vim.cmd.stopinsert()
		local input_win = vim.api.nvim_get_current_win()
		assert.are_not.equal(chat_win, input_win)
		assert.are_not.equal(chat_buf, vim.api.nvim_get_current_buf())
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "first line", "second line here", "third" })
		vim.api.nvim_win_set_cursor(input_win, { 2, 5 })
		return chat_win, input_win
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		require("kcrew.config").reset()
		chat_ui = require("kcrew.ui.chat")
		input = require("kcrew.ui.input")
		chat_api = require("kcrew.api.chat")
		connection = require("kcrew.core.connection")
		bots = require("kcrew.core.bots")
		require("kcrew.core.chats").reset()
		chat_ui.reset()
		input.reset()
		connection.state = function()
			return "online"
		end
		bots.list = function()
			return {
				{
					slug = "mate",
					display = "Mate",
					name = "mate",
					slot_key = "slot-mate",
					state = "idle",
					has_dm = true,
					last_message = "hi",
					model = "m",
				},
				{
					slug = "other",
					display = "Other",
					name = "other",
					slot_key = "slot-other",
					state = "idle",
					has_dm = true,
					last_message = "yo",
					model = "m",
				},
			}
		end
		chat_api.history = function(_, _, cb)
			cb(page(), nil, false)
		end
		_, restore_notify = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
		vim.cmd("only")
		inserts = {}
		real_cmd = vim.cmd
		vim.cmd = setmetatable({}, {
			__call = function(_, command, ...)
				if type(command) == "string" and command:find("^startinsert") then
					table.insert(inserts, command)
				end
				return real_cmd(command, ...)
			end,
			__index = real_cmd,
		})
	end)

	after_each(function()
		vim.cmd = real_cmd
		require("kcrew.ui.info").close()
		restore_notify()
		vim.cmd("silent! %bwipeout!")
		vim.cmd("only")
	end)

	describe("the menu of the chat", function()
		it("opened from the message box in Normal mode gives the box back, cursor included", function()
			local chat_win, input_win = setup_windows()
			vim.api.nvim_win_set_cursor(chat_win, { 3, 0 })
			local before = spot()
			assert.are.equal(input_win, before.win)
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			press_in_picker("<Esc>")
			assert.are.same(before, spot())
			assert.are.same({ 3, 0 }, vim.api.nvim_win_get_cursor(chat_win))
		end)

		it("opened from the message box in Insert mode gives Insert back", function()
			local _, input_win = setup_windows()
			vim.keymap.set("i", "<F9>", function()
				chat_ui.open_menu("mate")
			end, { buffer = 0 })
			vim.api.nvim_feedkeys("i" .. vim.keycode("<F9>"), "x", false)
			press_in_picker("<Esc>")
			assert.are.equal(input_win, vim.api.nvim_get_current_win())
			assert.are.same({ 2, 5 }, vim.api.nvim_win_get_cursor(input_win))
			assert.is_truthy(vim.tbl_contains(inserts, "startinsert"))
		end)

		it("opened in the chat gives the chat back, cursor included", function()
			local chat_win = setup_windows()
			vim.api.nvim_set_current_win(chat_win)
			vim.api.nvim_win_set_cursor(chat_win, { 4, 0 })
			local before = spot()
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			press_in_picker("<Esc>")
			assert.are.same(before, spot())
		end)

		it("moves the focus on purpose when the action opens a chat", function()
			local _, input_win = setup_windows()
			local menus = require("kcrew.ui.menus")
			vim.api.nvim_set_current_win(input_win)
			menus.menu("Test", {
				menus.entry("Open the other chat", nil, function()
					chat_ui.open("other")
				end, "chat", "o"),
			})
			press_in_picker("o")
			assert.are.equal("kcrew://bot/other", vim.api.nvim_buf_get_name(0):match("kcrew://bot/other"))
			assert.are_not.equal(input_win, vim.api.nvim_get_current_win())
		end)

		it("gives the box back after an action that does not move the focus", function()
			local _, input_win = setup_windows()
			local menus = require("kcrew.ui.menus")
			local ran = false
			local before = spot()
			menus.menu("Test", {
				menus.entry("Do nothing", nil, function()
					ran = true
				end, "chat", "d"),
			})
			press_in_picker("d")
			assert.is_true(ran)
			assert.are.same(before, spot())
			assert.are.equal(input_win, vim.api.nvim_get_current_win())
		end)
	end)

	describe("a prompt", function()
		it("gives the focus back where it was when it is cancelled", function()
			local _, input_win = setup_windows()
			local before = spot()
			local callback
			vim.ui.input = function(_, cb)
				local float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
					relative = "editor",
					width = 20,
					height = 1,
					row = 2,
					col = 2,
				})
				callback = function(text)
					vim.api.nvim_win_close(float, true)
					cb(text)
				end
			end
			require("kcrew.ui.menus").input({ prompt = "Name: " }, function() end)
			assert.are_not.equal(input_win, vim.api.nvim_get_current_win())
			callback(nil)
			vim.wait(100, function()
				return false
			end, 10)
			assert.are.same(before, spot())
		end)
	end)

	describe("a picker", function()
		it("gives the message box back when it is cancelled", function()
			local _, input_win = setup_windows()
			local before = spot()
			require("kcrew.ui.bots").picker()
			press_in_picker("<Esc>")
			assert.are.same(before, spot())
			assert.are.equal(input_win, vim.api.nvim_get_current_win())
		end)
	end)

	describe("an info float", function()
		---@param slug string
		local function open_dashboard(slug)
			require("kcrew.core.dashboard").load = function(_, cb)
				cb({ items = {}, goal = "", links = {}, artifacts = {} }, nil)
			end
			require("kcrew.ui.inspect").open(slug, "dashboard")
		end

		it("opens centered, in a float, with the name of the view, and q gives the chat back", function()
			local chat_win = setup_windows()
			vim.api.nvim_set_current_win(chat_win)
			vim.api.nvim_win_set_cursor(chat_win, { 4, 0 })
			local before = spot()
			local windows = #vim.api.nvim_list_wins()
			open_dashboard("mate")
			local float = vim.api.nvim_get_current_win()
			local config = vim.api.nvim_win_get_config(float)
			assert.are.equal("editor", config.relative)
			assert.are.equal(windows + 1, #vim.api.nvim_list_wins())
			assert.are.equal("kcrew://bot/mate/dashboard", vim.api.nvim_buf_get_name(0))
			assert.is_truthy(vim.inspect(config.title):find("Dashboard", 1, true))
			assert.are.equal(math.floor((vim.o.columns - config.width) / 2), config.col)
			vim.api.nvim_feedkeys("q", "x", false)
			assert.is_false(vim.api.nvim_win_is_valid(float))
			assert.are.same(before, spot())
		end)

		it("closes with Esc and gives the message box back, Insert mode included", function()
			local _, input_win = setup_windows()
			vim.keymap.set("i", "<F8>", function()
				open_dashboard("mate")
			end, { buffer = 0 })
			vim.api.nvim_feedkeys("i" .. vim.keycode("<F8>"), "x", false)
			local float = vim.api.nvim_get_current_win()
			assert.are_not.equal(input_win, float)
			local escape = vim.fn.maparg("<Esc>", "n", false, true)
			assert.is_truthy(escape.callback)
			escape.callback()
			assert.is_false(vim.api.nvim_win_is_valid(float))
			assert.are.equal(input_win, vim.api.nvim_get_current_win())
			assert.are.same({ 2, 5 }, vim.api.nvim_win_get_cursor(input_win))
			assert.is_truthy(vim.tbl_contains(inserts, "startinsert"))
		end)

		it("is the only one: a second view takes its place", function()
			setup_windows()
			local windows = #vim.api.nvim_list_wins()
			open_dashboard("mate")
			local float = vim.api.nvim_get_current_win()
			require("kcrew.ui.detail").open({ title = "Tool", input = "", output = "out", done = true })
			assert.are.equal(float, vim.api.nvim_get_current_win())
			assert.are.equal(windows + 1, #vim.api.nvim_list_wins())
			assert.are.equal("Tool", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1])
		end)

		it("keeps the window options of the float out of the other windows", function()
			local chat_win = setup_windows()
			vim.api.nvim_set_current_win(chat_win)
			local wrap = vim.wo[chat_win].wrap
			open_dashboard("mate")
			assert.is_false(vim.wo.number)
			vim.api.nvim_feedkeys("q", "x", false)
			assert.are.equal(wrap, vim.wo[chat_win].wrap)
		end)

		it("still opens in the current window with ui.info = split", function()
			require("kcrew.config").setup({ ui = { info = "split" } })
			local chat_win = setup_windows()
			vim.api.nvim_set_current_win(chat_win)
			local windows = #vim.api.nvim_list_wins()
			open_dashboard("mate")
			assert.are.equal(chat_win, vim.api.nvim_get_current_win())
			assert.are.equal(windows, #vim.api.nvim_list_wins())
			assert.are.equal("kcrew://bot/mate/dashboard", vim.api.nvim_buf_get_name(0))
		end)

		it("closes before a menu opened inside it hands the focus back to the float", function()
			setup_windows()
			open_dashboard("mate")
			local float = vim.api.nvim_get_current_win()
			local before = spot()
			require("kcrew.ui.menus").menu("Test", {
				require("kcrew.ui.menus").entry("One", nil, function() end, "chat", "o"),
			})
			press_in_picker("<Esc>")
			assert.is_true(vim.api.nvim_win_is_valid(float))
			assert.are.same(before, spot())
		end)
	end)
end)
