local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew chat bubbles", function()
	local render

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		render = require("kcrew.ui.render")
	end)

	---@param text string
	---@return KcrewMessage[]
	local function exchange(text)
		return {
			{ id = "u", role = "user", raw_role = "user", text = text, ts = 0 },
			{ id = "a", role = "assistant", raw_role = "assistant", text = "an answer" },
		}
	end

	describe("render", function()
		it("keeps today's lines when no bubble is asked", function()
			local out = render.build(exchange("hello"), { bot_name = "Mate", now = 0 })
			assert.are.equal("  hello", out.lines[2])
			assert.are.same({}, out.pads)
		end)

		it("pads the header and the body of your messages, never the bot's", function()
			local out = render.build(exchange("hello"), {
				bot_name = "Mate",
				now = 0,
				bubble = { width = 60, margin = 20 },
			})
			assert.are.equal("hello", out.lines[2])
			assert.are.equal("▎ Mate", out.lines[4])
			local header = vim.fn.strdisplaywidth(out.lines[1])
			assert.are.same({ { lnum = 1, cols = 60 - header }, { lnum = 2, cols = 20 } }, out.pads)
		end)

		it("wraps your lines to the column that is left, at spaces", function()
			local out = render.build(exchange(string.rep("word ", 20)), {
				bot_name = "Mate",
				now = 0,
				bubble = { width = 40, margin = 20 },
			})
			for lnum = 2, 6 do
				assert.is_true(vim.fn.strdisplaywidth(out.lines[lnum]) <= 20, out.lines[lnum])
			end
			assert.are.equal("word word word word", out.lines[2])
			local padded = vim.tbl_filter(function(pad)
				return pad.lnum > 1 and out.lines[pad.lnum] ~= ""
			end, out.pads)
			assert.are.equal(5, #padded)
		end)

		it("cuts a word longer than the column", function()
			local out = render.build(exchange(string.rep("x", 45)), {
				bot_name = "Mate",
				now = 0,
				bubble = { width = 40, margin = 20 },
			})
			assert.are.same({ string.rep("x", 20), string.rep("x", 20), string.rep("x", 5) }, {
				out.lines[2],
				out.lines[3],
				out.lines[4],
			})
		end)

		it("does not pad blank lines", function()
			local out = render.build(exchange("a\n\nb"), {
				bot_name = "Mate",
				now = 0,
				bubble = { width = 40, margin = 20 },
			})
			local lnums = vim.tbl_map(function(pad)
				return pad.lnum
			end, out.pads)
			assert.are.same({ 1, 2, 4 }, lnums)
		end)
	end)

	describe("options", function()
		it("defaults to bubbles with a 0.35 margin", function()
			local chat = require("kcrew.config").get().chat
			assert.are.equal("bubbles", chat.layout)
			assert.are.equal(0.35, chat.bubble_margin)
		end)

		it("accepts the documented values", function()
			local config = require("kcrew.config")
			assert.are.same({}, config.setup({ chat = { layout = "flat", bubble_margin = 0.6 } }))
			assert.are.equal("flat", config.get().chat.layout)
			assert.are.equal(0.6, config.get().chat.bubble_margin)
		end)

		it("refuses the others and keeps the defaults", function()
			local config = require("kcrew.config")
			assert.are.equal(2, #config.setup({ chat = { layout = "wide", bubble_margin = 0.7 } }))
			assert.are.equal(1, #config.setup({ chat = { bubble_margin = 0.05 } }))
			assert.are.equal(1, #config.setup({ chat = { bubble_margin = "0.3" } }))
			assert.are.equal("bubbles", config.get().chat.layout)
			assert.are.equal(0.35, config.get().chat.bubble_margin)
		end)
	end)

	describe("in a window", function()
		local ui, chat_api, bots, restore

		---@return integer
		local function open()
			ui.open("mate")
			local buf = vim.api.nvim_get_current_buf()
			support.wait(function()
				return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= "Loading…"
			end)
			return buf
		end

		---@param buf integer
		---@return table<integer, integer> Columns of virtual margin by 0-based row
		local function pads(buf)
			local out = {}
			for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ui.PAD_NAMESPACE, 0, -1, { details = true })) do
				local detail = mark[4]
				assert.are.equal("inline", detail.virt_text_pos)
				assert.are.equal(0, mark[3])
				out[mark[2]] = vim.fn.strdisplaywidth(detail.virt_text[1][1])
			end
			return out
		end

		before_each(function()
			vim.g.loaded_kcrew = nil
			pcall(vim.api.nvim_del_user_command, "Kcrew")
			vim.cmd("runtime plugin/kcrew.lua")
			require("kcrew.config").reset()
			ui = require("kcrew.ui.chat")
			chat_api = require("kcrew.api.chat")
			bots = require("kcrew.core.bots")
			require("kcrew.core.chats").reset()
			ui.reset()
			require("kcrew.core.connection").state = function()
				return "online"
			end
			bots.list = function()
				return { { slug = "mate", display = "Mate", slot_key = "slot-mate", state = "idle" } }
			end
			chat_api.history = function(_, _, cb)
				cb({
					messages = {
						{ id = "m1", role = "user", raw_role = "user", text = "hello there" },
						{ id = "m2", role = "assistant", raw_role = "assistant", text = "hi" },
					},
					skipped = 0,
					total = 2,
					has_more = false,
					next_before = 0,
					running = false,
					etag = '"e1"',
				}, nil, false)
			end
			_, restore = helpers.capture_notifications()
			vim.cmd("silent! %bwipeout!")
		end)

		after_each(function()
			restore()
			vim.cmd("silent! %bwipeout!")
		end)

		it("sizes the margin from the text width of the window", function()
			local buf = open()
			local win = vim.api.nvim_get_current_win()
			local width = vim.api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
			local margin = math.floor(width * 0.35)
			local found = pads(buf)
			assert.are.equal(margin, found[1])
			assert.are.equal(width - vim.fn.strdisplaywidth(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]), found[0])
			assert.is_nil(found[3])
			assert.is_nil(found[4])
		end)

		it("yanks the text of your message without the margin", function()
			local buf = open()
			vim.api.nvim_win_set_cursor(0, { 2, 0 })
			vim.cmd("normal! yy")
			assert.are.equal("hello there\n", vim.fn.getreg('"'))
			assert.are.equal("hello there", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1])
		end)

		it("computes the margin again when the window changes width", function()
			local buf = open()
			local before = pads(buf)[1]
			local chat_win = vim.api.nvim_get_current_win()
			vim.cmd("vsplit | enew")
			vim.api.nvim_win_set_width(chat_win, 40)
			vim.api.nvim_exec_autocmds("WinResized", {})
			local width = 40 - vim.fn.getwininfo(chat_win)[1].textoff
			assert.are.equal(math.floor(width * 0.35), pads(buf)[1])
			assert.is_true(pads(buf)[1] < before)
		end)

		it("uses the widest window when the chat is shown twice", function()
			local buf = open()
			local first = vim.api.nvim_get_current_win()
			vim.cmd("vsplit")
			vim.api.nvim_win_set_width(first, 30)
			vim.api.nvim_exec_autocmds("WinResized", {})
			local second = vim.api.nvim_get_current_win()
			local width = vim.api.nvim_win_get_width(second) - vim.fn.getwininfo(second)[1].textoff
			assert.are.equal(math.floor(width * 0.35), pads(buf)[1])
		end)

		it("draws nothing virtual and keeps the indent in the flat layout", function()
			require("kcrew.config").get().chat.layout = "flat"
			local buf = open()
			assert.are.same({}, pads(buf))
			assert.are.equal("  hello there", vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1])
		end)

		it("keeps the margin and the cursor through a new render", function()
			local buf = open()
			vim.api.nvim_win_set_cursor(0, { 2, 0 })
			local before = vim.deepcopy(pads(buf))
			ui.render(buf)
			assert.are.same(before, pads(buf))
			assert.are.equal(2, vim.api.nvim_win_get_cursor(0)[1])
		end)
	end)
end)
