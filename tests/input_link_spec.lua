local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.ui.input link to its chat", function()
	local ui, input, chats, sent, notified, restore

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

	---@param win integer
	---@return string
	local function name_in(win)
		return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win))
	end

	---@return integer[]
	local function input_windows()
		local found = {}
		for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
			if input.identity(vim.api.nvim_win_get_buf(win)) then
				table.insert(found, win)
			end
		end
		return found
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		require("kcrew.config").reset()
		require("kcrew.config").setup({ input = { layout = "split" } })
		ui = require("kcrew.ui.chat")
		input = require("kcrew.ui.input")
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
		require("kcrew.api.chat").history = function(_, _, cb)
			cb({
				messages = { { id = "m1", role = "user", raw_role = "user", text = "hello" } },
				skipped = 0,
				total = 1,
				has_more = false,
				next_before = 0,
				running = false,
				etag = '"e1"',
			}, nil, false)
		end
		sent = {}
		chats.send = function(slug, text, cb)
			table.insert(sent, { slug = slug, text = text })
			cb(true)
		end
		notified, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		restore()
		vim.cmd("silent! %bwipeout!")
	end)

	it("follows the chat window when it shows another bot", function()
		local chat_win = open_chat("mate")
		input.open("mate")
		vim.cmd.stopinsert()
		local input_win = vim.api.nvim_get_current_win()
		vim.api.nvim_set_current_win(chat_win)
		ui.open("zed")
		assert.is_truthy(name_in(chat_win):find("bot/zed", 1, true))
		assert.are.equal(1, #input_windows())
		assert.are.equal(input_win, input_windows()[1])
		assert.is_truthy(name_in(input_win):find("bot/zed/input", 1, true))
		assert.are.equal("zed", input.identity(vim.api.nvim_win_get_buf(input_win)).key)
		assert.are.equal(chat_win, vim.w[input_win].kcrew_chat_win)
		local pair = vim.b[vim.api.nvim_win_get_buf(chat_win)].kcrew_input
		assert.are.equal(input_win, pair.win)
		assert.is_truthy(vim.wo[input_win].winbar:find("Zed", 1, true))
	end)

	it("sends to the chat of the box, and keeps one draft per chat", function()
		local chat_win = open_chat("mate")
		input.open("mate")
		vim.cmd.stopinsert()
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "for mate" })
		vim.api.nvim_set_current_win(chat_win)
		ui.open("zed")
		local input_win = input_windows()[1]
		vim.api.nvim_set_current_win(input_win)
		assert.are.same({ "" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "for zed" })
		input.send(vim.api.nvim_get_current_buf())
		assert.are.same({ { slug = "zed", text = "for zed" } }, sent)
		vim.api.nvim_set_current_win(chat_win)
		ui.open("mate")
		vim.api.nvim_set_current_win(input_windows()[1])
		assert.are.same({ "for mate" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
	end)

	it("refuses to send when the chat beside the box is another one", function()
		local chat_win = open_chat("mate")
		input.open("mate")
		vim.cmd.stopinsert()
		local buf = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "oops" })
		local other = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_win_set_buf(chat_win, other)
		input.send(buf)
		assert.are.same({}, sent)
		assert.is_truthy(notified[#notified].message:find("Not sent", 1, true))
	end)

	it("closes the box with its chat window", function()
		local chat_win = open_chat("mate")
		input.open("mate")
		vim.cmd.stopinsert()
		vim.api.nvim_set_current_win(chat_win)
		vim.cmd.close()
		support.wait(function()
			return #input_windows() == 0
		end)
		assert.are.equal(0, #input_windows())
	end)

	it("closes the box when the chat window shows something else", function()
		local chat_win = open_chat("mate")
		input.open("mate")
		vim.cmd.stopinsert()
		vim.api.nvim_win_set_buf(chat_win, vim.api.nvim_create_buf(false, true))
		support.wait(function()
			return #input_windows() == 0
		end)
		assert.are.equal(0, #input_windows())
	end)

	it("skips a window closed while it syncs", function()
		open_chat("mate")
		input.open("mate")
		vim.cmd.stopinsert()
		local list_wins = vim.api.nvim_list_wins
		vim.api.nvim_list_wins = function()
			local wins = list_wins()
			table.insert(wins, 1, 999999)
			return wins
		end
		local ok, err = pcall(input.sync)
		vim.api.nvim_list_wins = list_wins
		assert.is_true(ok, err)
		assert.are.equal(1, #input_windows())
	end)

	describe("<CR>", function()
		local menus

		before_each(function()
			menus = 0
			package.loaded["honcho"] = {
				menu = function()
					menus = menus + 1
				end,
			}
		end)

		after_each(function()
			package.loaded["honcho"] = nil
		end)

		it("opens the menu of the paired chat in Normal mode and sends nothing", function()
			local chat_win = open_chat("mate")
			input.open("mate")
			vim.cmd.stopinsert()
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "draft" })
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			assert.are.equal(1, menus)
			assert.are.same({}, sent)
			assert.are.equal(chat_win, vim.api.nvim_get_current_win())
			assert.is_truthy(name_in(chat_win):find("bot/mate", 1, true))
		end)

		it("targets the chat the box follows to", function()
			local chat_win = open_chat("mate")
			input.open("mate")
			vim.cmd.stopinsert()
			vim.api.nvim_set_current_win(chat_win)
			ui.open("zed")
			vim.api.nvim_set_current_win(input_windows()[1])
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			assert.are.equal(chat_win, vim.api.nvim_get_current_win())
			assert.is_truthy(name_in(vim.api.nvim_get_current_win()):find("bot/zed", 1, true))
			assert.are.equal(1, menus)
		end)

		it("sends in Insert mode", function()
			open_chat("mate")
			input.open("mate")
			vim.cmd.stopinsert()
			vim.api.nvim_buf_set_lines(0, 0, -1, false, { "hi" })
			vim.api.nvim_feedkeys("A" .. vim.keycode("<CR>"), "x", false)
			support.wait(function()
				return #sent == 1
			end)
			assert.are.same({ { slug = "mate", text = "hi" } }, sent)
			assert.are.equal(0, menus)
		end)
	end)

	describe("window keys", function()
		---@return table<string, boolean>
		local function mapped(buf)
			local seen = {}
			for _, mode in ipairs({ "n", "i" }) do
				for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
					seen[mode .. map.lhs:lower()] = map.noremap == 1 and map.desc ~= nil
				end
			end
			return seen
		end

		it("maps <C-h/j/k/l> in Insert and Normal mode, non-recursive and described", function()
			open_chat("mate")
			input.open("mate")
			local seen = mapped(0)
			for _, key in ipairs({ "h", "j", "k", "l" }) do
				assert.is_true(seen["n<c-" .. key .. ">"], "n " .. key)
				assert.is_true(seen["i<c-" .. key .. ">"], "i " .. key)
			end
		end)

		it("moves from the box to the chat above with <C-k> in Insert mode", function()
			local chat_win = open_chat("mate")
			input.open("mate")
			vim.api.nvim_feedkeys("i" .. vim.keycode("<C-k>"), "x", false)
			assert.are.equal(chat_win, vim.api.nvim_get_current_win())
			assert.are_not.equal("i", vim.api.nvim_get_mode().mode)
		end)

		it("leaves <C-j> alone when input.window_keys is false", function()
			require("kcrew.config").get().input.window_keys = false
			open_chat("mate")
			input.open("mate")
			assert.is_nil(mapped(0)["i<c-j>"])
		end)
	end)
end)
