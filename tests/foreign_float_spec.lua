local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew hooks leave windows that are not kcrew's alone", function()
	local ui, input, float, chats, restore

	---@param slug string
	---@return integer chat window
	local function open_chat(slug)
		ui.open(slug)
		local win = vim.api.nvim_get_current_win()
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= "Loading…"
		end)
		return win
	end

	---@param chat_win integer
	---@return integer box
	local function open_box(chat_win)
		input.open("mate")
		vim.cmd.stopinsert()
		return float.of_chat(chat_win) --[[@as integer]]
	end

	---@return table config the foreign float must keep
	local function foreign_config()
		return {
			relative = "editor",
			width = math.floor(vim.o.columns * 0.9),
			height = math.floor(vim.o.lines * 0.5),
			row = 1,
			col = 2,
			style = "minimal",
		}
	end

	---Opens a float the way Snacks.lazygit does: a scratch buffer, entered.
	---@return integer win
	---@return integer buf
	local function open_foreign()
		local buf = vim.api.nvim_create_buf(false, true)
		local win = vim.api.nvim_open_win(buf, true, foreign_config())
		return win, buf
	end

	---@param win integer
	---@param buf integer
	local function assert_untouched(win, buf)
		local wanted = foreign_config()
		local config = vim.api.nvim_win_get_config(win)
		assert.are.equal("editor", config.relative)
		assert.are.equal(wanted.width, config.width)
		assert.are.equal(wanted.height, config.height)
		assert.are.equal(wanted.row, config.row)
		assert.are.equal(wanted.col, config.col)
		assert.are.equal(buf, vim.api.nvim_win_get_buf(win))
		assert.is_falsy(vim.w[win].kcrew_input_float)
	end

	---@param from integer window the foreign float is opened from
	local function run_float_from(from)
		vim.api.nvim_set_current_win(from)
		local win, buf = open_foreign()
		assert_untouched(win, buf)
		vim.cmd("doautocmd WinResized")
		vim.cmd("doautocmd WinScrolled")
		vim.wait(60)
		assert_untouched(win, buf)
		vim.api.nvim_win_close(win, true)
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		require("kcrew.config").reset()
		ui = require("kcrew.ui.chat")
		input = require("kcrew.ui.input")
		float = require("kcrew.ui.input.float")
		chats = require("kcrew.core.chats")
		chats.reset()
		ui.reset()
		input.reset()
		require("kcrew.core.connection").state = function()
			return "online"
		end
		require("kcrew.core.bots").list = function()
			return { { slug = "mate", display = "Mate", slot_key = "slot-mate", state = "idle" } }
		end
		local messages = {}
		for number = 1, 60 do
			table.insert(messages, { id = "m" .. number, role = "user", raw_role = "user", text = "hello " .. number })
		end
		require("kcrew.api.chat").history = function(_, _, cb)
			cb({
				messages = messages,
				skipped = 0,
				total = #messages,
				has_more = false,
				next_before = 0,
				running = false,
				etag = '"e1"',
			}, nil, false)
		end
		_, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
		vim.cmd("silent! tabonly")
		vim.cmd("silent! only")
	end)

	after_each(function()
		restore()
		vim.cmd("silent! tabonly")
		vim.cmd("silent! %bwipeout!")
	end)

	it("keeps a foreign float opened from the chat window", function()
		local chat_win = open_chat("mate")
		open_box(chat_win)
		run_float_from(chat_win)
	end)

	it("keeps a foreign float opened from the message box", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		run_float_from(box)
	end)

	it("keeps a foreign float opened from the message box in insert mode", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		vim.api.nvim_set_current_win(box)
		vim.cmd.startinsert()
		local win, buf = open_foreign()
		vim.wait(60)
		assert_untouched(win, buf)
		vim.api.nvim_win_close(win, true)
		vim.cmd.stopinsert()
	end)

	it("keeps a Snacks.win float opened from the message box at its size", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		vim.api.nvim_set_current_win(box)
		local win = require("snacks").win({ position = "float", width = 0.9, height = 0.9, enter = true })
		vim.wait(60)
		local config = vim.api.nvim_win_get_config(win.win)
		assert.are.equal("editor", config.relative)
		assert.is_true(config.height >= math.floor(vim.o.lines * 0.9) - 3)
		assert.are_not.equal(vim.api.nvim_win_get_buf(box), win.buf)
		win:close()
	end)

	it("keeps a foreign float whose buffer is edited while the box is open", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		vim.api.nvim_set_current_win(box)
		local win, buf = open_foreign()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a", "b", "c" })
		vim.api.nvim_buf_set_lines(vim.api.nvim_win_get_buf(box), 0, -1, false, { "x", "y", "z", "w" })
		vim.wait(60)
		assert_untouched(win, buf)
		vim.api.nvim_win_close(win, true)
	end)

	it("does not give the chat buffer to a foreign split of the chat window", function()
		local chat_win = open_chat("mate")
		open_box(chat_win)
		vim.api.nvim_set_current_win(chat_win)
		vim.cmd("new")
		local win = vim.api.nvim_get_current_win()
		local buf = vim.api.nvim_win_get_buf(win)
		assert.is_falsy(vim.w[win].kcrew_input_float)
		assert.is_nil(require("kcrew.ui.chat").identity(buf))
		assert.is_nil(input.identity(buf))
	end)

	it("does not give the chat buffer to a foreign split opened from the message box", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		vim.api.nvim_set_current_win(box)
		local buf = vim.api.nvim_create_buf(false, true)
		local win = vim.api.nvim_open_win(buf, true, { split = "below", win = chat_win })
		assert.are.equal(buf, vim.api.nvim_win_get_buf(win))
		vim.api.nvim_set_current_win(box)
		vim.cmd("new")
		local new = vim.api.nvim_get_current_win()
		assert.is_nil(require("kcrew.ui.chat").identity(vim.api.nvim_win_get_buf(new)))
		assert.is_nil(input.identity(vim.api.nvim_win_get_buf(new)))
	end)

	it("keeps the chat window and the message box working", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		local win, buf = open_foreign()
		vim.api.nvim_win_close(win, true)
		vim.api.nvim_buf_delete(buf, { force = true })
		vim.api.nvim_set_current_win(box)
		vim.api.nvim_buf_set_lines(vim.api.nvim_win_get_buf(box), 0, -1, false, { "1", "2", "3", "4", "5", "6" })
		vim.cmd("doautocmd TextChanged")
		input.fit(vim.api.nvim_win_get_buf(box))
		assert.are.equal(chat_win, vim.api.nvim_win_get_config(box).win)
		assert.is_true(vim.api.nvim_win_get_height(box) >= 6)
	end)
end)
