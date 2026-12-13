local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew your messages", function()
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

	---@param out KcrewRendered
	---@return KcrewMark[]
	local function backgrounds(out)
		return vim.tbl_filter(function(mark)
			return mark.group == "KcrewUserMessage"
		end, out.marks)
	end

	describe("render", function()
		it("keeps your lines on the left, indented, never cut", function()
			local long = string.rep("word ", 40)
			local out = render.build(exchange(long), { bot_name = "Mate", now = 0 })
			assert.are.equal("  " .. long, out.lines[2])
			assert.are.equal("▎ Mate", out.lines[4])
		end)

		it("paints your message to the right edge, header to last line", function()
			local out = render.build(exchange("a\n\nb"), { bot_name = "Mate", now = 0 })
			local found = backgrounds(out)
			assert.are.equal(1, #found)
			assert.are.same({ 1, 5, true }, { found[1].lnum, found[1].end_lnum, found[1].hl_eol })
		end)

		it("draws a rule above and below your message, none for the bot", function()
			local out = render.build(exchange("a\nb"), { bot_name = "Mate", now = 0 })
			assert.are.same({ { lnum = 1, above = true }, { lnum = 3, above = false } }, out.rules)
		end)

		it("keeps the marks ordered by line", function()
			local out = render.build(exchange("see `x` and @lua/a.lua"), { bot_name = "Mate", now = 0 })
			for position = 2, #out.marks do
				assert.is_true(out.marks[position - 1].lnum <= out.marks[position].lnum)
			end
		end)

		it("keeps a code block of your message above the background", function()
			local out = render.build(exchange("```\nx\n```"), { bot_name = "Mate", now = 0 })
			local block = vim.tbl_filter(function(mark)
				return mark.group == "KcrewCodeBlock"
			end, out.marks)[1]
			assert.is_true(block.priority > backgrounds(out)[1].priority)
		end)

		it("gives the same rules when only the last message is built again", function()
			local messages = exchange("hello")
			table.insert(messages, { id = "u2", role = "user", raw_role = "user", text = "again", ts = 0 })
			local full = render.build(messages, { bot_name = "Mate", now = 0 })
			local tail = render.build_tail(full, messages, { bot_name = "Mate", now = 0 }, 3)
			assert.is_not_nil(tail)
			---@cast tail -nil
			assert.are.same(full.rules, tail.rules)
			assert.are.same(backgrounds(full), backgrounds(tail))
		end)
	end)

	describe("options", function()
		it("ignores the old layout options with a warning", function()
			local config = require("kcrew.config")
			local errors = config.setup({ chat = { layout = "bubbles", bubble_margin = 0.35 } })
			assert.are.equal(2, #errors)
			for _, err in ipairs(errors) do
				assert.is_truthy(err:find("was removed and is ignored", 1, true))
			end
			assert.is_nil(config.get().chat.layout)
		end)
	end)

	describe("highlights", function()
		it("tints the background from KcrewUser over Normal", function()
			vim.api.nvim_set_hl(0, "Normal", { fg = 0xffffff, bg = 0x000000 })
			vim.api.nvim_set_hl(0, "KcrewUser", { fg = 0x6464c8 })
			local spec = require("kcrew.ui.highlights").derive().KcrewUserMessage
			assert.are.equal(0x0c0c18, spec.bg)
			vim.api.nvim_set_hl(0, "KcrewUser", { link = "DiagnosticInfo" })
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
		---@return { row: integer, above: boolean }[]
		local function rules(buf)
			local out = {}
			local marks = vim.api.nvim_buf_get_extmarks(buf, ui.RULE_NAMESPACE, 0, -1, { details = true })
			for _, mark in ipairs(marks) do
				local detail = mark[4]
				assert.are.equal("KcrewUserBorder", detail.virt_lines[1][1][2])
				table.insert(out, { row = mark[2], above = detail.virt_lines_above or false })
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
						{ id = "m0", role = "assistant", raw_role = "assistant", text = "welcome" },
						{ id = "m1", role = "user", raw_role = "user", text = "hello there" },
						{ id = "m2", role = "assistant", raw_role = "assistant", text = "hi" },
					},
					skipped = 0,
					total = 3,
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

		it("draws the rules as virtual lines, no line added", function()
			local buf = open()
			assert.are.same({ { row = 3, above = true }, { row = 4, above = false } }, rules(buf))
			assert.are.equal("  hello there", vim.api.nvim_buf_get_lines(buf, 4, 5, false)[1])
		end)

		it("yanks the text of your message without the rules", function()
			open()
			vim.api.nvim_win_set_cursor(0, { 5, 0 })
			vim.cmd("normal! yy")
			assert.are.equal("  hello there\n", vim.fn.getreg('"'))
		end)

		it("keeps the rules and the cursor through a new render", function()
			local buf = open()
			vim.api.nvim_win_set_cursor(0, { 5, 0 })
			local before = rules(buf)
			ui.render(buf)
			assert.are.same(before, rules(buf))
			assert.are.equal(5, vim.api.nvim_win_get_cursor(0)[1])
		end)
	end)
end)
