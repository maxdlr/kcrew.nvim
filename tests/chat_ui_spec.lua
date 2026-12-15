local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.ui.chat", function()
	local ui, chat_api, connection, bots, replies, notified, restore

	---@param texts string[]
	---@return KcrewHistoryPage
	local function page(texts, extra)
		local messages = {}
		for position, text in ipairs(texts) do
			table.insert(messages, {
				id = "m" .. position,
				role = position % 2 == 1 and "user" or "assistant",
				raw_role = position % 2 == 1 and "user" or "assistant",
				text = text,
			})
		end
		return vim.tbl_extend("force", {
			messages = messages,
			skipped = 0,
			total = #messages,
			has_more = false,
			next_before = 0,
			running = false,
			etag = '"e1"',
		}, extra or {})
	end

	---@return integer
	local function open(slug)
		ui.open(slug or "mate")
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= "Loading…"
		end)
		return buf
	end

	---@return string[] labels
	local function menu_labels()
		local shown
		package.loaded["honcho"] = {
			menu = function(_, items)
				shown = items
			end,
		}
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		package.loaded["honcho"] = nil
		assert.is_truthy(shown)
		for _, item in ipairs(shown) do
			assert.is_nil(item.disabled, item.label)
		end
		return vim.tbl_map(function(item)
			return item.label
		end, helpers.pickable(shown))
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		require("kcrew.config").reset()
		ui = require("kcrew.ui.chat")
		chat_api = require("kcrew.api.chat")
		connection = require("kcrew.core.connection")
		bots = require("kcrew.core.bots")
		require("kcrew.core.chats").reset()
		ui.reset()
		connection.state = function()
			return "online"
		end
		bots.list = function()
			return { { slug = "mate", display = "Mate", slot_key = "slot-mate", state = "idle" } }
		end
		replies = { page({ "hello", "```lua\nprint(1)\n```\nsee a.lua:2", "again" }) }
		chat_api.history = function(_, _, cb)
			local reply = table.remove(replies, 1)
			if reply == "304" then
				return cb(nil, nil, true)
			end
			if reply and reply.err then
				return cb(nil, reply.err)
			end
			cb(reply, nil, false)
		end
		notified, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		restore()
		vim.cmd("silent! %bwipeout!")
	end)

	it("opens the history in a read-only scratch buffer named after the bot", function()
		local buf = open()
		assert.are.equal("kcrew://bot/mate", vim.api.nvim_buf_get_name(buf):match("kcrew://bot/mate"))
		assert.are.equal("nofile", vim.bo[buf].buftype)
		assert.are.equal("kcrew", vim.bo[buf].filetype)
		assert.is_false(vim.bo[buf].modifiable)
		local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		assert.are.equal("▎ You", lines[1])
		assert.are.equal("  hello", lines[2])
		assert.are.equal("▎ Mate", lines[4])
		assert.is_false(vim.bo[buf].modified)
	end)

	describe("a conversation that is not a bot's DM", function()
		---@return integer
		local function open_conversation()
			ui.open_conversation("chat-1-2")
			local buf = vim.api.nvim_get_current_buf()
			support.wait(function()
				return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= "Loading…"
			end)
			return buf
		end

		it("parses both URI forms", function()
			local id, conversation = ui.parse("kcrew://bot/mate")
			assert.are.same({ "mate", false }, { id, conversation })
			id, conversation = ui.parse("kcrew://chat/chat-1-2")
			assert.are.same({ "chat-1-2", true }, { id, conversation })
			assert.is_nil((ui.parse("kcrew://bots")))
		end)

		it("opens in kcrew://chat/<key> and reads the history of that slot, without a thread call", function()
			local asked
			chat_api.history = function(slot_key, _, cb)
				asked = slot_key
				cb(page({ "hello", "again" }), nil, false)
			end
			chat_api.open_thread = function()
				error("a conversation has no thread to open")
			end
			local buf = open_conversation()
			assert.is_truthy(vim.api.nvim_buf_get_name(buf):match("kcrew://chat/chat%-1%-2$"))
			assert.are.equal("chat-1-2", asked)
			assert.are.equal("chat-1-2", ui.current_slug())
		end)

		it("comes back from a session restore as a conversation", function()
			chat_api.history = function(_, _, cb)
				cb(page({ "hello" }), nil, false)
			end
			vim.cmd("edit kcrew://chat/chat-1-2")
			assert.is_true(require("kcrew.core.chats").get("chat-1-2").conversation)
			assert.are.equal("chat-1-2", require("kcrew.core.chats").get("chat-1-2").slot_key)
		end)

		it("shows Rename, Change the model and Close in the menu, and not the bot actions", function()
			replies = { page({ "hello", "again" }) }
			open_conversation()
			local shown
			package.loaded["honcho"] = {
				menu = function(_, items)
					shown = vim.tbl_map(function(item)
						return item.label
					end, helpers.pickable(items))
				end,
			}
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			package.loaded["honcho"] = nil
			assert.is_true(vim.tbl_contains(shown, "Rename"))
			assert.is_true(vim.tbl_contains(shown, "Close the conversation"))
			assert.is_false(vim.tbl_contains(shown, "Start from a clean context"))
		end)

		it("closes its window when the conversation is closed", function()
			replies = { page({ "hello" }) }
			local buf = open_conversation()
			require("kcrew.core.bus").emit("session:closed", "chat-1-2")
			support.wait(function()
				return not vim.api.nvim_buf_is_valid(buf)
			end)
		end)

		it("refuses to clear the context of a conversation", function()
			local chats = require("kcrew.core.chats")
			chats.open_conversation("chat-1-2")
			local ok, message
			chats.fresh_start("chat-1-2", function(o, m)
				ok, message = o, m
			end)
			assert.is_false(ok)
			assert.is_truthy(message:find("Only a bot", 1, true))
		end)
	end)

	describe("<CR> menu", function()
		it("offers the code block actions only with the cursor in a code block", function()
			local buf = open()
			local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
			local code
			for number, line in ipairs(lines) do
				if line:find("print(1)", 1, true) then
					code = number
				end
			end
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			assert.is_false(vim.tbl_contains(menu_labels(), "Copy the code block"))
			vim.api.nvim_win_set_cursor(0, { code, 0 })
			local list = menu_labels()
			assert.is_true(vim.tbl_contains(list, "Copy the code block"))
			assert.are.equal("Copy the code block", list[1])
		end)

		it("holds the navigation and the write action of the chat", function()
			open()
			local list = menu_labels()
			assert.is_true(vim.tbl_contains(list, "Write a message"))
			assert.is_true(vim.tbl_contains(list, "Mute notifications"))
		end)

		it("still opens when the chat has no message", function()
			replies = { page({}) }
			open()
			local list = menu_labels()
			assert.is_true(vim.tbl_contains(list, "Write a message"))
			assert.is_false(vim.tbl_contains(list, "Copy the message"))
		end)
	end)

	it("puts the cursor on the last line the first time", function()
		open()
		assert.are.equal(vim.fn.line("$"), vim.fn.line("."))
	end)

	it("defines the local keys", function()
		local buf = open()
		local lhs = {}
		for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
			lhs[map.lhs] = true
		end
		for _, key in ipairs({ "<CR>", "]m", "[m", "gf", "go", "R", "q" }) do
			assert.is_true(lhs[key], key)
		end
	end)

	it("jumps between messages with ]m and [m", function()
		local buf = open()
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		vim.cmd("normal ]m")
		assert.are.equal(4, vim.fn.line("."))
		vim.cmd("normal ]m")
		assert.are.equal("▎ You", vim.api.nvim_buf_get_lines(buf, vim.fn.line(".") - 1, vim.fn.line("."), false)[1])
		vim.cmd("normal [m")
		assert.are.equal(4, vim.fn.line("."))
	end)

	it("does not touch the buffer when the gateway answers 304", function()
		local buf = open()
		local before = vim.api.nvim_buf_get_changedtick(buf)
		table.insert(replies, "304")
		vim.cmd("normal R")
		vim.wait(100)
		assert.are.equal(before, vim.api.nvim_buf_get_changedtick(buf))
	end)

	it("re-renders when the history changed", function()
		local buf = open()
		table.insert(replies, page({ "hello", "a", "again", "new" }, { etag = '"e2"' }))
		vim.cmd("normal R")
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, -2, -1, false)[1] == "new"
		end)
		local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		assert.are.equal("new", lines[#lines])
	end)

	it("shows why the chat cannot be loaded, without a stack of notifications", function()
		replies = { { err = support.err("E_OFFLINE", "the gateway is offline") } }
		local buf = open()
		assert.are.equal(
			"Unable to load this chat: the gateway is offline",
			vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
		)
	end)

	it("never puts message content in a notification", function()
		local buf = open()
		replies = { { err = support.err("E_OFFLINE", "offline") } }
		vim.cmd("normal R")
		support.wait(function()
			return #notified > 0
		end)
		for _, entry in ipairs(notified) do
			assert.is_nil(entry.message:find("hello", 1, true))
		end
		assert.is_true(vim.api.nvim_buf_is_valid(buf))
	end)

	it("is attached again when the buffer is opened by name", function()
		open()
		vim.cmd("silent! %bwipeout!")
		ui.reset()
		require("kcrew.core.chats").reset()
		replies = { page({ "restored" }) }
		vim.cmd("edit kcrew://bot/mate")
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, 1, 2, false)[1] == "  restored"
		end)
		assert.are.equal("kcrew", vim.bo[buf].filetype)
		assert.is_false(vim.bo[buf].modifiable)
	end)

	it("opens the file behind a reference with gf, and refuses one outside the project", function()
		local root = vim.fn.resolve(vim.fn.tempname())
		vim.fn.mkdir(root, "p")
		vim.fn.writefile({ "one", "two", "three" }, root .. "/a.lua")
		local previous = vim.fn.getcwd()
		vim.cmd.cd(root)
		replies = { page({ "see a.lua:2", "and ../../etc/hosts:1" }) }
		local buf = open()
		vim.api.nvim_win_set_cursor(0, { 2, 7 })
		vim.cmd("normal gf")
		support.wait(function()
			return vim.api.nvim_get_current_buf() ~= buf
		end)
		assert.are.equal(root .. "/a.lua", vim.fn.resolve(vim.api.nvim_buf_get_name(0)))
		assert.are.equal(2, vim.fn.line("."))
		vim.cmd("buffer " .. buf)
		local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
		local target
		for number, line in ipairs(lines) do
			if line:find("hosts", 1, true) then
				target = number
			end
		end
		vim.api.nvim_win_set_cursor(0, { target, 8 })
		pcall(vim.cmd, "normal gf")
		vim.wait(50)
		assert.are.equal(buf, vim.api.nvim_get_current_buf())
		vim.cmd.cd(previous)
		vim.fn.delete(root, "rf")
	end)

	it("splits when asked", function()
		open()
		local windows = #vim.api.nvim_tabpage_list_wins(0)
		ui.open("mate", { split = true })
		assert.are.equal(windows + 1, #vim.api.nvim_tabpage_list_wins(0))
	end)

	it("remembers the last bot", function()
		open()
		assert.are.equal("mate", ui.last_slug)
	end)

	it("repaints from the bus without a request when the chat is updated", function()
		local buf = open()
		local chat = require("kcrew.core.chats").get("mate")
		table.insert(chat.messages, { id = "x", role = "assistant", raw_role = "assistant", text = "pushed" })
		require("kcrew.core.bus").emit("chat:updated", "mate")
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, -2, -1, false)[1] == "pushed"
		end)
	end)

	it("shows the receipt in the header", function()
		local buf = open()
		local chat = require("kcrew.core.chats").get("mate")
		chat.receipt = "queued"
		require("kcrew.core.bus").emit("chat:receipt", "mate")
		local marks = vim.api.nvim_buf_get_extmarks(buf, ui.HEADER_NAMESPACE, 0, -1, { details = true })
		local text = {}
		for _, chunk in ipairs(marks[1][4].virt_lines[1]) do
			table.insert(text, chunk[1])
		end
		assert.is_truthy(table.concat(text):find("queued", 1, true))
	end)

	it("opens the input with i and stops the turn with <C-c>", function()
		local stopped
		local chats = require("kcrew.core.chats")
		open()
		chats.stop = function(slug, cb)
			stopped = slug
			cb(true)
		end
		vim.api.nvim_feedkeys(vim.keycode("<C-c>"), "x", false)
		assert.are.equal("mate", stopped)
		vim.api.nvim_feedkeys("i", "x", false)
		assert.is_truthy(vim.api.nvim_buf_get_name(0):find("/input", 1, true))
	end)

	it("opens the input with a too", function()
		open()
		vim.api.nvim_feedkeys("a", "x", false)
		assert.is_truthy(vim.api.nvim_buf_get_name(0):find("/input", 1, true))
	end)

	it("fits a wide table in the narrowest window that shows the chat, in any tab", function()
		local cells = "| 1 | " .. string.rep("word ", 30) .. "| " .. string.rep("text ", 30) .. "|"
		replies = { page({ "hello", "| # | Case | Rule |\n|---|---|---|\n" .. cells }) }
		vim.o.columns = 200
		local buf = open()
		vim.cmd("tabnew")
		vim.cmd("vsplit")
		local narrow = vim.api.nvim_get_current_win()
		vim.api.nvim_win_set_width(narrow, 90)
		vim.api.nvim_win_set_buf(narrow, buf)
		vim.api.nvim_exec_autocmds("WinResized", {})
		local text = vim.api.nvim_win_get_width(narrow) - vim.fn.getwininfo(narrow)[1].textoff
		support.wait(function()
			for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
				if line:match("^|") and vim.api.nvim_strwidth(line) > text then
					return false
				end
			end
			return true
		end)
		vim.cmd("silent! tabonly")
		vim.o.columns = 80
	end)

	it("fits the tables again when the gutter widens without a resize (a 'statuscolumn')", function()
		local cells = "| 1 | " .. string.rep("word ", 30) .. "| " .. string.rep("text ", 30) .. "|"
		replies = { page({ "hello", "| # | Case | Rule |\n|---|---|---|\n" .. cells }) }
		vim.o.columns = 120
		local buf = open()
		local win = vim.api.nvim_get_current_win()
		vim.wait(200)
		vim.wo[win].statuscolumn = "%l%s          "
		vim.cmd("redraw")
		vim.api.nvim_exec_autocmds("SafeState", {})
		local text = vim.api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
		support.wait(function()
			for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
				if line:match("^|") and vim.api.nvim_strwidth(line) > text then
					return false
				end
			end
			return true
		end)
		vim.wo[win].statuscolumn = ""
		vim.o.columns = 80
	end)

	it("fits the tables at once in a window whose 'statuscolumn' is not drawn yet", function()
		local cells = "| 1 | " .. string.rep("word ", 30) .. "| " .. string.rep("text ", 30) .. "|"
		replies = { page({ "hello", "| # | Case | Rule |\n|---|---|---|\n" .. cells }) }
		vim.o.columns = 120
		local buf = open()
		local win = vim.api.nvim_get_current_win()
		vim.wo[win].statuscolumn = "%l%s          "
		ui.render(buf)
		local width = vim.api.nvim_eval_statusline("%l%s          ", { winid = win, use_statuscol_lnum = 1 }).width
		local text = vim.api.nvim_win_get_width(win) - math.max(width, vim.fn.getwininfo(win)[1].textoff)
		for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
			if line:match("^|") then
				assert.is_true(vim.api.nvim_strwidth(line) <= text, line)
			end
		end
		vim.wo[win].statuscolumn = ""
		vim.o.columns = 80
	end)

	it("goes to the window that already shows a chat instead of replacing the current one", function()
		replies = { page({ "hello" }), page({ "hi" }) }
		local mate = open("mate")
		local left = vim.api.nvim_get_current_win()
		vim.cmd("vsplit")
		local zed = open("zed")
		local right = vim.api.nvim_get_current_win()
		vim.api.nvim_set_current_win(left)
		ui.open("zed")
		assert.are.equal(right, vim.api.nvim_get_current_win())
		assert.are.equal(mate, vim.api.nvim_win_get_buf(left))
		assert.are.equal(zed, vim.api.nvim_win_get_buf(right))
	end)

	it("still splits when asked, even if the chat is shown", function()
		local mate = open("mate")
		local before = #vim.api.nvim_tabpage_list_wins(0)
		ui.open("mate", { split = true })
		assert.are.equal(before + 1, #vim.api.nvim_tabpage_list_wins(0))
		assert.are.equal(mate, vim.api.nvim_get_current_buf())
	end)

	it("sets its keys again when the chat is entered without them", function()
		local buf = open()
		for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
			vim.api.nvim_buf_del_keymap(buf, "n", map.lhs)
		end
		vim.cmd("enew")
		vim.api.nvim_set_current_buf(buf)
		assert.are.equal("Kcrew: write a message", vim.fn.maparg("i", "n", false, true).desc)
	end)

	it("maps <C-j> in Insert mode too, to the box like in Normal mode", function()
		local buf = open()
		local desc = vim.fn.maparg("<C-j>", "i", false, true).desc
		assert.are.equal(vim.fn.maparg("<C-j>", "n", false, true).desc, desc)
		assert.are.equal(1, vim.fn.maparg("<C-j>", "i", false, true).buffer)
		assert.are.equal(buf, vim.api.nvim_get_current_buf())
	end)

	it("colors the headers of a bot with its own color", function()
		local buf = open()
		local group = require("kcrew.ui.highlights").for_bot("mate")
		local found = false
		for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ui.NAMESPACE, 0, -1, { details = true })) do
			if mark[2] == 3 and mark[4].hl_group == group then
				found = true
			end
		end
		assert.is_true(found, vim.inspect(vim.api.nvim_buf_get_lines(buf, 0, 4, false)))
	end)

	it("keeps one width when it swings between two close values, and follows a real resize", function()
		local buf = open()
		local win = vim.api.nvim_get_current_win()
		local view = require("kcrew.ui.chat.state").views[buf]
		local function gutter(signs)
			vim.wo[win].signcolumn = signs
			return ui.width_for(buf, view)
		end
		local wide = gutter("yes:1")
		local narrow = gutter("yes:2")
		assert.are.equal(wide - 2, narrow)
		assert.are.equal(narrow, gutter("yes:1"))
		assert.are.equal(narrow, gutter("yes:2"))
		assert.are.equal(narrow, gutter("yes:1"))
		vim.cmd("vsplit")
		assert.is_true(ui.width_for(buf, view) < narrow - 2)
		vim.cmd("only")
		vim.wo.signcolumn = "yes:1"
	end)

	it("opens the input with o too", function()
		open()
		vim.api.nvim_feedkeys("o", "x", false)
		assert.is_truthy(vim.api.nvim_buf_get_name(0):find("/input", 1, true))
	end)

	it("announces that updates are paused, once", function()
		open()
		require("kcrew.core.bus").emit("chat:error", "mate", "offline")
		assert.are.equal(1, #notified)
		assert.is_truthy(notified[1].message:find("paused", 1, true))
	end)

	describe("tool pills", function()
		local function tool(id, title)
			return {
				id = id,
				role = "tool",
				raw_role = "tool",
				text = "Tool: " .. title,
				tool = { title = title, input = '{"command":"ls"}', output = "a\nb", kind = "", done = true, call_id = id },
			}
		end

		local function with_tools()
			replies = {
				{
					messages = { tool("t1", "First"), tool("t2", "Second") },
					skipped = 0,
					total = 2,
					has_more = false,
					next_before = 0,
					running = false,
				},
			}
			return open()
		end

		it("shows each call on one line, one after the other", function()
			local buf = with_tools()
			assert.are.same({ "  [ First ]  ✓", "  [ Second ]  ✓" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
		end)

		it("sets no fold at all", function()
			local buf = with_tools()
			local win = vim.api.nvim_get_current_win()
			assert.are.equal("manual", vim.wo[win].foldmethod)
			assert.are.equal("0", vim.wo[win].foldexpr)
			assert.is_nil(ui.foldexpr)
			for lnum = 1, vim.api.nvim_buf_line_count(buf) do
				assert.are.equal(-1, vim.fn.foldclosed(lnum))
			end
		end)

		it("keeps treesitter folds off when a FileType hook turns them on", function()
			local group = vim.api.nvim_create_augroup("test_ts_folds", { clear = true })
			vim.api.nvim_create_autocmd("FileType", {
				group = group,
				pattern = "kcrew",
				callback = function()
					vim.wo.foldexpr = "v:lua.vim.treesitter.foldexpr()"
					vim.wo.foldmethod = "expr"
				end,
			})
			local buf = with_tools()
			vim.api.nvim_del_augroup_by_id(group)
			for _, win in ipairs(vim.fn.win_findbuf(buf)) do
				assert.are.equal("manual", vim.wo[win].foldmethod)
				assert.is_false(vim.wo[win].foldenable)
			end
		end)

		it("offers the details and the app on a pill, not the bot-wide app entry twice", function()
			with_tools()
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			local list = menu_labels()
			assert.are.equal("Show details", list[1])
			assert.are.equal("Open in the app", list[2])
			local count = 0
			for _, label in ipairs(list) do
				count = count + (label == "Open in the app" and 1 or 0)
			end
			assert.are.equal(1, count)
		end)

		it("does not offer them on a text message", function()
			open()
			local list = menu_labels()
			assert.is_false(vim.tbl_contains(list, "Show details"))
		end)

		it("shows the whole input and output in a read-only float closed by q", function()
			with_tools()
			local detail = require("kcrew.ui.detail")
			local win =
				detail.open({ title = "Run", input = '{"command":"ls"}', output = "one\ntwo", done = true, call_id = "" })
			local buf = vim.api.nvim_win_get_buf(win)
			assert.are.equal("editor", vim.api.nvim_win_get_config(win).relative)
			assert.are.same(
				{ "Run", "", "Input", "ls", "", "Output", "one", "two" },
				vim.api.nvim_buf_get_lines(buf, 0, -1, false)
			)
			assert.is_false(vim.bo[buf].modifiable)
			vim.api.nvim_feedkeys("q", "x", false)
			assert.is_false(vim.api.nvim_win_is_valid(win))
		end)
	end)

	describe("window options", function()
		it("do not follow a normal file shown later in the chat window", function()
			local before = {}
			local names = {
				"foldmethod",
				"foldexpr",
				"foldtext",
				"foldlevel",
				"foldenable",
				"wrap",
				"linebreak",
				"number",
				"relativenumber",
				"signcolumn",
				"numberwidth",
				"fillchars",
			}
			vim.cmd("enew")
			local win = vim.api.nvim_get_current_win()
			for _, name in ipairs(names) do
				before[name] = vim.wo[win][name]
			end
			local global_number = vim.go.number
			open()
			assert.is_true(vim.wo[win].number)
			assert.are.equal("yes:1", vim.wo[win].signcolumn)
			local file = vim.fn.tempname()
			vim.fn.writefile({ "x" }, file)
			vim.cmd("edit " .. vim.fn.fnameescape(file))
			assert.are.equal(win, vim.api.nvim_get_current_win())
			for _, name in ipairs(names) do
				assert.are.equal(before[name], vim.wo[win][name], name .. " leaked into the file")
				assert.are.equal(before[name], vim.go[name], name .. " global changed")
			end
			assert.are.equal(global_number, vim.go.number)
			vim.cmd("buffer #")
			assert.is_true(vim.wo[win].number)
			assert.are.equal("yes:1", vim.wo[win].signcolumn)
		end)
	end)

	describe("moving between bots", function()
		before_each(function()
			local list = {
				{ slug = "mate", display = "Mate", slot_key = "slot-mate", state = "idle", unread = false },
				{ slug = "zed", display = "Zed", slot_key = "slot-zed", state = "approval", unread = false },
			}
			bots.list = function()
				return list
			end
			bots.refresh = function(cb)
				cb(list)
			end
			replies = {}
			for _ = 1, 6 do
				table.insert(replies, page({ "hello" }))
			end
		end)

		it("opens the next and the previous bot in the same window with ]b and [b", function()
			local buf = open("mate")
			local window = vim.api.nvim_get_current_win()
			vim.cmd("normal ]b")
			support.wait(function()
				return vim.api.nvim_buf_get_name(0):find("bot/zed", 1, true) ~= nil
			end)
			assert.are.equal(window, vim.api.nvim_get_current_win())
			vim.cmd("normal [b")
			support.wait(function()
				return vim.api.nvim_get_current_buf() == buf
			end)
		end)

		it("jumps to the bot that waits for the user", function()
			open("mate")
			ui.go("attention")
			support.wait(function()
				return vim.api.nvim_buf_get_name(0):find("bot/zed", 1, true) ~= nil
			end)
		end)

		it("says so when nobody waits", function()
			bots.list()[2].state = "idle"
			open("mate")
			ui.go("attention")
			assert.is_truthy(notified[#notified].message:find("waiting", 1, true))
		end)

		it("opens a bot in the chat window, not in the input window", function()
			open("mate")
			local chat_window = vim.api.nvim_get_current_win()
			require("kcrew.ui.input").open("mate")
			vim.cmd.stopinsert()
			ui.go("next")
			support.wait(function()
				return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(chat_window)):find("bot/zed", 1, true) ~= nil
			end)
			assert.is_truthy(vim.api.nvim_buf_get_name(0):find("bot/zed", 1, true))
		end)
	end)

	describe("decisions", function()
		local chats, decided, decided_for

		before_each(function()
			chats = require("kcrew.core.chats")
			decided = {}
			chats.decide = function(slug, action, cb, expected)
				table.insert(decided, { slug, action })
				decided_for = expected
				cb(true)
			end
		end)

		local function approval(command)
			return {
				tool = "do it",
				input = vim.json.encode({ command = command }),
				kind = "",
				request_id = "4",
				request_mid = "",
				origin = "native",
			}
		end

		it("shows the pending approval in the chat and approves with the approve action", function()
			local buf = open()
			chats.apply_slot(chats.get("mate"), { approval = approval("touch x") })
			support.wait(function()
				return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):find("Approval needed", 1, true)
			end)
			require("kcrew").actions.approve()
			assert.are.same({ { "mate", "approved" } }, decided)
		end)

		it("refuses with the refuse action", function()
			open()
			chats.apply_slot(chats.get("mate"), { approval = approval("touch x") })
			require("kcrew").actions.refuse()
			assert.are.same({ { "mate", "rejected" } }, decided)
		end)

		it("sends nothing on approve until a destructive command is confirmed, and puts Refuse first", function()
			open()
			chats.apply_slot(chats.get("mate"), { approval = approval("rm -rf build") })
			local menu
			package.loaded["honcho"] = {
				menu = function(title, items)
					menu = { title = title, items = items }
				end,
			}
			require("kcrew").actions.approve()
			assert.are.same({}, decided)
			assert.are.equal("Refuse", menu.items[1].label)
			menu.items[2].action()
			assert.are.same({ { "mate", "approved" } }, decided)
			package.loaded["honcho"] = nil
		end)

		it("binds the approval the destructive menu was opened for", function()
			open()
			chats.apply_slot(chats.get("mate"), { approval = approval("rm -rf build") })
			local menu
			package.loaded["honcho"] = {
				menu = function(_, items)
					menu = items
				end,
			}
			require("kcrew").actions.approve()
			local other = vim.tbl_extend("force", approval("rm -rf dist"), { request_id = "9" })
			chats.apply_slot(chats.get("mate"), { approval = other })
			menu[2].action()
			assert.are.equal("4", decided_for)
			package.loaded["honcho"] = nil
		end)

		it("asks for a separate confirmation before always allowing a command", function()
			open()
			chats.apply_slot(chats.get("mate"), { approval = approval("touch x") })
			local spec
			package.loaded["honcho"] = {
				confirm = function(given)
					spec = given
				end,
			}
			require("kcrew").actions.always_allow()
			assert.are.same({}, decided)
			assert.are.equal("Always allow", spec.label)
			spec.on_confirm()
			assert.are.same({ { "mate", "trust_command" } }, decided)
			package.loaded["honcho"] = nil
		end)

		it("never offers to always allow a destructive command", function()
			open()
			chats.apply_slot(chats.get("mate"), { approval = approval("rm -rf build") })
			local offered = false
			package.loaded["honcho"] = {
				confirm = function()
					offered = true
				end,
			}
			require("kcrew").actions.always_allow()
			assert.is_false(offered)
			assert.are.same({}, decided)
			assert.is_truthy(notified[#notified].message:find("never for good", 1, true))
			package.loaded["honcho"] = nil
		end)

		it("says so when approve is run with nothing pending", function()
			open()
			require("kcrew").actions.approve()
			assert.are.same({}, decided)
			assert.is_truthy(notified[#notified].message:find("Nothing is waiting", 1, true))
		end)

		it("answers a question through the menu, one choice per question", function()
			local answers
			chats.answer = function(_, given, cb)
				answers = given
				cb(true)
			end
			open()
			chats.set_question(chats.get("mate"), {
				ask_id = "q",
				slot = "slot-mate",
				questions = {
					{
						question = "Color?",
						header = "C",
						options = { { label = "Red", description = "" }, { label = "Blue", description = "" } },
						multi = false,
					},
				},
			})
			package.loaded["honcho"] = {
				menu = function(_, items)
					items[2].action()
				end,
			}
			require("kcrew").actions.answer()
			assert.are.same({ ["Color?"] = "Blue" }, answers)
			package.loaded["honcho"] = nil
		end)

		it("dismisses with the dismiss action", function()
			local dismissed
			chats.answer = function(_, given, cb)
				dismissed = given == nil
				cb(true)
			end
			open()
			require("kcrew").actions.dismiss()
			assert.is_true(dismissed)
		end)
	end)

	it("lists the file references of a message in the quickfix list with the refs_quickfix action", function()
		local root = vim.fn.resolve(vim.fn.tempname())
		vim.fn.mkdir(root, "p")
		vim.fn.writefile({ "x", "y", "z" }, root .. "/a.lua")
		local previous = vim.fn.getcwd()
		vim.cmd.cd(root)
		replies = { page({ "see a.lua:2 and a.lua:3, not missing.lua:1" }) }
		open()
		vim.api.nvim_win_set_cursor(0, { 2, 0 })
		require("kcrew").actions.refs_quickfix()
		local items = vim.fn.getqflist()
		assert.are.equal(2, #items)
		assert.are.equal(2, items[1].lnum)
		assert.are.equal(3, items[2].lnum)
		vim.cmd.cclose()
		vim.cmd.cd(previous)
		vim.fn.delete(root, "rf")
	end)

	it("says so when a message has no readable reference", function()
		open()
		vim.api.nvim_win_set_cursor(0, { 2, 0 })
		require("kcrew").actions.refs_quickfix()
		assert.is_truthy(notified[#notified].message:find("No readable file reference", 1, true))
	end)

	describe("gutter", function()
		it("shows line numbers, relative ones, and a sign column by default", function()
			open()
			assert.is_true(vim.wo.number)
			assert.is_true(vim.wo.relativenumber)
			assert.are.equal("yes:1", vim.wo.signcolumn)
		end)

		it("follows the options", function()
			require("kcrew.config").get().chat.number = false
			require("kcrew.config").get().chat.relativenumber = false
			require("kcrew.config").get().chat.signs = false
			open()
			assert.is_false(vim.wo.number)
			assert.is_false(vim.wo.relativenumber)
			assert.are.equal("no", vim.wo.signcolumn)
		end)

		it("puts a colored mark at the start of each message", function()
			local buf = open()
			local marks = vim.api.nvim_buf_get_extmarks(buf, ui.NAMESPACE, 0, -1, { details = true })
			local signs = vim.tbl_filter(function(mark)
				return mark[4].sign_text ~= nil
			end, marks)
			assert.are.equal(3, #signs)
			assert.are.equal("KcrewUser", signs[1][4].sign_hl_group)
			assert.are.equal("KcrewBot", signs[2][4].sign_hl_group)
		end)

		it("draws no mark when signs are off", function()
			require("kcrew.config").get().chat.signs = false
			local buf = open()
			for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ui.NAMESPACE, 0, -1, { details = true })) do
				assert.is_nil(mark[4].sign_text)
			end
		end)
	end)
	describe("markdown", function()
		local sample = "| name | n |\n|---|---|\n| a | 12345 |\n\n```lua\nlocal x = 1\n```"

		---@param buf integer
		---@param row integer 0-based
		---@param col integer
		---@return string[]
		local function captures(buf, row, col)
			vim.treesitter.get_parser(buf, "markdown"):parse(true)
			return vim.tbl_map(function(item)
				return item.lang .. ":" .. item.capture
			end, vim.treesitter.get_captures_at_pos(buf, row, col))
		end

		before_each(function()
			replies = { page({ "# not a title", sample }) }
		end)

		it("aligns a table and highlights a code block of the answer, and keeps both when it is rewritten", function()
			local buf = open()
			local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
			assert.are.equal("| name | n     |", lines[5])
			assert.are.equal("| a    | 12345 |", lines[7])
			assert.is_truthy(vim.tbl_contains(captures(buf, 4, 0), "markdown:punctuation.special"))
			assert.is_truthy(vim.tbl_contains(captures(buf, 9, 0), "lua:keyword"))
			ui.render(buf)
			ui.render(buf)
			assert.are.equal("| name | n     |", vim.api.nvim_buf_get_lines(buf, 4, 5, false)[1])
			assert.is_truthy(vim.tbl_contains(captures(buf, 9, 0), "lua:keyword"))
		end)

		it("reads only the answers of the bot as markdown", function()
			local buf = open()
			assert.are.same({}, captures(buf, 1, 4))
		end)

		it("keeps the text and the whole-buffer highlight of before when it is off", function()
			require("kcrew.config").get().chat.markdown = false
			local buf = open()
			assert.are.equal("|---|---|", vim.api.nvim_buf_get_lines(buf, 5, 6, false)[1])
			assert.is_truthy(vim.tbl_contains(captures(buf, 1, 4), "markdown:markup.heading.1"))
		end)
	end)
	describe("file references", function()
		---@param buf integer
		---@return table[] extmarks of the references: { row, col, details }
		local function mentions(buf)
			return vim.tbl_filter(function(mark)
				return mark[4].hl_group == "KcrewFileRef"
			end, vim.api.nvim_buf_get_extmarks(buf, ui.NAMESPACE, 0, -1, { details = true }))
		end

		it("highlights @path in the messages, and again after every re-render", function()
			replies = { page({ "look at @lua/a.lua:3-9 please", "and `@b.lua` or @c.lua" }) }
			local buf = open()
			local first = mentions(buf)
			assert.are.equal(2, #first)
			assert.is_true(first[1][4].priority > 100)
			ui.render(buf)
			ui.render(buf)
			assert.are.equal(2, #mentions(buf))
		end)
	end)

	describe("menu-first keys", function()
		---@param buf integer
		---@return table<string, table>
		local function maps(buf)
			local found = {}
			for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
				found[map.lhs] = map
			end
			return found
		end

		it("maps no key for the actions and leaves gx to Neovim", function()
			local found = maps(open())
			for _, lhs in ipairs({ "ga", "gA", "gd", "gq", "gx", "gc", "gQ" }) do
				assert.is_nil(found[lhs], lhs)
			end
			assert.are.equal(1, found["<CR>"].nowait)
		end)

		it("maps the keys of chat.keys in the chat only", function()
			require("kcrew.config").setup({ chat = { keys = { approve = "ga", dismiss = "gx" } } })
			local buf = open()
			local found = maps(buf)
			assert.is_truthy(found.ga)
			assert.is_truthy(found.gx)
			assert.is_nil(found.gd)
			local other = vim.api.nvim_create_buf(false, true)
			assert.is_nil(maps(other).ga)
		end)

		it("warns once about an unknown action of chat.keys", function()
			require("kcrew.config").setup({ chat = { keys = { levitate = "gz" } } })
			open()
			open()
			local warnings = vim.tbl_filter(function(entry)
				return entry.message:find("unknown action `levitate`", 1, true)
			end, notified)
			assert.are.equal(1, #warnings)
		end)

		it("refuses a chat.keys that is not a table of strings", function()
			local errors = require("kcrew.config").setup({ chat = { keys = { approve = 1 } } })
			assert.are.equal(1, #errors)
			assert.are.same({}, require("kcrew.config").get().chat.keys)
		end)

		it("has a <Plug> mapping that calls each action", function()
			local called = {}
			local keymaps = require("kcrew.ui.chat.keymaps")
			local run = keymaps.run
			keymaps.run = function(name)
				table.insert(called, name)
			end
			for _, name in ipairs(require("kcrew.actions").NAMES) do
				local plug = "<Plug>(kcrew-" .. name:gsub("_", "-") .. ")"
				assert.are_not.equal("", vim.fn.maparg(plug, "n"), plug)
				vim.api.nvim_feedkeys(vim.keycode(plug), "x", false)
			end
			keymaps.run = run
			assert.are.same(require("kcrew.actions").NAMES, called)
		end)

		it("offers every action in the <CR> menu", function()
			local act = setmetatable({}, {
				__index = function()
					return function() end
				end,
			})
			local labels = {}
			local items = require("kcrew.ui.menus").chat_items({
				approval = true,
				destructive = false,
				question = true,
				card = true,
				refs = true,
				message = "assistant",
				nav = { cycle = false, bots = 1, muted = false },
			}, act)
			for _, item in ipairs(helpers.pickable(items)) do
				labels[item.label] = true
			end
			for _, label in ipairs({
				"Approve the tool call",
				"Always allow this command",
				"Refuse the tool call",
				"Answer the question",
				"Dismiss the question",
				"Decline the card",
				"List the file references (quickfix)",
			}) do
				assert.is_true(labels[label], label)
			end
		end)
	end)
end)
