local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.ui.input", function()
	local input, chats, notified, restore, outcome, sent

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		input = require("kcrew.ui.input")
		chats = require("kcrew.core.chats")
		input.reset()
		sent = {}
		outcome = { true }
		chats.send = function(slug, text, cb)
			table.insert(sent, { slug = slug, text = text })
			cb(unpack(outcome))
		end
		notified, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		restore()
		vim.cmd("silent! %bwipeout!")
	end)

	---@param text string
	---@return integer buf
	local function compose(text)
		input.open("mate")
		vim.cmd.stopinsert()
		local buf = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n"))
		return buf
	end

	it("opens a split at the bottom named after the bot", function()
		local before = #vim.api.nvim_tabpage_list_wins(0)
		input.open("mate")
		assert.are.equal(before + 1, #vim.api.nvim_tabpage_list_wins(0))
		assert.is_truthy(vim.api.nvim_buf_get_name(0):find("kcrew://bot/mate/input", 1, true))
		assert.are.equal("nofile", vim.bo.buftype)
	end)

	it("reuses the same buffer and window", function()
		input.open("mate")
		local buf = vim.api.nvim_get_current_buf()
		local windows = #vim.api.nvim_tabpage_list_wins(0)
		input.open("mate")
		assert.are.equal(buf, vim.api.nvim_get_current_buf())
		assert.are.equal(windows, #vim.api.nvim_tabpage_list_wins(0))
	end)

	it("defines the send keys in both modes and the stop and close keys", function()
		input.open("mate")
		local seen = {}
		for _, mode in ipairs({ "n", "i" }) do
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(0, mode)) do
				seen[(mode .. map.lhs):lower()] = true
			end
		end
		for _, key in ipairs({
			"n<CR>",
			"i<CR>",
			"i<S-CR>",
			"n<C-CR>",
			"n<C-s>",
			"i<C-CR>",
			"i<C-s>",
			"n<C-c>",
			"n<Up>",
			"n<Down>",
			"nq",
		}) do
			assert.is_true(seen[key:lower()], key)
		end
		assert.is_nil(seen["i<c-c>"])
		assert.is_nil(seen["n<esc>"], "<Esc> keeps its own job: <C-c> stops")
	end)

	it("sends the whole draft and empties it", function()
		local buf = compose("line one\nline two")
		input.send(buf, "mate")
		assert.are.same({ { slug = "mate", text = "line one\nline two" } }, sent)
		assert.are.same({ "" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
	end)

	it("puts the draft back and says so when the send fails", function()
		outcome = { false, "the gateway is offline." }
		local buf = compose("important")
		input.send(buf, "mate")
		assert.are.same({ "important" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
		assert.is_truthy(notified[1].message:find("back in the box", 1, true))
		assert.is_truthy(notified[1].message:find("offline", 1, true))
	end)

	it("lets the draft be sent again after a failure", function()
		outcome = { false, "offline" }
		local buf = compose("again")
		input.send(buf, "mate")
		outcome = { true }
		input.send(buf, "mate")
		assert.are.equal(2, #sent)
		assert.are.same({ "" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
	end)

	it("sends with <CR> in insert mode, and <S-CR> makes a new line instead", function()
		local buf = compose("first line")
		vim.api.nvim_feedkeys("A" .. vim.keycode("<S-CR>") .. "second line", "x", false)
		assert.are.same({ "first line", "second line" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
		assert.are.same({}, sent)
		vim.api.nvim_feedkeys("A" .. vim.keycode("<CR>"), "x", false)
		support.wait(function()
			return #sent == 1
		end)
		assert.are.same({ { slug = "mate", text = "first line\nsecond line" } }, sent)
		assert.are.same({ "" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
	end)

	it("takes <CR> to accept a completion when the menu is open, and does not send", function()
		local buf = compose("@")
		vim.api.nvim_feedkeys(
			"A"
				.. vim.keycode("<C-r>")
				.. "=complete(1, ['@lua/a.lua']) ? '' : ''"
				.. vim.keycode("<CR>")
				.. vim.keycode("<CR>"),
			"x",
			false
		)
		assert.are.same({}, sent)
		assert.are.same({ "@lua/a.lua" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
	end)

	it("empties the box at once, before the gateway has answered", function()
		local release
		chats.send = function(_, _, cb)
			release = cb
		end
		local buf = compose("first")
		input.send(buf, "mate")
		assert.are.same({ "" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
		release(true)
		assert.are.same({ "" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
		assert.are.equal(0, #notified)
	end)

	it("keeps what was typed meanwhile, with the unsent message above it when the send fails", function()
		local release
		chats.send = function(_, _, cb)
			release = cb
		end
		local buf = compose("first")
		input.send(buf, "mate")
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "second" })
		release(false, "offline")
		assert.are.same({ "first", "", "second" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
	end)

	it("keeps what was typed meanwhile when the send succeeds", function()
		local release
		chats.send = function(_, _, cb)
			release = cb
		end
		local buf = compose("first")
		input.send(buf, "mate")
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "second" })
		release(true)
		assert.are.same({ "second" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
	end)

	it("sends nothing for an empty or blank draft", function()
		local buf = compose("  \n ")
		input.send(buf, "mate")
		assert.are.same({}, sent)
		assert.is_truthy(notified[1].message:find("Nothing to send", 1, true))
	end)

	it("keeps the draft when the window is closed and the input reopened", function()
		compose("kept")
		vim.cmd.close()
		input.open("mate")
		vim.cmd.stopinsert()
		assert.are.same({ "kept" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
	end)

	it("does not send with <CR> in normal mode: it opens the menu", function()
		local opened = {}
		package.loaded["honcho"] = {
			menu = function(title)
				table.insert(opened, title)
			end,
		}
		compose("via enter")
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		package.loaded["honcho"] = nil
		assert.are.same({}, sent)
	end)
end)
