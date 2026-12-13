local fixture = require("tests.perf_fixture")
local support = require("tests.support")

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

---@param ui_chat table
---@param buf integer
---@return table[] Extmarks of the chat, with their details
local function marks_of(ui_chat, buf)
	local all = {}
	for _, namespace in ipairs({ ui_chat.NAMESPACE, ui_chat.RULE_NAMESPACE }) do
		for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, namespace, 0, -1, { details = true })) do
			mark[4].ns_id = nil
			table.insert(all, { namespace, mark[2], mark[3], vim.inspect(mark[4]) })
		end
	end
	table.sort(all, function(a, b)
		return vim.inspect(a) < vim.inspect(b)
	end)
	return all
end

describe("main-thread work", function()
	local chat, view, chats_core, state, sequence

	---@param words string
	local function stream(words)
		sequence = sequence + 1
		chats_core.stream_chunk(state, "g1", sequence, words)
	end

	before_each(function()
		chat = fixture.open(50)
		view = require("kcrew.ui.chat.state").views[chat.buf]
		chats_core = require("kcrew.core.chats")
		state = chats_core.get(chat.slug)
		sequence = 0
	end)

	after_each(function()
		require("kcrew.ui.activity").reset()
		vim.cmd("silent! %bwipeout!")
	end)

	describe("streaming", function()
		it("writes only the lines of the streamed message", function()
			stream("first words\n")
			chat.ui.render(chat.buf)
			local before = #vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false)
			local starts = {}
			vim.api.nvim_buf_attach(chat.buf, false, {
				on_lines = function(_, _, _, first)
					table.insert(starts, first)
				end,
			})
			stream("more words with `code`\n- a point\n")
			chat.ui.render(chat.buf)
			local span
			for _, candidate in ipairs(view.rendered.index) do
				if candidate.id == "stream" then
					span = candidate
				end
			end
			assert.is_truthy(span)
			assert.is_true(#starts > 0)
			for _, first in ipairs(starts) do
				assert.is_true(first >= span.first - 1, "a line before the streamed message was written")
			end
			assert.is_true(#vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false) > before)
		end)

		it("draws what a full render draws", function()
			for step = 1, 6 do
				stream(string.format("step %d with `code` and lua/kcrew/ui/chat.lua:3\n", step))
				chat.ui.render(chat.buf)
			end
			stream("```lua\nlocal a = 1\n")
			chat.ui.render(chat.buf)
			local lines = vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false)
			local marks = marks_of(chat.ui, chat.buf)
			local rendered = vim.deepcopy(view.rendered)
			view.render_key = nil
			chat.ui.render(chat.buf)
			assert.are.same(lines, vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false))
			assert.are.same(marks, marks_of(chat.ui, chat.buf))
			assert.are.same(rendered, view.rendered)
		end)

		it("keeps a tick on a long chat fast", function()
			stream("words ")
			chat.ui.render(chat.buf)
			assert.is_true(#vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false) > 1500)
			local worst = 0
			for _ = 1, 10 do
				stream("more words with `code` ")
				local started = vim.uv.hrtime()
				chat.ui.render(chat.buf)
				worst = math.max(worst, (vim.uv.hrtime() - started) / 1e6)
			end
			assert.is_true(worst < 50, string.format("a streaming tick took %.1f ms", worst))
		end)

		it("builds only the messages that changed", function()
			stream("words ")
			chat.ui.render(chat.buf)
			local render = require("kcrew.ui.render")
			local built, from = 0, nil
			local original = render.build
			render.build = function(messages, opts, tail)
				built = built + 1
				from = tail and tail.from
				return original(messages, opts, tail)
			end
			stream("more ")
			chat.ui.render(chat.buf)
			render.build = original
			assert.are.equal(1, built)
			assert.are.equal(#chats_core.display(state), from)
		end)
	end)

	describe("a chat no window shows", function()
		it("is drawn when a window shows it, not before", function()
			local other = vim.api.nvim_create_buf(true, false)
			local win = chat.ui.window_for(chat.slug)
			vim.api.nvim_win_set_buf(win, other)
			local before = vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false)
			stream("written while hidden")
			require("kcrew.core.bus").emit("chat:updated", chat.slug)
			vim.wait(60)
			assert.are.same(before, vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false))
			assert.is_true(view.dirty)
			require("kcrew.api.chat").history = function(_, _, cb)
				cb(nil, nil, true)
			end
			vim.api.nvim_win_set_buf(win, chat.buf)
			local lines = vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false)
			assert.are.equal("written while hidden", lines[#lines])
			assert.is_false(view.dirty)
		end)
	end)

	describe("redraws", function()
		it("are coalesced: a burst of updates draws the chat twice at most", function()
			local render = require("kcrew.ui.render")
			local original_build, original_tail, built = render.build, render.build_tail, 0
			render.build = function(...)
				built = built + 1
				return original_build(...)
			end
			render.build_tail = function(...)
				built = built + 1
				return original_tail(...)
			end
			local bus = require("kcrew.core.bus")
			for step = 1, 20 do
				stream("word" .. step .. " ")
				bus.emit("chat:updated", chat.slug)
			end
			vim.wait(100)
			render.build, render.build_tail = original_build, original_tail
			assert.is_true(built <= 2, built .. " builds for 20 updates")
			local lines = vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false)
			assert.is_truthy(lines[#lines]:find("word20", 1, true))
		end)
	end)

	describe("project files", function()
		it("are listed in the background: nothing waits for them", function()
			package.loaded["kcrew.ui.files"] = nil
			local files = require("kcrew.ui.files")
			local started = vim.uv.hrtime()
			assert.are.same({}, files.list())
			assert.is_true((vim.uv.hrtime() - started) / 1e6 < 50)
			local arrived = false
			files.when_ready(function()
				arrived = true
			end)
			assert.is_false(arrived)
			support.wait(function()
				return arrived
			end, 10000)
			assert.is_true(#files.list() > 0)
		end)
	end)

	describe("programs", function()
		it("are started by their absolute path, searched once", function()
			local exe = require("kcrew.exe")
			local path = exe.path("git")
			assert.is_true(vim.startswith(path, "/"))
			assert.are.equal(path, exe.path("git"))
			assert.are.equal("/bin/sh", exe.path("/bin/sh"))
		end)
	end)

	it("never waits for a process in lua/, except the health check", function()
		local offenders = {}
		for _, file in ipairs(vim.fn.glob(root .. "/lua/**/*.lua", false, true)) do
			if not file:find("/health.lua", 1, true) then
				for number, line in ipairs(vim.fn.readfile(file)) do
					if line:find(":wait(", 1, true) and not line:match("^%s*%-%-") then
						table.insert(offenders, file:sub(#root + 2) .. ":" .. number)
					end
				end
			end
		end
		assert.are.same({}, offenders)
	end)
end)
