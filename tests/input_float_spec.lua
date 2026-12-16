local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.ui.input floating over its chat window", function()
	local ui, input, float, chats, keys, notified, restore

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
	---@return integer box floating window of the chat
	local function open_box(chat_win)
		input.open("mate")
		vim.cmd.stopinsert()
		local box = float.of_chat(chat_win)
		assert.is_truthy(box)
		return box --[[@as integer]]
	end

	---@param keys_ string
	local function press(keys_)
		vim.api.nvim_feedkeys(vim.keycode(keys_), "mx", false)
	end

	---@param box integer
	---@return integer Lines of virtual padding under the last line of the chat buffer
	local function padding(box)
		local buf = vim.api.nvim_win_get_buf(vim.w[box].kcrew_chat_win)
		local marks = vim.api.nvim_buf_get_extmarks(buf, float.PAD, 0, -1, { details = true })
		return marks[1] and #marks[1][4].virt_lines or 0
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
		keys = require("kcrew.ui.keys")
		chats = require("kcrew.core.chats")
		chats.reset()
		ui.reset()
		input.reset()
		require("kcrew.core.connection").state = function()
			return "online"
		end
		require("kcrew.core.bots").list = function()
			return {
				{ slug = "mate", display = "Mate", slot_key = "slot-mate", state = "idle" },
				{ slug = "zed", display = "Zed", slot_key = "slot-zed", state = "idle" },
			}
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
		chats.send = function(_, _, cb)
			cb(true)
		end
		notified, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
		vim.cmd("silent! tabonly")
		vim.cmd("silent! only")
	end)

	after_each(function()
		restore()
		vim.cmd("silent! tabonly")
		vim.cmd("silent! %bwipeout!")
	end)

	it("is the default layout", function()
		assert.are.equal("float", require("kcrew.config").get().input.layout)
	end)

	it("is a float relative to the chat window, at its bottom and its whole width", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		local config = vim.api.nvim_win_get_config(box)
		assert.are.equal("win", config.relative)
		assert.are.equal(chat_win, config.win)
		assert.are.equal(vim.api.nvim_win_get_width(chat_win), vim.api.nvim_win_get_width(box))
		assert.are.equal(input.HEIGHT, vim.api.nvim_win_get_height(box))
		local last_row = vim.api.nvim_win_get_position(chat_win)[1] + vim.api.nvim_win_get_height(chat_win)
		assert.are.equal(last_row, vim.api.nvim_win_get_position(box)[1] + 1 + input.HEIGHT)
		assert.are.equal(chat_win, vim.w[box].kcrew_chat_win)
		assert.are.equal(box, vim.b[vim.api.nvim_win_get_buf(chat_win)].kcrew_input.win)
		assert.are.equal("kcrewinput", vim.bo[vim.api.nvim_win_get_buf(box)].filetype)
	end)

	it("names the bot in its border", function()
		local box = open_box(open_chat("mate"))
		local title = vim.api.nvim_win_get_config(box).title
		assert.is_truthy(vim.inspect(title):find("Message to Mate", 1, true))
	end)

	it("opens one box per chat window", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		input.open("mate")
		vim.cmd.stopinsert()
		assert.are.equal(box, vim.api.nvim_get_current_win())
		local count = 0
		for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
			if float.is_float(win) then
				count = count + 1
			end
		end
		assert.are.equal(1, count)
	end)

	it("follows its chat window when the window is resized", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		vim.api.nvim_set_current_win(chat_win)
		vim.cmd("rightbelow vsplit")
		vim.api.nvim_set_current_win(chat_win)
		vim.cmd("belowright new")
		vim.api.nvim_set_current_win(chat_win)
		vim.api.nvim_win_set_width(chat_win, 30)
		vim.api.nvim_win_set_height(chat_win, 14)
		vim.api.nvim_exec_autocmds("WinResized", {})
		assert.are.equal(30, vim.api.nvim_win_get_width(box))
		local last_row = vim.api.nvim_win_get_position(chat_win)[1] + vim.api.nvim_win_get_height(chat_win)
		assert.are.equal(last_row, vim.api.nvim_win_get_position(box)[1] + 1 + vim.api.nvim_win_get_height(box))
	end)

	it("reserves virtual lines under the chat as high as the box and its border", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		assert.are.equal(vim.api.nvim_win_get_height(box) + 1, padding(box))
		local buf = vim.api.nvim_win_get_buf(box)
		local lines = {}
		for number = 1, 12 do
			lines[number] = "line " .. number
		end
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
		assert.are.equal(12, vim.api.nvim_win_get_height(box))
		assert.are.equal(13, padding(box))
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
		vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
		assert.are.equal(input.HEIGHT + 1, padding(box))
	end)

	it("keeps the padding when the chat is drawn again, and drops it when the box closes", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		ui.render(vim.api.nvim_win_get_buf(chat_win))
		assert.are.equal(input.HEIGHT + 1, padding(box))
		vim.api.nvim_set_current_win(box)
		vim.cmd("normal q")
		assert.is_false(vim.api.nvim_win_is_valid(box))
		input.sync()
		local marks = vim.api.nvim_buf_get_extmarks(vim.api.nvim_win_get_buf(chat_win), float.PAD, 0, -1, {})
		assert.are.same({}, marks)
	end)

	it("keeps the last message above the box", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		vim.api.nvim_set_current_win(chat_win)
		vim.cmd("normal! gg")
		ui.scroll_to_bottom("mate")
		vim.cmd("redraw")
		local buf = vim.api.nvim_win_get_buf(chat_win)
		local last = vim.api.nvim_buf_line_count(buf)
		local row = vim.fn.screenpos(chat_win, last, 1).row
		local border = vim.api.nvim_win_get_position(box)[1]
		assert.is_true(row <= border, "last line on screen row " .. row .. ", the box starts at " .. border)
	end)

	it("moves to another window of the same chat when its chat window closes", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		vim.cmd("vsplit")
		local other = vim.api.nvim_get_current_win()
		vim.api.nvim_win_close(chat_win, true)
		support.wait(function()
			return vim.api.nvim_win_get_config(box).win == other
		end)
		assert.are.equal(other, vim.w[box].kcrew_chat_win)
	end)

	it("closes with its chat window, and when the chat window shows something else", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		vim.cmd("belowright new")
		vim.api.nvim_win_close(chat_win, true)
		support.wait(function()
			return not vim.api.nvim_win_is_valid(box)
		end)
		local second = open_chat("mate")
		local other = open_box(second)
		vim.api.nvim_win_set_buf(second, vim.api.nvim_create_buf(false, true))
		support.wait(function()
			return not vim.api.nvim_win_is_valid(other)
		end)
	end)

	it("follows the chat window to another bot", function()
		local chat_win = open_chat("mate")
		local box = open_box(chat_win)
		vim.api.nvim_set_current_win(chat_win)
		ui.open("zed")
		support.wait(function()
			return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(box)):find("bot/zed/input", 1, true) ~= nil
		end)
		assert.are.equal("zed", input.identity(vim.api.nvim_win_get_buf(box)).key)
		assert.is_truthy(vim.inspect(vim.api.nvim_win_get_config(box).title):find("Zed", 1, true))
		assert.are.equal(chat_win, vim.w[box].kcrew_chat_win)
	end)

	describe("moving", function()
		it("<C-k> in the box goes to the chat, in both modes", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(box)
			press("<C-k>")
			assert.are.equal(chat_win, vim.api.nvim_get_current_win())
			vim.api.nvim_set_current_win(box)
			vim.cmd.startinsert()
			press("<C-k>")
			assert.are.equal(chat_win, vim.api.nvim_get_current_win())
			assert.are.equal("n", vim.api.nvim_get_mode().mode)
		end)

		it("<C-j> in the chat goes to the box when it is open, else to the window below", function()
			local chat_win = open_chat("mate")
			vim.cmd("belowright new")
			local below = vim.api.nvim_get_current_win()
			vim.api.nvim_set_current_win(chat_win)
			press("<C-j>")
			assert.are.equal(below, vim.api.nvim_get_current_win())
			vim.api.nvim_set_current_win(chat_win)
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(chat_win)
			press("<C-j>")
			assert.are.equal(box, vim.api.nvim_get_current_win())
		end)

		it("<C-h> <C-l> <C-j> in the box move from the chat window", function()
			local chat_win = open_chat("mate")
			vim.cmd("rightbelow vsplit")
			local right = vim.api.nvim_get_current_win()
			vim.api.nvim_set_current_win(chat_win)
			vim.cmd("leftabove vsplit")
			local left = vim.api.nvim_get_current_win()
			vim.api.nvim_set_current_win(chat_win)
			vim.cmd("belowright split")
			local below = vim.api.nvim_get_current_win()
			vim.api.nvim_set_current_win(chat_win)
			local box = open_box(chat_win)
			for key, target in pairs({ h = left, l = right, j = below }) do
				vim.api.nvim_set_current_win(box)
				press("<C-" .. key .. ">")
				assert.are.equal(target, vim.api.nvim_get_current_win(), key)
			end
		end)

		it("stays in the box when there is no window in that direction", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(box)
			press("<C-l>")
			assert.are.equal(box, vim.api.nvim_get_current_win())
		end)
	end)

	describe("splitting", function()
		it("splits the chat window when :vsplit is run from the box, and the box stays on the chat", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			local before = vim.api.nvim_win_get_width(chat_win)
			vim.api.nvim_set_current_win(box)
			vim.cmd.vsplit()
			local created = vim.api.nvim_get_current_win()
			assert.are_not.equal(box, created)
			assert.are.equal(vim.api.nvim_win_get_buf(chat_win), vim.api.nvim_win_get_buf(created))
			assert.is_true(vim.api.nvim_win_get_width(chat_win) < before)
			assert.are.equal(chat_win, vim.api.nvim_win_get_config(box).win)
			vim.api.nvim_exec_autocmds("WinResized", {})
			assert.are.equal(vim.api.nvim_win_get_width(chat_win), vim.api.nvim_win_get_width(box))
		end)

		it("splits the chat window even when the box was entered from another window", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(chat_win)
			vim.cmd("vsplit")
			local other = vim.api.nvim_get_current_win()
			vim.cmd("enew")
			local other_width = vim.api.nvim_win_get_width(other)
			vim.api.nvim_set_current_win(box)
			vim.cmd.split()
			local created = vim.api.nvim_get_current_win()
			assert.are.equal(vim.api.nvim_win_get_buf(chat_win), vim.api.nvim_win_get_buf(created))
			assert.are.equal(other_width, vim.api.nvim_win_get_width(other))
			assert.is_true(vim.api.nvim_win_get_height(created) < vim.o.lines)
			assert.are.equal(vim.api.nvim_win_get_position(chat_win)[2], vim.api.nvim_win_get_position(created)[2])
		end)
	end)

	describe("opening a file", function()
		local path

		before_each(function()
			path = vim.fn.tempname() .. ".txt"
			vim.fn.writefile({ "one", "two", "three" }, path)
		end)

		after_each(function()
			vim.fn.delete(path)
		end)

		it("opens a vertical split to the right of the chat window, from the box", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			local chat_buf = vim.api.nvim_win_get_buf(chat_win)
			vim.api.nvim_set_current_win(box)
			keys.open_file(path, 2)
			local file_win = vim.api.nvim_get_current_win()
			assert.are.equal(path, vim.api.nvim_buf_get_name(0))
			assert.are.equal(2, vim.api.nvim_win_get_cursor(file_win)[1])
			assert.is_true(vim.api.nvim_win_get_position(file_win)[2] > vim.api.nvim_win_get_position(chat_win)[2])
			assert.are.equal(chat_buf, vim.api.nvim_win_get_buf(chat_win))
			assert.are.equal("kcrewinput", vim.bo[vim.api.nvim_win_get_buf(box)].filetype)
			assert.are.equal(chat_win, vim.api.nvim_win_get_config(box).win)
		end)

		it("opens it beside the chat from the chat window too", function()
			local chat_win = open_chat("mate")
			keys.open_file(path)
			assert.are.equal(path, vim.api.nvim_buf_get_name(0))
			assert.are_not.equal(chat_win, vim.api.nvim_get_current_win())
			assert.is_truthy(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(chat_win)):find("kcrew://", 1, true))
		end)

		it("goes to the window that already shows it, in another tab", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			local chat_tab = vim.api.nvim_get_current_tabpage()
			vim.cmd.tabnew(vim.fn.fnameescape(path))
			local file_win = vim.api.nvim_get_current_win()
			local file_tab = vim.api.nvim_get_current_tabpage()
			vim.api.nvim_set_current_tabpage(chat_tab)
			vim.api.nvim_set_current_win(box)
			local windows = #vim.api.nvim_tabpage_list_wins(chat_tab)
			keys.open_file(path, 3)
			assert.are.equal(file_win, vim.api.nvim_get_current_win())
			assert.are.equal(file_tab, vim.api.nvim_get_current_tabpage())
			assert.are.equal(3, vim.api.nvim_win_get_cursor(file_win)[1])
			assert.are.equal(windows, #vim.api.nvim_tabpage_list_wins(chat_tab))
		end)
	end)

	describe("entry mode", function()
		---Presses the keys and reads the mode they leave, before `feedkeys` with `x` ends Insert mode.
		---@param keys_ string
		---@return string
		local function mode_after(keys_)
			vim.api.nvim_feedkeys(vim.keycode(keys_ .. "<Cmd>let g:kcrew_mode = mode()<CR>"), "mx", false)
			return vim.g.kcrew_mode
		end

		it("starts Insert in the box and keeps Normal in the chat, whichever way they are entered", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(box)
			assert.are.equal("n", mode_after("<C-k>"))
			assert.are.equal(chat_win, vim.api.nvim_get_current_win())
			assert.are.equal("i", mode_after("<C-j>"))
			assert.are.equal(box, vim.api.nvim_get_current_win())
			assert.are.equal("n", mode_after("<C-k>"))
			assert.are.equal("i", mode_after("<Cmd>wincmd w<CR>"))
			assert.are.equal(box, vim.api.nvim_get_current_win())
		end)

		it("puts the chat in Normal mode when it is entered from Insert mode", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(box)
			assert.are.equal("n", mode_after("i<Cmd>wincmd w<CR>"))
			assert.are.equal(chat_win, vim.api.nvim_get_current_win())
		end)

		it("gives the box back in Normal mode when a menu returns the focus there", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(box)
			_G.kcrew_origin = require("kcrew.ui.focus").capture()
			vim.api.nvim_set_current_win(chat_win)
			local mode = mode_after("<Cmd>lua require('kcrew.ui.focus').restore(_G.kcrew_origin)<CR>")
			_G.kcrew_origin = nil
			assert.are.equal(box, vim.api.nvim_get_current_win())
			assert.are.equal("n", mode)
		end)
	end)

	describe("scrolling the chat from the box", function()
		---@param chat_win integer
		---@return integer
		local function topline(chat_win)
			return vim.fn.getwininfo(chat_win)[1].topline
		end

		it("scrolls with PageUp and PageDown in both modes, the cursor staying in the box", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(box)
			local bottom = topline(chat_win)
			press("i<PageUp>")
			support.wait(function()
				return topline(chat_win) < bottom
			end)
			local scrolled = topline(chat_win)
			local view = vim.api.nvim_win_call(chat_win, vim.fn.winsaveview)
			local expected_down = vim.api.nvim_win_call(chat_win, function()
				vim.cmd.normal({ args = { vim.keycode("8<C-e>") }, bang = true })
				local line = vim.fn.line("w0")
				vim.fn.winrestview(view)
				return line
			end)
			assert.is_true(scrolled < bottom)
			vim.cmd.stopinsert()
			press("<PageDown>")
			support.wait(function()
				return topline(chat_win) > scrolled
			end)
			assert.are.equal(expected_down, topline(chat_win))
			assert.are.equal(box, vim.api.nvim_get_current_win())
		end)

		it("keeps the scroll of PageUp when the cursor of the chat is on its last line", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			ui.scroll_to_bottom("mate")
			vim.api.nvim_set_current_win(box)
			local bottom = topline(chat_win)
			press("<PageUp>")
			support.wait(function()
				return topline(chat_win) < bottom
			end)
			local scrolled = topline(chat_win)
			ui.render(vim.api.nvim_win_get_buf(chat_win))
			assert.are.equal(scrolled, topline(chat_win))
			press("<PageDown>")
			press("<PageDown>")
			support.wait(function()
				return topline(chat_win) >= bottom
			end)
			local buf = vim.api.nvim_win_get_buf(chat_win)
			assert.are.equal(vim.api.nvim_buf_line_count(buf), vim.api.nvim_win_get_cursor(chat_win)[1])
		end)

		it("leaves PageUp and PageDown of the chat to the user's own keys", function()
			local chat_win = open_chat("mate")
			local chat_buf = vim.api.nvim_win_get_buf(chat_win)
			local found = {}
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(chat_buf, "n")) do
				found[map.lhs] = true
			end
			assert.is_nil(found["<PageUp>"])
			assert.is_nil(found["<PageDown>"])
		end)

		it("follows the chat into a zen float, above it, and back when it closes", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			local buf = vim.api.nvim_win_get_buf(chat_win)
			local zen = vim.api.nvim_open_win(buf, true, {
				relative = "editor",
				row = 1,
				col = 4,
				width = 60,
				height = 20,
				zindex = 40,
			})
			local config = vim.api.nvim_win_get_config(box)
			assert.are.equal(zen, config.win)
			assert.is_true(config.zindex > 40)
			assert.are.equal(box, float.of_chat(zen))
			assert.is_nil(float.of_chat(chat_win))
			vim.api.nvim_win_close(zen, true)
			vim.api.nvim_set_current_win(chat_win)
			support.wait(function()
				return vim.api.nvim_win_is_valid(box) and vim.api.nvim_win_get_config(box).win == chat_win
			end)
			assert.are.equal(box, float.of_chat(chat_win))
		end)

		it("shows in each chat only the sessions it created, one line each, above the box", function()
			local mate_win = open_chat("mate")
			local mate_box = open_box(mate_win)
			vim.api.nvim_set_current_win(mate_win)
			vim.cmd("vsplit")
			local zed_win = open_chat("zed")
			local activity = require("kcrew.ui.activity")
			local sessions = require("kcrew.core.sessions")
			local mate_key = chats.get("mate").slot_key
			assert.is_truthy(mate_key)
			sessions.apply_slots({
				w1 = { running = true, dm = false, title = "first worker", created_by = mate_key },
				w2 = { running = true, dm = false, title = "second worker", created_by = mate_key },
				other = { running = true, dm = false, title = "not mate's", created_by = "someone-else" },
			})
			activity.paint()
			assert.are.equal(2, activity.rows(mate_win))
			assert.are.equal(0, activity.rows(zed_win))
			local strip
			for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
				local config = vim.api.nvim_win_get_config(win)
				if config.relative ~= "" and config.win == mate_win and win ~= mate_box and config.height == 2 then
					strip = win
				end
			end
			assert.is_truthy(strip)
			local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(strip), 0, -1, false), "\n")
			assert.is_truthy(text:find("first worker", 1, true))
			assert.is_truthy(text:find("second worker", 1, true))
			assert.is_nil(text:find("not mate's", 1, true))
			assert.are.equal(vim.api.nvim_win_get_width(mate_win), vim.api.nvim_win_get_config(strip).width)
			sessions.reset()
			activity.paint()
		end)

		it("]b and [b in the box change the bot of the chat window and of the box together", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(box)
			press("]b")
			support.wait(function()
				local id = ui.identity(vim.api.nvim_win_get_buf(chat_win))
				return id ~= nil and id.key == "zed"
			end)
			local current = vim.api.nvim_get_current_win()
			assert.is_true(float.is_float(current))
			assert.are.equal(chat_win, vim.w[current].kcrew_chat_win)
			assert.are.equal("zed", input.identity(vim.api.nvim_win_get_buf(current)).key)
			vim.cmd.stopinsert()
			press("[b")
			support.wait(function()
				return ui.identity(vim.api.nvim_win_get_buf(chat_win)).key == "mate"
			end)
			assert.are.equal("mate", input.identity(vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win())).key)
		end)

		it("marks the chat read when an answer arrives while you write in the box", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			local marked = {}
			chats.mark_read = function(slug)
				table.insert(marked, slug)
			end
			vim.api.nvim_set_current_win(box)
			assert.are.equal(vim.api.nvim_win_get_buf(chat_win), ui.reading())
			require("kcrew.core.bus").emit("chat:updated", "mate")
			assert.are.same({ "mate" }, marked)
		end)

		it("marks the chat read when you enter its box, not while you are in another window", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(chat_win)
			vim.cmd("vsplit | enew")
			local other = vim.api.nvim_get_current_win()
			local marked = {}
			chats.mark_read = function(slug)
				table.insert(marked, slug)
			end
			require("kcrew.core.bus").emit("chat:updated", "mate")
			assert.are.same({}, marked)
			assert.is_nil(ui.reading())
			vim.api.nvim_set_current_win(box)
			assert.are.same({ "mate" }, marked)
			vim.api.nvim_win_close(other, true)
		end)

		it("does not run :normal from terminal mode when lazygit resizes the windows", function()
			local chat_win = open_chat("mate")
			open_box(chat_win)
			ui.scroll_to_bottom("mate")
			local get_mode = vim.api.nvim_get_mode
			vim.api.nvim_get_mode = function()
				return { mode = "t", blocking = false }
			end
			local ok, err = pcall(float.keep_visible, chat_win)
			vim.api.nvim_get_mode = get_mode
			assert.is_true(ok, err)
		end)

		it("in zen on the right split: the box of the left chat stays under the zen, tables fit the zen", function()
			vim.o.columns = 200
			local left = open_chat("mate")
			local left_box = open_box(left)
			vim.api.nvim_set_current_win(left)
			vim.cmd("vsplit")
			local right = open_chat("zed")
			input.open("zed")
			vim.cmd.stopinsert()
			assert.is_truthy(float.of_chat(right))
			vim.api.nvim_set_current_win(right)
			local buf = vim.api.nvim_win_get_buf(right)
			local zen = vim.api.nvim_open_win(buf, true, {
				relative = "editor",
				row = 1,
				col = 40,
				width = 120,
				height = 20,
				zindex = 40,
			})
			assert.is_true(vim.api.nvim_win_get_config(left_box).zindex < 40)
			local zed_box = float.of_chat(zen) --[[@as integer]]
			assert.is_true(vim.api.nvim_win_get_config(zed_box).zindex > 40)
			ui.render(buf)
			local text = vim.api.nvim_win_get_width(zen) - vim.fn.getwininfo(zen)[1].textoff
			assert.are.equal(tostring(text), require("kcrew.ui.chat.state").views[buf].layout_key)
			vim.api.nvim_win_close(zen, true)
			vim.o.columns = 80
		end)

		it("stays on its window when you move to another split of the same chat", function()
			local first = open_chat("mate")
			local box = open_box(first)
			vim.api.nvim_set_current_win(first)
			vim.cmd("vsplit")
			assert.are.equal(first, vim.api.nvim_win_get_config(box).win)
		end)

		it("comes back to the split when you leave the zen float for it", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			local zen = vim.api.nvim_open_win(vim.api.nvim_win_get_buf(chat_win), true, {
				relative = "editor",
				row = 1,
				col = 4,
				width = 60,
				height = 20,
			})
			assert.are.equal(zen, vim.api.nvim_win_get_config(box).win)
			vim.api.nvim_set_current_win(chat_win)
			assert.are.equal(chat_win, vim.api.nvim_win_get_config(box).win)
			vim.api.nvim_win_close(zen, true)
		end)

		it("leaves the window of a tab opened from the box at its full height", function()
			local chat_win = open_chat("mate")
			local box = open_box(chat_win)
			vim.api.nvim_set_current_win(box)
			local cmdheight = vim.o.cmdheight
			vim.cmd("tabnew")
			local win = vim.api.nvim_get_current_win()
			assert.are.equal(cmdheight, vim.o.cmdheight)
			assert.is_true(vim.api.nvim_win_get_height(win) > input.HEIGHT + 2)
			vim.cmd("tabclose")
		end)
	end)

	describe("cursor clear of the box", function()
		---@param win integer
		---@return integer
		local function winline(win)
			return vim.api.nvim_win_call(win, vim.fn.winline)
		end

		---@param win integer
		---@param box integer
		---@return integer Rows of the chat window the box and its bar do not cover
		local function free(win, box)
			local bar = require("kcrew.ui.input.bar")
			return vim.api.nvim_win_get_height(win) - (vim.api.nvim_win_get_height(box) + 1 + bar.rows(box))
		end

		---@param win integer
		---@return integer
		local function topline(win)
			return vim.fn.getwininfo(win)[1].topline
		end

		---@param win integer
		---@param rows integer
		---@return integer Last line of the chat whose end is on screen row `rows` or above (view at the top)
		local function line_at(win, rows)
			local buf = vim.api.nvim_win_get_buf(win)
			local last = 1
			for line = 1, vim.api.nvim_buf_line_count(buf) do
				local height = vim.api.nvim_win_text_height(win, { start_row = 0, end_row = line - 1 }).all
				if height > rows then
					break
				end
				last = line
			end
			return last
		end

		---@param win integer
		---@param box integer
		---@return integer A line that starts on a row the box covers, still inside the window
		local function covered_line(win, box)
			return line_at(win, free(win, box)) + 2
		end

		---Moves the cursor as `j` would, then lets the coalesced CursorMoved batch run.
		---@param win integer
		---@param line integer
		local function go(win, line)
			vim.api.nvim_set_current_win(win)
			vim.api.nvim_win_set_cursor(win, { line, 0 })
			vim.api.nvim_exec_autocmds("CursorMoved", { modeline = false })
			vim.wait(30, function()
				return false
			end)
		end

		---@return integer win
		---@return integer box
		local function scrolled_up()
			local win = open_chat("mate")
			local box = open_box(win)
			go(win, 1)
			vim.cmd("redraw")
			assert.are.equal(1, topline(win))
			return win, box
		end

		it("j into the covered rows scrolls the view down; the cursor stays on its line", function()
			local win, box = scrolled_up()
			local rows = free(win, box)
			local line = covered_line(win, box)
			go(win, line)
			assert.are.same({ line, 0 }, vim.api.nvim_win_get_cursor(win))
			assert.is_true(winline(win) <= rows)
			assert.is_true(topline(win) > 1)
		end)

		it("sits right above the box, not higher", function()
			local win, box = scrolled_up()
			local rows = free(win, box)
			go(win, covered_line(win, box))
			assert.is_true(winline(win) <= rows and winline(win) > rows - 3, "cursor on row " .. winline(win))
		end)

		it("a cursor above the box does not scroll the view", function()
			local win, box = scrolled_up()
			go(win, line_at(win, free(win, box) - 1))
			assert.are.equal(1, topline(win))
		end)

		it("G puts the last line above the box", function()
			local win, box = scrolled_up()
			vim.api.nvim_win_call(win, function()
				vim.cmd("normal! G")
			end)
			vim.api.nvim_exec_autocmds("CursorMoved", { modeline = false })
			vim.wait(30, function()
				return false
			end)
			local last = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(win))
			assert.are.same({ last, 0 }, vim.api.nvim_win_get_cursor(win))
			assert.is_true(winline(win) <= free(win, box))
		end)

		it("a box that grows over the cursor scrolls the view; the cursor stays", function()
			local win, box = scrolled_up()
			local line = line_at(win, free(win, box) - 1)
			go(win, line)
			local buf = vim.api.nvim_win_get_buf(box)
			local lines = {}
			for number = 1, 12 do
				lines[number] = "line " .. number
			end
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
			vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
			assert.are.same({ line, 0 }, vim.api.nvim_win_get_cursor(win))
			assert.is_true(winline(win) <= free(win, box))
			assert.is_true(topline(win) > 1)
		end)

		it("a wrapped long line counts every screen row it takes", function()
			local win, box = scrolled_up()
			local buf = vim.api.nvim_win_get_buf(win)
			vim.bo[buf].modifiable = true
			vim.api.nvim_buf_set_lines(buf, 3, 4, false, { string.rep("word ", 60) })
			vim.bo[buf].modifiable = false
			vim.wo[win].wrap = true
			local rows = free(win, box)
			local line = covered_line(win, box)
			go(win, line)
			assert.are.same({ line, 0 }, vim.api.nvim_win_get_cursor(win))
			assert.is_true(winline(win) <= rows)
			assert.is_true(topline(win) > 1)
		end)

		it("counts the bar of waiting bots as covered", function()
			local win, box = scrolled_up()
			local bar = require("kcrew.ui.input.bar")
			local rows = bar.rows
			bar.rows = function()
				return 2
			end
			local line = covered_line(win, box)
			go(win, line)
			assert.is_true(winline(win) <= free(win, box))
			bar.rows = rows
			assert.are.same({ line, 0 }, vim.api.nvim_win_get_cursor(win))
		end)

		it("is skipped in terminal mode", function()
			local win, box = scrolled_up()
			local real = vim.api.nvim_get_mode
			rawset(vim.api, "nvim_get_mode", function()
				return { mode = "t", blocking = false }
			end)
			go(win, covered_line(win, box))
			rawset(vim.api, "nvim_get_mode", real)
			assert.are.equal(1, topline(win))
		end)

		it("does not fight a mouse drag, and scrolls when it ends", function()
			local win, box = scrolled_up()
			float._set_dragging(true)
			go(win, covered_line(win, box))
			assert.are.equal(1, topline(win))
			float._set_dragging(false)
			float.clear_cursor(win)
			assert.is_true(winline(win) <= free(win, box))
		end)

		it("scrolls once for a burst of moves", function()
			local win, box = scrolled_up()
			local rows = free(win, box)
			local base = covered_line(win, box)
			local real = vim.fn.winrestview
			local count = 0
			vim.fn.winrestview = function(...)
				count = count + 1
				return real(...)
			end
			vim.api.nvim_set_current_win(win)
			for step = 1, 3 do
				vim.api.nvim_win_set_cursor(win, { base + step - 1, 0 })
				vim.api.nvim_exec_autocmds("CursorMoved", { modeline = false })
			end
			vim.wait(30, function()
				return false
			end)
			vim.fn.winrestview = real
			assert.are.equal(1, count)
			assert.is_true(winline(win) <= rows)
		end)

		it("gives focus back as it was: the chat window, its cursor and mode", function()
			local win, box = scrolled_up()
			local line = covered_line(win, box)
			go(win, line)
			assert.are.equal(win, vim.api.nvim_get_current_win())
			assert.are.same({ line, 0 }, vim.api.nvim_win_get_cursor(win))
			assert.are.equal("n", vim.api.nvim_get_mode().mode)
		end)
	end)

	describe("with input.layout = split", function()
		it("keeps the box as a split under the chat", function()
			require("kcrew.config").setup({ input = { layout = "split" } })
			local chat_win = open_chat("mate")
			input.open("mate")
			vim.cmd.stopinsert()
			local box = vim.api.nvim_get_current_win()
			assert.is_false(float.is_float(box))
			assert.are.equal("", vim.api.nvim_win_get_config(box).relative)
			assert.is_nil(float.of_chat(chat_win))
			assert.are.equal(0, padding(box))
			assert.is_truthy(vim.wo[box].winbar:find("Message to Mate", 1, true))
		end)
	end)
end)
