local helpers = require("tests.helpers")

describe("menu style", function()
	local menus, icons, config

	before_each(function()
		helpers.unload({ "kcrew" })
		config = require("kcrew.config")
		config.reset()
		menus = require("kcrew.ui.menus")
		icons = require("kcrew.ui.icons")
	end)

	local noop = function() end
	local act = setmetatable({}, {
		__index = function()
			return noop
		end,
	})

	---@param items table[]
	local function assert_grouped(items)
		assert.is_true(items[1].action ~= false, "starts with a separator")
		assert.is_true(items[#items].action ~= false, "ends with a separator")
		for position = 2, #items do
			assert.is_false(items[position].action == false and items[position - 1].action == false, "two separators")
		end
	end

	---@param items table[]
	---@return integer
	local function separators(items)
		return #vim.tbl_filter(function(item)
			return item.action == false
		end, items)
	end

	it("gives an icon to every item of the general menu, and separates its groups", function()
		local items = menus.launcher_items({
			nav = { cycle = false, bots = 2, waiting = { display = "Ada" }, muted = false },
			bot = { slug = "mate", display = "Mate" },
			closed = true,
			file = true,
			diagnostics = true,
		})
		for _, item in ipairs(helpers.pickable(items)) do
			assert.is_truthy(item.icon, item.label)
			assert.is_true(vim.fn.strdisplaywidth(item.icon) >= 1, item.label)
		end
		assert_grouped(items)
		assert.are.equal(3, separators(items))
	end)

	it("gives an icon to every item of the chat menu, and separates its groups", function()
		local items = menus.chat_items({
			approval = true,
			destructive = false,
			question = true,
			tool = true,
			card = true,
			busy = true,
			message = "assistant",
			block = true,
			ref = true,
			refs = true,
			conversation = false,
			fork = "message",
			nav = { cycle = true, bots = 3, waiting = nil, muted = false },
		}, act)
		for _, item in ipairs(helpers.pickable(items)) do
			assert.is_truthy(item.icon, item.label)
		end
		assert_grouped(items)
		assert.is_true(separators(items) >= 3)
	end)

	it("draws no separator when a single group is left", function()
		local items = menus.join({ { { label = "a", action = noop } }, {} })
		assert.are.equal(1, #items)
	end)

	it("colors the destructive items with danger and the others from the palette", function()
		local items = menus.chat_items({
			approval = true,
			busy = true,
			conversation = true,
			nav = { cycle = false, bots = 1, muted = false },
		}, act)
		local by_label = {}
		for _, item in ipairs(helpers.pickable(items)) do
			by_label[item.label] = item
		end
		assert.are.equal("danger", by_label["Refuse the tool call"].color)
		assert.are.equal("danger", by_label["Stop the turn"].color)
		assert.are.equal("danger", by_label["Close the conversation"].color)
		assert.are.equal("success", by_label["Approve the tool call"].color)
	end)

	it("shows the key of an action in its description", function()
		local items = menus.chat_items({
			tool = true,
			nav = { cycle = false, bots = 1, muted = false },
		}, act)
		local by_label = {}
		for _, item in ipairs(helpers.pickable(items)) do
			by_label[item.label] = item.desc
		end
		assert.are.equal("go · opens the chat in the app", by_label["Open in the app"])
	end)

	it("replaces a glyph from style.glyphs and falls back to ASCII", function()
		config.setup({ style = { glyphs = { chat = "C" } } })
		assert.are.equal("C", icons.get("chat"))
		config.setup({ style = { icons = "ascii" } })
		assert.are.equal("+", icons.get("approve"))
		assert.are.equal("-", icons.get("usage"))
	end)

	it("refuses a glyph that is not a string", function()
		local notified, restore = helpers.capture_notifications()
		config.setup({ style = { glyphs = { chat = 1 } } })
		restore()
		assert.are.equal(1, #notified)
		assert.is_nil(config.get().style.glyphs.chat)
	end)
end)

describe("file references highlight", function()
	local refs

	before_each(function()
		helpers.unload({ "kcrew" })
		refs = require("kcrew.ui.refs")
	end)

	it("finds @path and @path:first-last at the start or after a space", function()
		local line = "see @lua/a.lua:12-30, and @b.lua. mail me@x.io (@c.lua)"
		local found = refs.mentions(line)
		assert.are.equal(2, #found)
		assert.are.equal("@lua/a.lua:12-30", line:sub(found[1].col + 1, found[1].end_col))
		assert.are.equal("@b.lua", line:sub(found[2].col + 1, found[2].end_col))
	end)

	it("ignores a lone @", function()
		assert.are.same({}, refs.mentions("a @ b @"))
	end)

	it("marks them in the rendered chat above the treesitter priority", function()
		local out = require("kcrew.ui.render").build({
			{ id = "1", role = "user", raw_role = "user", text = "look at @a.lua:3" },
			{ id = "2", role = "assistant", raw_role = "assistant", text = "```\n@b.lua\n```" },
		}, { bot_name = "Mate", now = 1 })
		local marked = vim.tbl_filter(function(mark)
			return mark.group == "KcrewFileRef"
		end, out.marks)
		assert.are.equal(2, #marked)
		assert.is_true(marked[1].priority > 100)
		assert.are.equal("  look at @a.lua:3", out.lines[2])
		assert.are.equal("@a.lua:3", out.lines[2]:sub(marked[1].col + 1, marked[1].end_col))
	end)

	it("defines the group as a default link", function()
		require("kcrew.ui.highlights").setup()
		assert.are.equal("Directory", vim.api.nvim_get_hl(0, { name = "KcrewFileRef" }).link)
	end)
end)

describe("message box", function()
	local input, chats, config

	before_each(function()
		helpers.unload({ "kcrew" })
		config = require("kcrew.config")
		config.reset()
		input = require("kcrew.ui.input")
		chats = require("kcrew.core.chats")
		input.reset()
		chats.send = function(_, _, cb)
			cb(true)
		end
		vim.cmd("silent! %bwipeout!")
		require("kcrew.ui.highlights").setup()
	end)

	after_each(function()
		vim.cmd("silent! %bwipeout!")
	end)

	---@param lines string[]
	---@return integer buf
	---@return integer win
	local function write(lines)
		input.open("mate")
		vim.cmd.stopinsert()
		local buf = vim.api.nvim_get_current_buf()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
		vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
		return buf, vim.api.nvim_get_current_win()
	end

	---@param count integer
	---@return string[]
	local function many(count)
		local lines = {}
		for position = 1, count do
			lines[position] = "line " .. position
		end
		return lines
	end

	it("highlights the @ references of the draft, and only those", function()
		local buf = write({ "read @lua/a.lua:1-5 and a@b" })
		local marks = vim.api.nvim_buf_get_extmarks(buf, input.MENTIONS, 0, -1, { details = true })
		assert.are.equal(1, #marks)
		assert.are.equal("KcrewFileRef", marks[1][4].hl_group)
		assert.are.equal(5, marks[1][3])
		assert.are.equal(19, marks[1][4].end_col)
		assert.is_true(marks[1][4].priority > 100)
	end)

	it("keeps the references highlighted when the draft is rewritten", function()
		local buf = write({ "@a.lua" })
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "x", "y @b.lua" })
		vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
		local marks = vim.api.nvim_buf_get_extmarks(buf, input.MENTIONS, 0, -1, {})
		assert.are.equal(1, #marks)
		assert.are.equal(1, marks[1][2])
	end)

	it("starts at its normal height", function()
		local _, win = write({ "one line" })
		assert.are.equal(input.HEIGHT, vim.api.nvim_win_get_height(win))
	end)

	it("grows with the lines of the text", function()
		local _, win = write(many(10))
		assert.are.equal(10, vim.api.nvim_win_get_height(win))
	end)

	it("counts the wrapped lines", function()
		local width = vim.api.nvim_win_get_width(0) - 6
		local _, win = write({ string.rep("word ", math.ceil(width * 9 / 5)) })
		assert.is_true(vim.api.nvim_win_get_height(win) >= 9)
	end)

	it("stops at input.max_height", function()
		config.get().input.max_height = 8
		local _, win = write(many(30))
		assert.are.equal(8, vim.api.nvim_win_get_height(win))
	end)

	it("goes back to its normal height after a send", function()
		local buf, win = write(many(12))
		assert.are.equal(12, vim.api.nvim_win_get_height(win))
		input.send(buf)
		assert.are.equal(input.HEIGHT, vim.api.nvim_win_get_height(win))
	end)

	it("shrinks again when lines are deleted", function()
		local buf, win = write(many(12))
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, many(7))
		vim.api.nvim_exec_autocmds("TextChanged", { buffer = buf })
		assert.are.equal(7, vim.api.nvim_win_get_height(win))
	end)

	it("leaves the other windows alone", function()
		vim.cmd("vsplit")
		local other = vim.api.nvim_get_current_win()
		vim.cmd("wincmd l")
		local before = vim.api.nvim_win_get_height(other)
		local _, win = write(many(10))
		assert.are.equal(10, vim.api.nvim_win_get_height(win))
		assert.are.equal(before, vim.api.nvim_win_get_height(other))
	end)

	it("rejects a max_height that is not a number", function()
		local _, restore = helpers.capture_notifications()
		config.setup({ input = { max_height = "tall" } })
		restore()
		assert.are.equal(15, config.get().input.max_height)
	end)
end)

describe("picker previews", function()
	local chats

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		chats = require("kcrew.core.chats")
		chats.reset()
	end)

	local function bot_item()
		local bot = {
			slug = "mate",
			display = "Mate",
			state = "busy",
			model = "auto",
			description = "keeps the config healthy",
			has_dm = true,
			last_message = "from the roster",
		}
		return { bot = bot }
	end

	it("shows the last messages of a chat already in memory", function()
		local chat = chats.get("mate")
		chat.loaded = true
		for position = 1, 9 do
			table.insert(chat.messages, {
				id = tostring(position),
				role = position % 2 == 1 and "user" or "assistant",
				text = "message " .. position,
			})
		end
		local preview = require("kcrew.ui.bots").preview(bot_item())
		local text = table.concat(preview.lines, "\n")
		assert.are.equal("Mate", preview.title)
		assert.is_truthy(text:find("keeps the config healthy", 1, true))
		assert.is_truthy(text:find("message 9", 1, true))
		assert.is_nil(text:find("message 1\n", 1, true))
		assert.is_nil(text:find("from the roster", 1, true))
	end)

	it("falls back to what the roster knows, without a request", function()
		local preview = require("kcrew.ui.bots").preview(bot_item())
		assert.is_truthy(table.concat(preview.lines, "\n"):find("from the roster", 1, true))
		assert.are.same({}, chats.loaded())
	end)

	it("describes a conversation from the session list", function()
		local item =
			{ session = { key = "chat-1", title = "T", agent = "mate", model = "auto", state = "idle", last_message = "hi" } }
		local preview = require("kcrew.ui.chats").preview(item)
		assert.are.equal("T", preview.title)
		assert.is_truthy(table.concat(preview.lines, "\n"):find("hi", 1, true))
	end)

	it("paints a preview in the window of the picker", function()
		local lines
		local buf = vim.api.nvim_create_buf(false, true)
		local noop = function() end
		require("kcrew.ui.preview").show({
			buf = buf,
			preview = {
				reset = noop,
				minimal = noop,
				wo = noop,
				set_title = noop,
				set_lines = function(_, value)
					lines = value
					vim.api.nvim_buf_set_lines(buf, 0, -1, false, value)
				end,
			},
		}, { title = "T", lines = { "a", "b" }, marks = { { lnum = 2, group = "KcrewBot" } } })
		assert.are.same({ "a", "b" }, lines)
		assert.are.equal(1, #vim.api.nvim_buf_get_extmarks(buf, require("kcrew.ui.preview").NAMESPACE, 0, -1, {}))
	end)

	it("badges the state of a bot and of a conversation", function()
		local segment = require("kcrew.ui.bots").format({
			bot = vim.tbl_extend("force", bot_item().bot, { last_active = nil }),
			name_width = 4,
		})[3]
		assert.is_truthy(segment[1]:find("busy", 1, true))
		assert.are.equal("KcrewBotBusy", segment[2])
		assert.is_true(vim.startswith(segment[1], require("kcrew.ui.icons").get("busy")))
	end)
end)
