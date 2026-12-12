local helpers = require("tests.helpers")

describe("kcrew.ui.input Esc and history", function()
	local input, chats, stopped, restore

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		input = require("kcrew.ui.input")
		chats = require("kcrew.core.chats")
		input.reset()
		stopped = {}
		chats.stop = function(slug, cb)
			table.insert(stopped, slug)
			cb(true)
		end
		_, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		restore()
		vim.cmd("silent! %bwipeout!")
	end)

	---@param slug string
	---@param texts string[] Oldest first
	local function say(slug, texts)
		local chat = chats.get(slug)
		for position, text in ipairs(texts) do
			table.insert(
				chat.messages,
				{ id = "m" .. position, role = "user", raw_role = "user", text = text, ts = position }
			)
			table.insert(
				chat.messages,
				{ id = "a" .. position, role = "assistant", raw_role = "assistant", text = "ok", ts = position }
			)
		end
	end

	---@param slug string
	---@return integer buf
	local function normal(slug)
		input.open(slug)
		vim.cmd.stopinsert()
		return vim.api.nvim_get_current_buf()
	end

	---@param keys string
	local function press(keys)
		vim.api.nvim_feedkeys(vim.keycode(keys), "x", false)
	end

	---@param buf integer
	---@return string[]
	local function lines(buf)
		return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
	end

	describe("<Esc> in Normal mode", function()
		it("stops a busy chat through the stop path", function()
			normal("mate")
			chats.get("mate").running = true
			press("<Esc>")
			assert.are.same({ "mate" }, stopped)
		end)

		it("does nothing to an idle chat", function()
			normal("mate")
			press("<Esc>")
			assert.are.same({}, stopped)
		end)

		it("stops the chat of its own input, not another one", function()
			normal("mate")
			chats.get("mate").running = true
			normal("other")
			press("<Esc>")
			assert.are.same({}, stopped)
			chats.get("other").running = true
			press("<Esc>")
			assert.are.same({ "other" }, stopped)
		end)
	end)

	describe("history", function()
		it("walks back and forward and restores the draft", function()
			say("mate", { "one", "two", "three" })
			local buf = normal("mate")
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "draft" })
			press("<Up>")
			assert.are.same({ "three" }, lines(buf))
			press("<Up>")
			press("<Up>")
			press("<Up>")
			assert.are.same({ "one" }, lines(buf))
			press("<Down>")
			assert.are.same({ "two" }, lines(buf))
			press("<Down>")
			press("<Down>")
			assert.are.same({ "draft" }, lines(buf))
		end)

		it("merges messages sent from here and skips consecutive repeats", function()
			say("mate", { "one", "one" })
			table.insert(chats.get("mate").sent, { text = "fresh", at = os.time(), state = "sent" })
			local buf = normal("mate")
			press("<Up>")
			assert.are.same({ "fresh" }, lines(buf))
			press("<Up>")
			assert.are.same({ "one" }, lines(buf))
			press("<Up>")
			assert.are.same({ "one" }, lines(buf))
		end)

		it("never shows the messages of another chat", function()
			say("mate", { "for mate" })
			say("other", { "for other" })
			local buf = normal("other")
			press("<Up>")
			assert.are.same({ "for other" }, lines(buf))
		end)

		it("keeps the normal cursor movement away from the edges", function()
			say("mate", { "old" })
			local buf = normal("mate")
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a", "b", "c" })
			vim.api.nvim_win_set_cursor(0, { 2, 0 })
			press("<Up>")
			assert.are.equal(1, vim.fn.line("."))
			assert.are.same({ "a", "b", "c" }, lines(buf))
			press("<Down>")
			press("<Down>")
			assert.are.equal(3, vim.fn.line("."))
			assert.are.same({ "a", "b", "c" }, lines(buf))
		end)

		it("makes an edited message the new draft", function()
			say("mate", { "one", "two" })
			local buf = normal("mate")
			press("<Up>")
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "two edited" })
			vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
			press("<Down>")
			assert.are.same({ "two edited" }, lines(buf))
			press("<Up>")
			assert.are.same({ "two" }, lines(buf))
		end)

		it("does nothing when nothing was sent", function()
			local buf = normal("mate")
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "draft" })
			press("<Up>")
			assert.are.same({ "draft" }, lines(buf))
		end)
	end)
end)
