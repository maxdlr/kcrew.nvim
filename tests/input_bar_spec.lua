local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.ui.input.bar", function()
	local ui, input, float, bar, bots, roster, restore

	---@param keys_ string
	local function press(keys_)
		vim.api.nvim_feedkeys(vim.keycode(keys_), "mx", false)
	end

	---@return integer chat_win
	---@return integer box
	local function open_box()
		ui.open("mate")
		local chat_win = vim.api.nvim_get_current_win()
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= "Loading…"
		end)
		input.open("mate")
		vim.cmd.stopinsert()
		return chat_win, float.of_chat(chat_win) --[[@as integer]]
	end

	---@param slug string
	---@param state KcrewBotState
	---@param unread boolean?
	local function set(slug, state, unread)
		for _, bot in ipairs(roster) do
			if bot.slug == slug then
				bot.state, bot.unread = state, unread or false
			end
		end
		require("kcrew.core.bus").emit("bots:updated", roster)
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
		bar = require("kcrew.ui.input.bar")
		bots = require("kcrew.core.bots")
		require("kcrew.core.chats").reset()
		ui.reset()
		input.reset()
		require("kcrew.core.connection").state = function()
			return "online"
		end
		roster = {
			{ slug = "mate", display = "Mate", slot_key = "slot-mate", state = "idle", unread = false },
			{ slug = "case", display = "Case", slot_key = "slot-case", state = "idle", unread = false },
			{ slug = "zed", display = "Zed", slot_key = "slot-zed", state = "idle", unread = false },
		}
		bots.list = function()
			return roster
		end
		require("kcrew.api.chat").history = function(_, _, cb)
			cb({
				messages = { { id = "m1", role = "assistant", raw_role = "assistant", text = "hi" } },
				skipped = 0,
				total = 1,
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

	describe("layout", function()
		it("puts the most urgent first and leaves out the bot of the box", function()
			set("zed", "idle", true)
			set("case", "approval")
			set("mate", "question")
			local waiting = bar.waiting("mate")
			assert.are.same({ "case", "zed" }, {
				waiting[1].bot.slug,
				waiting[2].bot.slug,
			})
			assert.are.same({ "approval", "unread" }, { waiting[1].reason, waiting[2].reason })
		end)

		it("shows what fits and the count of the rest", function()
			local entry = function(name, reason)
				return { bot = { slug = name, display = name }, reason = reason }
			end
			local line, items =
				bar.layout({ entry("Case", "approval"), entry("Zed", "unread"), entry("Eve", "question") }, 42)
			assert.are.equal(" [ Case - approval ]  [ Zed - unread ]  +1", line)
			assert.are.equal(2, #items)
			assert.are.equal("[ Zed - unread ]", line:sub(items[2].first + 1, items[2].last))
		end)
	end)

	describe("under the box", function()
		it("is hidden while no other bot waits, and appears when one does", function()
			local chat_win, box = open_box()
			assert.is_nil(bar.of_box(box))
			local bottom = vim.api.nvim_win_get_config(box).row
			set("case", "approval")
			support.wait(function()
				return bar.of_box(box) ~= nil
			end)
			local win = bar.of_box(box) --[[@as integer]]
			assert.are.equal(chat_win, vim.api.nvim_win_get_config(win).win)
			assert.are.equal(bottom - bar.ROWS, vim.api.nvim_win_get_config(box).row)
			assert.are.equal(
				" [ Case - approval ]",
				vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, 1, false)[1]
			)
			assert.is_truthy(vim.api.nvim_win_get_config(win).title[1][1]:find("1 bot waiting", 1, true))
			set("case", "idle")
			support.wait(function()
				return bar.of_box(box) == nil
			end)
			assert.are.equal(bottom, vim.api.nvim_win_get_config(box).row)
		end)

		it("stays hidden when input.bots_bar is false", function()
			require("kcrew.config").setup({ input = { bots_bar = false } })
			local _, box = open_box()
			set("case", "approval")
			vim.wait(50)
			assert.is_nil(bar.of_box(box))
		end)

		it("closes with the box", function()
			local _, box = open_box()
			set("case", "approval")
			support.wait(function()
				return bar.of_box(box) ~= nil
			end)
			local win = bar.of_box(box) --[[@as integer]]
			vim.api.nvim_win_close(box, true)
			support.wait(function()
				return not vim.api.nvim_win_is_valid(win)
			end)
		end)
	end)

	describe("keys", function()
		---@return integer chat_win
		---@return integer box
		---@return integer bar_win
		local function with_bar()
			local chat_win, box = open_box()
			set("case", "approval")
			set("zed", "idle", true)
			support.wait(function()
				return bar.of_box(box) ~= nil
			end)
			return chat_win, box, bar.of_box(box) --[[@as integer]]
		end

		it("<C-j> in the box enters the bar on the first bot, <C-k> goes back", function()
			local _, box, win = with_bar()
			vim.api.nvim_set_current_win(box)
			press("<C-j>")
			assert.are.equal(win, vim.api.nvim_get_current_win())
			assert.are.equal(1, vim.api.nvim_win_get_cursor(win)[2])
			press("<C-k>")
			assert.are.equal(box, vim.api.nvim_get_current_win())
		end)

		it("<C-j> in the bar goes to the window below the chat, else stays", function()
			local chat_win, box, win = with_bar()
			vim.api.nvim_set_current_win(win)
			press("<C-j>")
			assert.are.equal(win, vim.api.nvim_get_current_win())
			vim.api.nvim_set_current_win(chat_win)
			vim.cmd("belowright split")
			local below = vim.api.nvim_get_current_win()
			vim.cmd("enew")
			vim.api.nvim_set_current_win(box)
			press("<C-j>")
			press("<C-j>")
			assert.are.equal(below, vim.api.nvim_get_current_win())
		end)

		it("<C-j> in the box goes to the window below when there is no bar", function()
			local chat_win, box = open_box()
			vim.api.nvim_set_current_win(chat_win)
			vim.cmd("belowright split")
			local below = vim.api.nvim_get_current_win()
			vim.cmd("enew")
			vim.api.nvim_set_current_win(box)
			press("<C-j>")
			assert.are.equal(below, vim.api.nvim_get_current_win())
		end)

		it("<Tab> and <S-Tab> go from bot to bot, wrapping around", function()
			local _, box, win = with_bar()
			vim.api.nvim_set_current_win(box)
			press("<C-j>")
			local line = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, 1, false)[1]
			local zed = line:find("[ Zed", 1, true) - 1
			press("<Tab>")
			assert.are.equal(zed, vim.api.nvim_win_get_cursor(win)[2])
			press("<Tab>")
			assert.are.equal(1, vim.api.nvim_win_get_cursor(win)[2])
			press("<S-Tab>")
			assert.are.equal(zed, vim.api.nvim_win_get_cursor(win)[2])
		end)

		it("l, <Right> go to the next bot and h, <Left> to the previous one, like <Tab>", function()
			local _, box, win = with_bar()
			vim.api.nvim_set_current_win(box)
			press("<C-j>")
			local line = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, 1, false)[1]
			local zed = line:find("[ Zed", 1, true) - 1
			for _, keys in ipairs({ { "l", "h" }, { "<Right>", "<Left>" }, { "w", "b" }, { "e", "ge" } }) do
				press(keys[1])
				assert.are.equal(zed, vim.api.nvim_win_get_cursor(win)[2], keys[1])
				press(keys[2])
				assert.are.equal(1, vim.api.nvim_win_get_cursor(win)[2], keys[2])
			end
		end)

		it("colors each bot with its own color", function()
			local _, _, win = with_bar()
			local buf = vim.api.nvim_win_get_buf(win)
			local groups = {}
			for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, bar.NAMESPACE, 0, -1, { details = true })) do
				table.insert(groups, mark[4].hl_group)
			end
			local highlights = require("kcrew.ui.highlights")
			assert.are.same({ highlights.for_bot("case"), highlights.for_bot("zed") }, groups)
		end)

		it("<CR> shows that bot in the chat window and writes to it", function()
			local chat_win, box = with_bar()
			vim.api.nvim_set_current_win(box)
			press("<C-j>")
			press("<CR>")
			support.wait(function()
				local id = ui.identity(vim.api.nvim_win_get_buf(chat_win))
				return id ~= nil and id.key == "case"
			end)
			local current = vim.api.nvim_get_current_win()
			assert.is_true(float.is_float(current))
			assert.are.equal("case", input.identity(vim.api.nvim_win_get_buf(current)).key)
		end)

		it("<CR> goes to the split that already shows that bot, the chat window keeps its bot", function()
			local chat_win, box = with_bar()
			vim.api.nvim_set_current_win(chat_win)
			vim.cmd("vsplit")
			ui.open("case")
			local case_win = vim.api.nvim_get_current_win()
			local case_buf = vim.api.nvim_get_current_buf()
			support.wait(function()
				return vim.api.nvim_buf_get_lines(case_buf, 0, 1, false)[1] ~= "Loading…"
			end)
			vim.api.nvim_set_current_win(box)
			press("<C-j>")
			press("<CR>")
			assert.are.equal("mate", ui.identity(vim.api.nvim_win_get_buf(chat_win)).key)
			local current = vim.api.nvim_get_current_win()
			assert.are.equal(case_win, vim.w[current].kcrew_chat_win)
		end)

		it("opening a bot from the bar (the B list) shows it in the chat window, not in the bar", function()
			local chat_win, _, win = with_bar()
			vim.api.nvim_set_current_win(win)
			local ok, err = pcall(ui.open, "case")
			assert.is_true(ok, err)
			assert.are.equal("case", ui.identity(vim.api.nvim_win_get_buf(chat_win)).key)
			assert.are.equal("kcrewbar", vim.bo[vim.api.nvim_win_get_buf(win)].filetype)
		end)

		it("B opens the list of the bots", function()
			local _, box = with_bar()
			local opened = false
			require("kcrew").bots = function()
				opened = true
			end
			vim.api.nvim_set_current_win(box)
			press("<C-j>")
			press("B")
			assert.is_true(opened)
		end)
	end)
end)
