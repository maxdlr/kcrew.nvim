local render = require("kcrew.ui.render")

local NOW = 1796991944

---@param fields table
---@return KcrewMessage
local function message(fields)
	return vim.tbl_extend("force", { id = tostring(math.random()), role = "user", raw_role = "user", text = "" }, fields)
end

local function build(messages)
	return render.build(messages, { bot_name = "Mate", now = NOW })
end

describe("kcrew.ui.render", function()
	it("renders a user message with an indented body", function()
		local out = build({ message({ role = "user", text = "hello\nworld", ts = NOW }) })
		assert.are.equal("▎ You  " .. os.date("%H:%M", NOW), out.lines[1])
		assert.are.same({ "  hello", "  world" }, { out.lines[2], out.lines[3] })
		assert.are.equal("KcrewUser", out.marks[1].group)
	end)

	it("renders an assistant message with model and duration", function()
		local out = build({
			message({
				role = "assistant",
				raw_role = "assistant",
				text = "# Title\nbody",
				ts = NOW,
				stats = { model = "auto", elapsed_ms = 1813 },
			}),
		})
		assert.are.equal("▎ Mate  " .. os.date("%H:%M", NOW) .. " · auto · 1.8 s", out.lines[1])
		assert.are.same({ "# Title", "body" }, { out.lines[2], out.lines[3] })
	end)

	it("marks the partial answer of a running turn", function()
		local out =
			build({ message({ role = "assistant", raw_role = "streaming", streaming = true, text = "Hel", ts = NOW }) })
		assert.are.equal("▎ Mate  " .. os.date("%H:%M", NOW) .. " · …", out.lines[1])
	end)

	it("shows the date when the message is from another day", function()
		local yesterday = NOW - 2 * 86400
		local out = build({ message({ ts = yesterday }) })
		assert.is_truthy(out.lines[1]:find(os.date("%m-%d %H:%M", yesterday), 1, true))
	end)

	it("separates messages with a blank line and indexes their lines", function()
		local out = build({ message({ id = "a", text = "1" }), message({ id = "b", text = "2\n3" }) })
		assert.are.same({ first = 1, last = 2 }, { first = out.index[1].first, last = out.index[1].last })
		assert.are.equal("", out.lines[3])
		assert.are.same({ "b", 4, 6 }, { out.index[2].id, out.index[2].first, out.index[2].last })
	end)

	describe("tool calls", function()
		local function tool(output)
			return message({
				role = "tool",
				raw_role = "tool",
				tool = {
					title = "List files",
					input = '{"command":"ls -la"}',
					output = output,
					kind = "execute",
					done = true,
					call_id = "c1",
				},
			})
		end

		it("shows one pill line, without the input or the output", function()
			local out = build({ tool("a\nb") })
			assert.are.same({ "  [ List files ]  ✓" }, out.lines)
		end)

		it("shows a running call with an ellipsis", function()
			local out = build({
				message({
					role = "tool",
					tool = { title = "T", input = "", output = "", kind = "", done = false, call_id = "" },
				}),
			})
			assert.are.same({ "  [ T ]  …" }, out.lines)
		end)

		it("puts consecutive tool calls on consecutive lines, no blank line between", function()
			local out = build({ tool("a"), tool("b"), message({ role = "assistant", text = "done" }) })
			assert.are.same("  [ List files ]  ✓", out.lines[2])
			assert.are.same("", out.lines[3])
			assert.are.same({ 1, 2, 2 }, { out.index[1].first, out.index[2].first, out.index[2].last })
		end)

		it("keeps a blank line between a tool call and a message", function()
			local out = build({ message({ role = "user", text = "hi" }), tool("a") })
			assert.are.same("", out.lines[#out.lines - 1])
		end)

		it("truncates a long title on one line", function()
			local out = build({
				message({
					role = "tool",
					tool = { title = string.rep("x", 300), input = "", output = "", kind = "", done = true, call_id = "" },
				}),
			})
			assert.are.equal(1, #out.lines)
		end)
	end)

	describe("other roles", function()
		it("renders a notice, dimmed and without its leading glyph twice", function()
			local out = build({ message({ role = "notice", raw_role = "notice", text = "ℹ Model changed" }) })
			assert.are.equal("ℹ Model changed", out.lines[1])
			assert.are.equal("KcrewNotice", out.marks[1].group)
		end)

		it("renders a rich card as a one-line placeholder until KC-007", function()
			local out = build({ message({ role = "card", raw_role = "card", text = "ui.show" }) })
			assert.are.equal("▤ card · ui.show", out.lines[1])
			assert.are.equal(0, out.unknown)
		end)

		it("renders a permission line as a dimmed notice", function()
			local out = build({ message({ role = "permission", raw_role = "permission", text = "touch x" }) })
			assert.are.equal("⚿ touch x", out.lines[1])
			assert.are.equal(0, out.unknown)
		end)

		it("renders an error row as an error line, without the repeated prefix", function()
			local out = build({ message({ role = "error", raw_role = "error", text = "Error: agent not found" }) })
			assert.are.equal("✗ agent not found", out.lines[1])
			assert.are.equal(0, out.unknown)
		end)

		it("marks a message that is not confirmed yet in the index, and writes it like any other", function()
			local out = build({ message({ role = "user", raw_role = "user", text = "hi", pending = "sending…" }) })
			assert.are.equal("  hi", out.lines[2])
			assert.are.equal("sending…", out.index[1].pending)
		end)

		it("reserves the place of the answer after the last message", function()
			local out = render.build(
				{ message({ role = "user", raw_role = "user", text = "hi" }) },
				{ bot_name = "Mate", now = 1796990400, placeholder = true }
			)
			assert.are.equal("▎ Mate", out.lines[#out.lines - 1])
			assert.are.equal("  …", out.lines[#out.lines])
			assert.is_true(out.index[#out.index].placeholder)
			assert.are.equal(#out.lines, out.index[#out.index].last)
		end)

		it("renders a stop event", function()
			local out =
				build({ message({ role = "system", raw_role = "system", stop = { state = "stopped", outcome = "soft" } }) })
			assert.are.equal("⏹ stopped", out.lines[1])
		end)

		it("renders another system line as plain dimmed text", function()
			local out = build({ message({ role = "system", raw_role = "system", text = "hello" }) })
			assert.are.equal("hello", out.lines[1])
		end)

		it("renders an unknown role without failing, and counts it", function()
			local out = build({ message({ role = "unknown", raw_role = "hologram", text = "boo" }) })
			assert.are.equal("? hologram  boo", out.lines[1])
			assert.are.equal(1, out.unknown)
		end)

		it("copes with an empty text and a CRLF text", function()
			local out = build({ message({ text = "" }), message({ text = "a\r\nb\r\n\r\n" }) })
			for _, line in ipairs(out.lines) do
				assert.is_nil(line:find("[\r\n]"))
			end
		end)
	end)

	it("renders 1000 messages in well under 300 ms", function()
		local messages = {}
		for number = 1, 1000 do
			table.insert(messages, message({ id = "m" .. number, text = "line one\nline two\nline three", ts = NOW }))
		end
		local started = vim.uv.hrtime()
		local out = build(messages)
		local elapsed_ms = (vim.uv.hrtime() - started) / 1e6
		assert.is_true(#out.lines >= 4999)
		assert.is_true(elapsed_ms < 300, "took " .. elapsed_ms .. " ms")
	end)

	describe("span_at", function()
		it("finds the message of a line, or nothing between messages", function()
			local out = build({ message({ id = "a", text = "1" }), message({ id = "b", text = "2" }) })
			assert.are.equal("a", render.span_at(out.index, 2).id)
			assert.is_nil(render.span_at(out.index, 3))
			local span, position = render.span_at(out.index, 5)
			assert.are.same({ "b", 2 }, { span.id, position })
			assert.is_nil(render.span_at(out.index, 99))
		end)
	end)

	describe("code_blocks", function()
		it("returns the content lines of each fenced block", function()
			local lines = { "intro", "```lua", "a", "b", "```", "text", "```", "open" }
			assert.are.same({ { first = 3, last = 4 }, { first = 8, last = 8 } }, render.code_blocks(lines, 1, 8))
		end)
	end)

	describe("code highlights", function()
		---@param out KcrewRendered
		---@param group string
		local function of(out, group)
			return vim.tbl_filter(function(mark)
				return mark.group == group
			end, out.marks)
		end

		local text = "use `go` and ``a`b``\n```lua\nlocal x = `y`\n\n```\nafter `z`"

		it("paints a fenced block, fences and empty lines included, and inline code with another group", function()
			local out = build({ message({ role = "assistant", raw_role = "assistant", text = text }) })
			local block, inline = of(out, "KcrewCodeBlock"), of(out, "KcrewCodeInline")
			assert.are.equal(1, #block)
			assert.are.same(
				{ 3, 0, 7, 0, true },
				{ block[1].lnum, block[1].col, block[1].end_lnum, block[1].end_col, block[1].hl_eol }
			)
			assert.is_true(block[1].priority > 100 and block[1].priority < 200)
			assert.are.same({ 2, 4, 2, 13 }, { inline[1].lnum, inline[1].col, inline[2].lnum, inline[2].col })
			assert.are.same({ 8, 7 }, { inline[1].end_col, inline[2].end_col - inline[2].col })
			assert.are.equal(3, #inline)
			assert.are.equal(7, inline[3].lnum)
			assert.are_not.equal(block[1].group, inline[1].group)
		end)

		it("does not paint inline code inside a block, and paints your messages too", function()
			local out = build({ message({ role = "user", text = text }) })
			for _, mark in ipairs(of(out, "KcrewCodeInline")) do
				assert.is_false(mark.lnum >= 3 and mark.lnum <= 6)
			end
			assert.are.equal(1, #of(out, "KcrewCodeBlock"))
		end)

		it("closes an unfinished block at the last line", function()
			local out = build({ message({ role = "assistant", raw_role = "assistant", text = "```lua\nx" }) })
			local block = of(out, "KcrewCodeBlock")[1]
			assert.are.same({ 2, 4 }, { block.lnum, block.end_lnum })
		end)

		it("starts at the text, never at the margin of the bubbles", function()
			local out = render.build({ message({ role = "user", text = "```\nabc\n```" }) }, {
				bot_name = "Mate",
				now = NOW,
				bubble = { width = 40, margin = 10 },
			})
			assert.are.equal(4, #out.pads)
			assert.are.equal(0, of(out, "KcrewCodeBlock")[1].col)
		end)
	end)

	describe("pending decisions", function()
		it("shows the approval block after the messages, with the keys", function()
			local out = render.build({ message({ text = "hi" }) }, {
				bot_name = "Mate",
				now = NOW,
				approval = {
					tool = "touch x",
					input = '{"command":"touch x"}',
					kind = "",
					request_id = "1",
					request_mid = "",
					origin = "native",
				},
			})
			local text = table.concat(out.lines, "\n")
			assert.is_truthy(text:find("▌ Approval needed · touch x", 1, true))
			assert.is_truthy(text:find("    touch x", 1, true))
			assert.is_truthy(text:find("<CR> approve, refuse or always allow", 1, true))
			assert.are.equal(1, #out.index)
		end)

		it("shows the question with numbered options", function()
			local out = render.build({}, {
				bot_name = "Mate",
				now = NOW,
				question = {
					ask_id = "q",
					slot = "s",
					questions = {
						{
							question = "Which color?",
							header = "COLOR",
							options = { { label = "Red", description = "" }, { label = "Blue", description = "calm" } },
							multi = false,
						},
					},
				},
			})
			assert.are.same({
				"▌ Question · COLOR",
				"  Which color?",
				"  1. Red",
				"  2. Blue  calm",
				"  <CR> answer or dismiss · go open in the app",
			}, out.lines)
		end)

		it("points to the app for a multiple choice", function()
			local out = render.build({}, {
				bot_name = "Mate",
				now = NOW,
				question = {
					ask_id = "q",
					slot = "s",
					questions = { { question = "Pick", header = "", options = {}, multi = true } },
				},
			})
			assert.is_truthy(table.concat(out.lines, "\n"):find("several choices", 1, true))
		end)
	end)
end)
