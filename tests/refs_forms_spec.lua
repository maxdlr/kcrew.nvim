local helpers = require("tests.helpers")
local support = require("tests.support")

describe("file references in every written form", function()
	local refs

	before_each(function()
		helpers.unload({ "kcrew" })
		refs = require("kcrew.ui.refs")
	end)

	---@param line string
	---@param needle string Text whose first character is under the cursor
	---@return KcrewRef?
	local function at(line, needle)
		return refs.at(line, assert(line:find(needle, 1, true)))
	end

	local cases = {
		{ "`/abs/path/file.lua` here", "/abs", "/abs/path/file.lua", 0 },
		{ "see /abs/path/file.lua.", "/abs", "/abs/path/file.lua", 0 },
		{ "see `lua/x/y.lua` now", "lua/x", "lua/x/y.lua", 0 },
		{ "see @lua/x/y.lua now", "lua/x", "lua/x/y.lua", 0 },
		{ "see @lua/x/y.lua now", "@lua", "lua/x/y.lua", 0 },
		{ "~/.config/nvim/lua/plugins/kcrew.lua", "nvim", "~/.config/nvim/lua/plugins/kcrew.lua", 0 },
		{ "`~/.config/nvim/lua/plugins/kcrew.lua`", "nvim", "~/.config/nvim/lua/plugins/kcrew.lua", 0 },
		{ "- `lua/x.lua`", "lua/x", "lua/x.lua", 0 },
		{ "| 1 | lua/x/chat.lua | x |", "chat", "lua/x/chat.lua", 0 },
		{ "open ./a/b.lua, then", "b.lua", "./a/b.lua", 0 },
		{ "open ../a/b.lua;", "b.lua", "../a/b.lua", 0 },
		{ "(see x.lua)", "x.lua", "x.lua", 0 },
		{ '"lua/x.lua"', "lua/x", "lua/x.lua", 0 },
		{ "at `lua/x.lua:12`", "x.lua", "lua/x.lua", 12 },
		{ "at lua/x.lua:12-30)", "x.lua", "lua/x.lua", 12 },
		{ "at lua/x.lua:12:5.", "x.lua", "lua/x.lua", 12 },
		{ "at a:7", "a:7", "a", 7 },
	}

	for _, case in ipairs(cases) do
		it("detects " .. case[1], function()
			local ref = at(case[1], case[2])
			assert.is_truthy(ref)
			assert.are.equal(case[3], ref.path)
			assert.are.equal(case[4], ref.first)
		end)
	end

	it("reports the last line of a range", function()
		assert.are.equal(30, at("lua/x.lua:12-30", "x.lua").last)
	end)

	it("ignores URLs and plain words", function()
		assert.is_nil(at("go to https://example.com/a/b.lua now", "example"))
		assert.is_nil(at("go to https://example.com/a/b.lua:12 now", "b.lua"))
		assert.is_nil(at("go to //example.com/a", "example"))
		assert.is_nil(at("just words here", "words"))
		assert.is_nil(at("version 1.2.3 ok", "1.2"))
		assert.is_nil(at("`lua/x.lua` after", "after"))
	end)
end)

describe("gf in a Kcrew buffer", function()
	local ui, chat_api, connection, bots, notified, restore, root, previous

	---@param texts string[]
	local function page(texts)
		return {
			messages = { { id = "m1", role = "assistant", raw_role = "assistant", text = table.concat(texts, "\n") } },
			skipped = 0,
			total = 1,
			has_more = false,
			next_before = 0,
			running = false,
			etag = '"e1"',
		}
	end

	---@param texts string[]
	---@return integer buf
	---@return integer win
	local function open(texts)
		chat_api.history = function(_, _, cb)
			cb(page(texts), nil, false)
		end
		ui.open("mate")
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= "Loading…"
		end)
		return buf, vim.api.nvim_get_current_win()
	end

	---@param buf integer
	---@param needle string
	local function put_cursor(buf, needle)
		for number, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
			local col = line:find(needle, 1, true)
			if col then
				return vim.api.nvim_win_set_cursor(0, { number, col - 1 })
			end
		end
		error("not in the buffer: " .. needle)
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
		notified, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
		root = vim.fn.resolve(vim.fn.tempname())
		vim.fn.mkdir(root .. "/lua/x", "p")
		vim.fn.writefile({ "one", "two", "three" }, root .. "/lua/x/y.lua")
		vim.fn.writefile({ "one" }, root .. "/lua/x/chat.lua")
		previous = vim.fn.getcwd()
		vim.cmd.cd(root)
	end)

	after_each(function()
		vim.cmd.cd(previous)
		restore()
		vim.cmd("silent! %only!")
		vim.cmd("silent! %bwipeout!")
		vim.fn.delete(root, "rf")
	end)

	local forms = {
		{ "`" .. "/ROOT/lua/x/y.lua" .. "`", "ROOTy", 1 },
		{ "/ROOT/lua/x/y.lua", "ROOTy", 1 },
		{ "`lua/x/y.lua`", "lua/x/y", 1 },
		{ "@lua/x/y.lua", "lua/x/y", 1 },
		{ "- `lua/x/y.lua`", "lua/x/y", 1 },
		{ "see lua/x/y.lua:2", "lua/x/y", 2 },
		{ "see `lua/x/y.lua:2-3`", "lua/x/y", 2 },
	}

	for _, form in ipairs(forms) do
		it("opens " .. form[1] .. " in a split right of the chat", function()
			local text = form[1]:gsub("/ROOT", root)
			local buf, chat_win = open({ "intro", text })
			local needle = form[2] == "ROOTy" and (root .. "/lua/x/y") or form[2]
			put_cursor(buf, needle)
			vim.api.nvim_feedkeys("gf", "x", false)
			local file_win = vim.api.nvim_get_current_win()
			assert.are_not.equal(chat_win, file_win)
			assert.are.equal(root .. "/lua/x/y.lua", vim.fn.resolve(vim.api.nvim_buf_get_name(0)))
			assert.are.equal(form[3], vim.api.nvim_win_get_cursor(file_win)[1])
			assert.are.equal(buf, vim.api.nvim_win_get_buf(chat_win))
			assert.is_true(vim.api.nvim_win_get_position(file_win)[2] > vim.api.nvim_win_get_position(chat_win)[2])
		end)
	end

	it("opens a path from a table cell", function()
		local buf, chat_win = open({ "| 1 | lua/x/chat.lua | x |" })
		put_cursor(buf, "chat.lua")
		vim.api.nvim_feedkeys("gf", "x", false)
		assert.are.equal(root .. "/lua/x/chat.lua", vim.fn.resolve(vim.api.nvim_buf_get_name(0)))
		assert.are.equal(buf, vim.api.nvim_win_get_buf(chat_win))
	end)

	it("opens a file that only <cfile> and 'suffixesadd' find, never in the chat", function()
		vim.fn.writefile({ "x" }, root .. "/notes.md")
		local buf, chat_win = open({ "read notes now" })
		vim.bo[buf].suffixesadd = ".md"
		put_cursor(buf, "notes")
		vim.api.nvim_feedkeys("gf", "x", false)
		assert.are.equal(root .. "/notes.md", vim.fn.resolve(vim.api.nvim_buf_get_name(0)))
		assert.are.equal(buf, vim.api.nvim_win_get_buf(chat_win))
	end)

	it("tells there is no file and keeps the chat in its window", function()
		local buf, chat_win = open({ "just some words" })
		put_cursor(buf, "words")
		local cursor = vim.api.nvim_win_get_cursor(0)
		vim.api.nvim_feedkeys("gf", "x", false)
		assert.are.equal(chat_win, vim.api.nvim_get_current_win())
		assert.are.equal(buf, vim.api.nvim_win_get_buf(chat_win))
		assert.are.same(cursor, vim.api.nvim_win_get_cursor(0))
		assert.are.equal(1, #notified)
		assert.is_truthy(notified[1].message:find("No file under the cursor", 1, true))
	end)

	it("jumps to the window that shows the file in another tab", function()
		local buf = open({ "see lua/x/y.lua:3" })
		local chat_tab = vim.api.nvim_get_current_tabpage()
		vim.cmd.tabnew(vim.fn.fnameescape(root .. "/lua/x/y.lua"))
		local file_win = vim.api.nvim_get_current_win()
		local file_tab = vim.api.nvim_get_current_tabpage()
		vim.api.nvim_set_current_tabpage(chat_tab)
		vim.api.nvim_set_current_win(vim.fn.bufwinid(buf))
		put_cursor(buf, "lua/x/y")
		local windows = #vim.api.nvim_tabpage_list_wins(chat_tab)
		vim.api.nvim_feedkeys("gf", "x", false)
		assert.are.equal(file_win, vim.api.nvim_get_current_win())
		assert.are.equal(file_tab, vim.api.nvim_get_current_tabpage())
		assert.are.equal(3, vim.api.nvim_win_get_cursor(file_win)[1])
		assert.are.equal(windows, #vim.api.nvim_tabpage_list_wins(chat_tab))
	end)
end)
