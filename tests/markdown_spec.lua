local markdown = require("kcrew.ui.markdown")
local render = require("kcrew.ui.render")

describe("kcrew.ui.markdown", function()
	describe("align_tables", function()
		it("pads the cells so the columns line up and keeps the number of lines", function()
			local out = markdown.align_tables({ "| name | n |", "|---|---|", "| a | 12345 |", "| long name | 1 |" })
			assert.are.same({
				"| name      | n     |",
				"| --------- | ----- |",
				"| a         | 12345 |",
				"| long name | 1     |",
			}, out)
		end)

		it("follows the alignment of the delimiter row", function()
			local out = markdown.align_tables({ "| a | b | c |", "|:--|--:|:-:|", "| 1 | 2 | 3 |" })
			assert.are.same({ "| a   |   b |  c  |", "| --- | --: | :-: |", "| 1   |   2 |  3  |" }, out)
		end)

		it("measures the display width, not the bytes", function()
			local out = markdown.align_tables({ "| é | 日本 |", "|---|---|", "| abc | x |" })
			assert.are.equal(vim.fn.strdisplaywidth(out[1]), vim.fn.strdisplaywidth(out[3]))
		end)

		it("keeps an escaped pipe inside its cell", function()
			local out = markdown.align_tables({ "| a \\| b | c |", "|---|---|", "| 1 | 2 |" })
			assert.are.equal("| a \\| b | c   |", out[1])
		end)

		it("aligns the tables of a ```md fence and leaves the other fences alone", function()
			local code = { "```lua", "| a | b |", "|---|---|", "```" }
			assert.are.same(code, markdown.align_tables(code))
			local out = markdown.align_tables({ "```md", "| a | bbbb |", "|---|---|", "```", "after" })
			assert.are.same({ "```md", "| a   | bbbb |", "| --- | ---- |", "```", "after" }, out)
		end)

		it("leaves a table alone while its delimiter row has not arrived", function()
			local lines = { "text", "| a | b |", "" }
			assert.are.same(lines, markdown.align_tables(lines))
		end)

		it("pads a row that has fewer cells than the header", function()
			local out = markdown.align_tables({ "| a | b |", "|---|---|", "| 1 |" })
			assert.are.equal("| 1   |     |", out[3])
		end)
	end)

	describe("bot colors", function()
		it("draws the table rules in the color of the pipes, never italic like a comment", function()
			vim.api.nvim_set_hl(0, "Comment", { fg = 0x777777, italic = true })
			vim.api.nvim_set_hl(0, "@punctuation.special.markdown", { fg = 0x3366ff })
			local rule = require("kcrew.ui.highlights").derive().KcrewTableRule
			assert.are.same({ fg = 0x3366ff }, rule)
			vim.api.nvim_set_hl(0, "@punctuation.special.markdown", {})
		end)

		it("gives a bot always the same of the five colors", function()
			local highlights = require("kcrew.ui.highlights")
			local first = highlights.for_bot("nvimbuilder")
			assert.are.equal(first, highlights.for_bot("nvimbuilder"))
			assert.is_truthy(first:match("^KcrewBot[1-5]$"))
			local seen = {}
			for _, slug in ipairs({ "tars", "case", "mate", "nvimbuilder", "zed", "eve", "kip", "bob" }) do
				seen[highlights.for_bot(slug)] = true
			end
			assert.is_true(vim.tbl_count(seen) >= 3)
			assert.are.equal("KcrewBot", highlights.for_bot(nil))
		end)
	end)

	describe("separators under the rows", function()
		it("gives one under each row of the body, as wide as the table, none under the header", function()
			local out, separators = markdown.align_tables({ "| a | b |", "|---|---|", "| 1 | 22 |", "| 3 | 4 |" })
			assert.are.same({ [3] = "| --- | --- |", [4] = "| --- | --- |" }, separators)
			assert.are.equal(vim.api.nvim_strwidth(out[3]), vim.api.nvim_strwidth(separators[3]))
		end)

		it("puts it under the last line of a wrapped row only", function()
			local wide = { "| # | Point | Detail |", "|---|---|---|", "| 1 | short | aaaa bbbb cccc dddd eeee ffff |" }
			local out, separators = markdown.align_tables(wide, 30)
			assert.are.equal(5, #out)
			assert.are.same({ 5 }, vim.tbl_keys(separators))
		end)

		it("gives none outside tables", function()
			local _, separators = markdown.align_tables({ "text", "```lua", "| a |", "```" })
			assert.are.same({}, separators)
		end)
	end)

	describe("align_tables with the width of the window", function()
		local wide = { "| # | Point | Detail |", "|---|---|---|", "| 1 | short | aaaa bbbb cccc dddd eeee ffff |" }

		it("leaves a table that fits as without a width", function()
			assert.are.same(markdown.align_tables(wide), markdown.align_tables(wide, 80))
		end)

		it("wraps the widest cells so no line is wider than the window", function()
			assert.are.same({
				"| #   | Point | Detail       |",
				"| --- | ----- | ------------ |",
				"| 1   | short | aaaa bbbb    |",
				"|     |       | cccc dddd    |",
				"|     |       | eeee ffff    |",
			}, markdown.align_tables(wide, 30))
		end)

		it("keeps the header on one line and an inline code span whole", function()
			local out = markdown.align_tables({
				"| Name of the column | x |",
				"|---|---|",
				"| a | see `vim.api.nvim_buf_set_lines` then go on with more words |",
			}, 60)
			assert.is_truthy(out[1]:match("^| Name of the column | x +|$"))
			assert.is_truthy(out[2]:match("^| %-+ | %-+ |$"))
			local joined = {}
			for position = 3, #out do
				assert.is_true(vim.fn.strdisplaywidth(out[position]) <= 60, out[position])
				table.insert(joined, out[position])
			end
			assert.is_truthy(table.concat(joined, "\n"):find("`vim.api.nvim_buf_set_lines`", 1, true))
		end)

		it("cuts a word longer than its column", function()
			local out = markdown.align_tables({ "| a | b |", "|---|---|", "| 1 | " .. string.rep("x", 30) .. " |" }, 20)
			for _, line in ipairs(out) do
				assert.is_true(vim.fn.strdisplaywidth(line) <= 20, line)
			end
			assert.are.equal(
				string.rep("x", 30),
				table.concat(vim.tbl_map(function(line)
					return vim.trim(line:match("^|[^|]*|(.*)|$"))
				end, vim.list_slice(out, 3)))
			)
		end)

		it("gives up and keeps the natural widths when the columns cannot shrink enough", function()
			local headers = { "| alpha | bravo | charlie | delta |", "|---|---|---|---|", "| 1 | 2 | 3 | 4 |" }
			assert.are.same(markdown.align_tables(headers), markdown.align_tables(headers, 20))
		end)
	end)

	describe("render.build", function()
		local text = "intro\n\n| a | b |\n|---|---|\n| 1 | 22222 |\n\n```lua\nlocal x = 1\n```"

		---@param markdown_on boolean?
		---@return KcrewRendered
		local function build(markdown_on)
			return render.build({
				{ id = "u", role = "user", raw_role = "user", text = "| a | b |\n|---|---|" },
				{ id = "a", role = "assistant", raw_role = "assistant", text = text },
			}, { bot_name = "Mate", now = 0, markdown = markdown_on })
		end

		it("aligns the tables of the assistant only and reports where its body is", function()
			local out = build(true)
			assert.are.same({ { first = 6, last = 14 } }, out.markdown)
			assert.are.equal("  | a | b |", out.lines[2])
			assert.are.equal("| 1   | 22222 |", out.lines[10])
			assert.are.equal("local x = 1", out.lines[13])
		end)

		it("renders the old text and reports nothing when markdown is off", function()
			local out = build(false)
			assert.are.same({}, out.markdown)
			assert.are.equal("| 1 | 22222 |", out.lines[10])
		end)

		---@param out KcrewRendered
		---@return KcrewRuleLine[]
		local function table_rules(out)
			return vim.tbl_filter(function(rule)
				return rule.group == "KcrewTableRule"
			end, out.rules)
		end

		it("draws a virtual line under the rows of the answer's tables when asked", function()
			local out = render.build({ { id = "a", role = "assistant", raw_role = "assistant", text = text } }, {
				bot_name = "Mate",
				now = 0,
				markdown = true,
				table_row_lines = true,
			})
			local rules = table_rules(out)
			assert.are.equal(1, #rules)
			assert.are.equal("| 1   | 22222 |", out.lines[rules[1].lnum])
			assert.are.same({ false, "| --- | ----- |" }, { rules[1].above, rules[1].text })
		end)

		it("draws none when the option is off", function()
			assert.are.same({}, table_rules(build(true)))
		end)
	end)
end)
