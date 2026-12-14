local fixture = require("tests.perf_fixture")

describe("entering a conversation", function()
	local chat, view, other, render, paint

	---@return number Milliseconds, monotonic
	local function now()
		return vim.uv.hrtime() / 1e6
	end

	---@return boolean Whether no sliced work is left
	local function settled()
		return not view.stage and not view.paint_job and not view.touched
	end

	---@param buf integer
	---@return integer Loading marks of the chat
	local function loading(buf)
		return #vim.api.nvim_buf_get_extmarks(buf, paint.LOADING_NAMESPACE, 0, -1, {})
	end

	---@param config table
	---@return number
	local function row_of(config)
		return type(config.row) == "table" and config.row[false] or config.row
	end

	---Hides the chat, so that showing it again draws it from scratch.
	---@return fun() show Shows the chat again in its window
	local function hide_stale()
		local blank = vim.api.nvim_create_buf(true, false)
		vim.api.nvim_win_set_buf(chat.win, blank)
		view.render_key = nil
		view.dirty = true
		return function()
			vim.api.nvim_win_set_buf(chat.win, chat.buf)
		end
	end

	local function leave()
		vim.api.nvim_set_current_win(other)
		vim.wait(30)
	end

	before_each(function()
		chat = fixture.open(70)
		view = require("kcrew.ui.chat.state").views[chat.buf]
		render = require("kcrew.ui.render")
		paint = require("kcrew.ui.chat.paint")
		vim.wait(2000, settled, 5)
		vim.cmd("vsplit | enew")
		other = vim.api.nvim_get_current_win()
		vim.api.nvim_set_current_win(chat.win)
		vim.wait(60)
		vim.wait(2000, settled, 5)
		require("kcrew.api.chat").history = function(_, _, cb)
			cb(nil, nil, true)
		end
	end)

	after_each(function()
		require("kcrew.ui.activity").reset()
		vim.cmd("silent! %bwipeout!")
	end)

	it("runs the callbacks of the enter in a few milliseconds", function()
		local samples = {}
		for _ = 1, 5 do
			leave()
			local started = now()
			vim.api.nvim_set_current_win(chat.win)
			table.insert(samples, now() - started)
			collectgarbage("collect")
		end
		table.sort(samples)
		assert.is_true(samples[3] < 20, "median enter: " .. samples[3] .. " ms")
	end)

	it("never parses the whole buffer with treesitter", function()
		local LanguageTree = require("vim.treesitter.languagetree")
		local original, whole = LanguageTree.parse, 0
		LanguageTree.parse = function(self, range, ...)
			if type(range) ~= "table" then
				whole = whole + 1
			end
			return original(self, range, ...)
		end
		local show = hide_stale()
		show()
		vim.wait(2000, settled, 5)
		vim.cmd("redraw!")
		LanguageTree.parse = original
		assert.are.equal(0, whole)
	end)

	it("draws a chat that must be built again after the enter, behind a loading line", function()
		local show = hide_stale()
		local built, original = 0, render.build
		render.build = function(...)
			built = built + 1
			return original(...)
		end
		show()
		assert.are.equal(0, built)
		assert.are.equal(1, loading(chat.buf))
		assert.is_true(vim.wait(2000, settled, 5))
		render.build = original
		assert.is_true(built >= 2, "the build is made in slices: " .. built)
		assert.are.equal(0, loading(chat.buf))
		assert.are.same(view.rendered.lines, vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false))
	end)

	it("paints what is in view before the rest", function()
		local show = hide_stale()
		show()
		vim.wait(2000, function()
			return view.paint_job ~= nil or settled()
		end, 1)
		if view.paint_job then
			local info = vim.fn.getwininfo(chat.win)[1]
			local marks = vim.api.nvim_buf_get_extmarks(
				chat.buf,
				chat.ui.NAMESPACE,
				{ info.topline - 1, 0 },
				{ info.botline - 1, -1 },
				{}
			)
			assert.is_true(#marks > 0)
		end
		assert.is_true(vim.wait(2000, settled, 5))
	end)

	it("does no rendering when the cursor moves", function()
		vim.api.nvim_set_current_win(chat.win)
		vim.wait(30)
		local built, rewritten = 0, 0
		local original, tail = render.build, render.build_tail
		render.build = function(...)
			built = built + 1
			return original(...)
		end
		render.build_tail = function(...)
			built = built + 1
			return tail(...)
		end
		vim.api.nvim_buf_attach(chat.buf, false, {
			on_lines = function()
				rewritten = rewritten + 1
			end,
		})
		for _ = 1, 20 do
			vim.cmd("normal! 3k")
			vim.cmd("normal! 2j")
		end
		render.build, render.build_tail = original, tail
		assert.are.equal(0, built)
		assert.are.equal(0, rewritten)
		assert.is_true(settled())
	end)

	it("keeps the chat as it was when it is entered again without a change", function()
		local before = vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false)
		local built, original = 0, render.build
		render.build = function(...)
			built = built + 1
			return original(...)
		end
		leave()
		vim.api.nvim_set_current_win(chat.win)
		vim.wait(50)
		render.build = original
		assert.are.equal(0, built)
		assert.are.same(before, vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false))
	end)

	describe("the running line of the activity", function()
		local sessions, items

		before_each(function()
			sessions = require("kcrew.core.sessions")
			items = {
				{ title = "Fix the build", step = "Running tests", started = os.time() - 72 },
				{ title = "Write docs", step = "Reading", started = os.time() - 5 },
			}
			sessions.running_items = function()
				return items
			end
			sessions.running_count = function()
				return #items
			end
		end)

		it("shows above the message box, not under it, and the chat leaves its row", function()
			vim.api.nvim_set_current_win(chat.win)
			require("kcrew.ui.input").open(chat.slug)
			vim.cmd.stopinsert()
			local box = require("kcrew.ui.input.float").of_chat(chat.win)
			assert.is_truthy(box)
			local activity = require("kcrew.ui.activity")
			local before =
				vim.api.nvim_buf_get_extmarks(chat.buf, require("kcrew.ui.input.float").PAD, 0, -1, { details = true })
			activity.paint()
			assert.is_true(activity.shown(chat.win))
			local strip
			for _, win in ipairs(vim.api.nvim_list_wins()) do
				local config = vim.api.nvim_win_get_config(win)
				if config.relative == "win" and config.win == chat.win and win ~= box and config.height == #items then
					strip = config
				end
			end
			local box_top = row_of(vim.api.nvim_win_get_config(box))
			assert.is_truthy(strip)
			assert.is_true(row_of(strip) < box_top)
			local after =
				vim.api.nvim_buf_get_extmarks(chat.buf, require("kcrew.ui.input.float").PAD, 0, -1, { details = true })
			assert.are.equal(#before[1][4].virt_lines + #items, #after[1][4].virt_lines)
			items = {}
			activity.paint()
			assert.is_false(activity.shown(chat.win))
			local back =
				vim.api.nvim_buf_get_extmarks(chat.buf, require("kcrew.ui.input.float").PAD, 0, -1, { details = true })
			assert.are.equal(#before[1][4].virt_lines, #back[1][4].virt_lines)
		end)
	end)
end)
