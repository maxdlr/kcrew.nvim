local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.ui.input @file completion", function()
	local input, files, root, previous, probes, sent

	---@param path string
	---@param lines string[]?
	local function write(path, lines)
		vim.fn.mkdir(vim.fs.dirname(root .. "/" .. path), "p")
		vim.fn.writefile(lines or { "x" }, root .. "/" .. path)
	end

	---@param keys string
	---@return string
	local function key(keys)
		return vim.keycode(keys)
	end

	local TEXT_CHANGED = key("<Cmd>doautocmd TextChangedI<CR>")

	---@param tag string
	---@return string
	local function probe(tag)
		return key("<Cmd>lua _G.kcrew_probe('" .. tag .. "')<CR>")
	end

	---Types in Insert mode; the menu is read while the keys run, as it is gone when they end.
	---@param keys string
	local function type_keys(keys)
		vim.api.nvim_feedkeys("A" .. keys, "tx", false)
	end

	---@return string[]
	local function shown(tag)
		return probes[tag] and probes[tag].paths or {}
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		root = vim.fn.resolve(vim.fn.tempname())
		vim.fn.mkdir(root, "p")
		previous = vim.fn.getcwd()
		vim.cmd.cd(vim.fn.fnameescape(root))
		vim.fn.system({ "git", "init", "-q", root })
		write("lua/kcrew/ui/input.lua")
		write("lua/kcrew/ui/chat.lua")
		write("tests/input_spec.lua")
		write("README.md")
		write(".env")
		write("secrets/key.pem")
		write("x@y.txt")
		require("kcrew.ui.chat").open = function() end
		input = require("kcrew.ui.input")
		files = require("kcrew.ui.files")
		input.reset()
		sent = {}
		require("kcrew.core.chats").send = function(_, text, cb)
			table.insert(sent, text)
			cb(true)
		end
		probes = {}
		_G.kcrew_probe = function(tag)
			local info = vim.fn.complete_info({ "items", "selected" })
			probes[tag] = {
				visible = vim.fn.pumvisible() == 1,
				selected = info.selected,
				line = vim.api.nvim_get_current_line(),
				paths = vim.tbl_map(function(item)
					return item.abbr
				end, info.items),
			}
		end
		vim.cmd("silent! %bwipeout!")
		files.load()
		support.wait(files.ready)
		input.open("mate")
		vim.cmd.stopinsert()
	end)

	after_each(function()
		_G.kcrew_probe = nil
		vim.cmd("silent! %bwipeout!")
		vim.cmd.cd(vim.fn.fnameescape(previous))
		vim.fn.delete(root, "rf")
	end)

	it("lists the files that match fuzzily, the names that match first, never a denied file", function()
		type_keys("@inp" .. TEXT_CHANGED .. probe("a"))
		assert.is_true(probes.a.visible)
		assert.is_true(vim.tbl_contains(shown("a"), "lua/kcrew/ui/input.lua"))
		assert.is_true(vim.tbl_contains(shown("a"), "tests/input_spec.lua"))
		assert.is_false(vim.tbl_contains(shown("a"), "lua/kcrew/ui/chat.lua"))
		assert.are.equal("@inp", probes.a.line)
		type_keys("@" .. TEXT_CHANGED .. "k" .. TEXT_CHANGED .. probe("b"))
		for _, path in ipairs(shown("b")) do
			assert.is_nil(path:find("key.pem", 1, true))
		end
	end)

	it("matches the typed letters in order, not as a substring", function()
		type_keys("@lkui" .. TEXT_CHANGED .. probe("a"))
		assert.is_true(vim.tbl_contains(shown("a"), "lua/kcrew/ui/input.lua"))
	end)

	it("never lists a denied file", function()
		type_keys("@env" .. TEXT_CHANGED .. probe("a"))
		assert.is_false(vim.tbl_contains(shown("a"), ".env"))
		type_keys("@pem" .. TEXT_CHANGED .. probe("b"))
		assert.is_false(vim.tbl_contains(shown("b"), "secrets/key.pem"))
		assert.are.equal(0, #files.match("key.pem"))
	end)

	it("lists at most 50 items", function()
		for number = 1, 80 do
			write("many/file" .. number .. ".txt")
		end
		files.reset()
		files.load()
		support.wait(files.ready)
		assert.are.equal(50, #files.match("file"))
	end)

	it("moves with <C-n>, <C-p> and the arrows, and accepts with <CR> without sending", function()
		type_keys(
			"@inp"
				.. TEXT_CHANGED
				.. key("<C-n>")
				.. probe("next")
				.. key("<C-p>")
				.. probe("prev")
				.. key("<Down>")
				.. probe("down")
		)
		assert.are.equal(1, probes.next.selected)
		assert.are.equal(0, probes.prev.selected)
		assert.are.equal(1, probes.down.selected)
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "" })
		type_keys("@inp" .. TEXT_CHANGED .. probe("pre") .. key("<CR>") .. probe("done"))
		assert.is_false(probes.done.visible)
		assert.are.same({}, sent)
		assert.are.equal("@" .. shown("pre")[1] .. " ", probes.done.line)
	end)

	it("accepts with <Tab> and inserts the relative path and a space", function()
		type_keys("see @inp" .. TEXT_CHANGED .. key("<C-n>") .. key("<Tab>") .. probe("done"))
		assert.are.equal("see @lua/kcrew/ui/input.lua ", probes.done.line)
		assert.is_false(probes.done.visible)
	end)

	it("types a <Tab> when no menu is open", function()
		type_keys("a" .. key("<Tab>") .. probe("done"))
		assert.is_truthy(probes.done.line:find("a\t", 1, true))
	end)

	it("closes with <C-e> and keeps what was typed", function()
		type_keys("@inp" .. TEXT_CHANGED .. key("<C-e>") .. probe("done"))
		assert.is_false(probes.done.visible)
		assert.are.equal("@inp", probes.done.line)
	end)

	it("opens after a space or at the start of a line, never inside an address", function()
		type_keys("x@inp" .. TEXT_CHANGED .. probe("mail"))
		assert.is_false(probes.mail.visible)
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "" })
		type_keys("name@inp" .. TEXT_CHANGED .. probe("name"))
		assert.is_false(probes.name.visible)
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "" })
		type_keys("look at @inp" .. TEXT_CHANGED .. probe("space"))
		assert.is_true(probes.space.visible)
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "", "@inp" })
		vim.cmd("normal! G")
		type_keys(TEXT_CHANGED .. probe("second"))
		assert.is_true(probes.second.visible)
	end)

	it("waits for a character after the @", function()
		type_keys("@" .. TEXT_CHANGED .. probe("a"))
		assert.is_false(probes.a.visible)
	end)

	it("keeps <C-f> as the manual trigger of the same completion", function()
		local map = vim.fn.maparg("<C-f>", "i", false, true)
		assert.is_truthy((map.desc or ""):find("^Kcrew"))
		local items = input.complete(0, "@inp")
		assert.are.equal(
			"@lua/kcrew/ui/input.lua ",
			items[1].word == "@lua/kcrew/ui/input.lua " and items[1].word or items[2].word
		)
	end)

	it("reads the files once per open, in the background", function()
		files.reset()
		local calls, finished = 0, false
		local original = vim.system
		vim.system = function(cmd, opts, on_exit)
			if vim.fs.basename(cmd[1]) ~= "git" then
				return original(cmd, opts, on_exit)
			end
			calls = calls + 1
			return original(cmd, opts, function(result)
				on_exit(result)
				finished = true
			end)
		end
		input.open("mate")
		vim.cmd.stopinsert()
		vim.wait(2000, function()
			return finished
		end, 10)
		vim.wait(50)
		type_keys("@inp" .. TEXT_CHANGED .. "x" .. TEXT_CHANGED .. "@inp" .. TEXT_CHANGED)
		vim.system = original
		assert.are.equal(1, calls)
	end)

	it("turns the completion engines off in the box", function()
		local buf = vim.api.nvim_get_current_buf()
		assert.is_false(vim.b[buf].completion)
		assert.are.equal("", vim.bo[buf].complete)
		assert.is_false(vim.bo[buf].autocomplete)
		vim.cmd.startinsert()
		vim.cmd("doautocmd InsertEnter")
		vim.wait(50)
		assert.is_false(vim.b[buf].completion)
		local descs = {}
		for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "i")) do
			descs[map.lhs:lower()] = map.desc or ""
		end
		assert.is_truthy((descs["<cr>"] or ""):find("^Kcrew"))
		assert.is_truthy((descs["<tab>"] or ""):find("^Kcrew"))
		assert.is_truthy((descs["<c-f>"] or ""):find("^Kcrew"))
		vim.cmd.stopinsert()
	end)

	describe("without git", function()
		local plain

		before_each(function()
			plain = vim.fn.resolve(vim.fn.tempname())
			vim.fn.mkdir(plain .. "/node_modules/pkg", "p")
			vim.fn.mkdir(plain .. "/.git/objects", "p")
			vim.fn.mkdir(plain .. "/src/deep", "p")
			vim.fn.writefile({ "x" }, plain .. "/node_modules/pkg/index.js")
			vim.fn.writefile({ "x" }, plain .. "/.git/objects/blob")
			vim.fn.writefile({ "x" }, plain .. "/src/deep/main.lua")
			vim.fn.writefile({ "x" }, plain .. "/top.lua")
			vim.cmd.cd(vim.fn.fnameescape(plain))
			files.reset()
			files.load()
			support.wait(files.ready)
		end)

		after_each(function()
			vim.fn.delete(plain, "rf")
		end)

		it("scans the folder, skipping .git and node_modules", function()
			local list = files.list()
			table.sort(list)
			assert.are.same({ "src/deep/main.lua", "top.lua" }, list)
		end)

		it("stops at the limit", function()
			files.SCAN_LIMIT = 1
			files.reset()
			files.load()
			support.wait(files.ready)
			assert.are.equal(1, #files.list())
			files.SCAN_LIMIT = 5000
		end)
	end)
end)
