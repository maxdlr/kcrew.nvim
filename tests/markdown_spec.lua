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
	end)
end)
