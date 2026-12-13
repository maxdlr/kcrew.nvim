local support = require("tests.support")
local helpers = require("tests.helpers")

describe("kcrew.core.context", function()
	local context

	before_each(function()
		helpers.unload({ "kcrew" })
		context = require("kcrew.core.context")
	end)

	it("fills the placeholders of a template", function()
		assert.are.equal("a.lua:3-4", (context.render("{file}:{lines}", { file = "a.lua", lines = "3-4" })))
	end)

	it("does not expand placeholders found inside a value", function()
		local text = context.render("{selection}", { selection = "local t = '{file}'", file = "SECRET" })
		assert.are.equal("local t = '{file}'", text)
	end)

	it("refuses an unknown placeholder and returns no text", function()
		local text, err = context.render("{file} {nope}", { file = "a" })
		assert.is_nil(text)
		assert.is_truthy(err:find("{nope}", 1, true))
	end)

	it("leaves braces that are not placeholders alone", function()
		assert.are.equal("{ a b } {1}", (context.render("{ a b } {1}", {})))
	end)

	it("denies files under a denied folder, but not a file named like it", function()
		local patterns = require("kcrew.config").get().send.deny
		for _, path in ipairs({ ".ssh/config", "/home/me/.ssh/known_hosts", "app/secrets/x.txt", ".aws/credentials_bak" }) do
			assert.is_true(context.denied(path, patterns), path)
		end
		assert.is_false(context.denied("docs/secrets", patterns))
		assert.is_false(context.denied("src/secretsmanager.lua", patterns))
	end)

	it("denies the files that may hold secrets, whatever the folder", function()
		local patterns = require("kcrew.config").get().send.deny
		for _, path in ipairs({ ".env", "app/.env.local", "certs/server.pem", "k/id_rsa", "credentials.json", ".npmrc" }) do
			assert.is_true(context.denied(path, patterns), path)
		end
		for _, path in ipairs({ "src/env.lua", "README.md", "keys.md", "environment.ts" }) do
			assert.is_false(context.denied(path, patterns), path)
		end
	end)

	it("formats diagnostics readably, errors first, flattened and capped", function()
		local text = context.format_diagnostics({
			{ lnum = 9, col = 0, severity = 2, message = "unused\nvariable", source = "lua_ls" },
			{ lnum = 2, col = 4, severity = 1, message = "boom" },
		})
		assert.are.equal("- line 3:5 error: boom\n- line 10:1 warning: unused variable (lua_ls)", text)
		assert.are.equal("(none)", context.format_diagnostics({}))
		local many = {}
		for number = 1, 60 do
			table.insert(many, { lnum = number, col = 0, severity = 1, message = "m" })
		end
		local lines = vim.split(context.format_diagnostics(many), "\n")
		assert.are.equal(context.MAX_DIAGNOSTICS + 1, #lines)
		assert.are.equal("… and 10 more", lines[#lines])
		assert.is_true(#context.format_diagnostics({ { lnum = 0, col = 0, message = string.rep("x", 1000) } }) < 400)
	end)
end)

describe("kcrew.ui.send", function()
	local send, root, notified, restore

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		send = require("kcrew.ui.send")
		require("kcrew.core.starter").ensure = function(cb)
			cb()
		end
		root = vim.fn.resolve(vim.fn.tempname())
		vim.fn.mkdir(root, "p")
		vim.cmd.cd(root)
		vim.fn.writefile({ "local a = 1", "local b = 2", "return a + b" }, root .. "/mod.lua")
		vim.fn.writefile({ "TOKEN=abc" }, root .. "/.env")
		notified, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		restore()
		vim.cmd("silent! %bwipeout!")
		vim.fn.delete(root, "rf")
	end)

	---@param name string
	---@return integer
	local function edit(name)
		vim.cmd.edit(root .. "/" .. name)
		return vim.api.nvim_get_current_buf()
	end

	it("composes the selection with its path and lines", function()
		local buf = edit("mod.lua")
		vim.bo[buf].filetype = "lua"
		local text = send.compose(buf, "selection", { line1 = 1, line2 = 2 })
		assert.are.equal("mod.lua:1-2\n```lua\nlocal a = 1\nlocal b = 2\n```\n", text)
	end)

	it("composes a single line without a range of lines", function()
		local buf = edit("mod.lua")
		assert.is_truthy(send.compose(buf, "selection", { line1 = 3, line2 = 3 }):find("mod.lua:3\n", 1, true))
	end)

	it("composes the file path alone, and the diagnostics of the buffer", function()
		local buf = edit("mod.lua")
		assert.are.equal("@mod.lua\n", send.compose(buf, "file"))
		local namespace = vim.api.nvim_create_namespace("kcrew_test")
		vim.diagnostic.set(namespace, buf, { { lnum = 0, col = 6, severity = 1, message = "unused", source = "t" } })
		local text = send.compose(buf, "diagnostics")
		assert.is_truthy(text:find("Diagnostics for mod.lua", 1, true))
		assert.is_truthy(text:find("- line 1:7 error: unused (t)", 1, true))
	end)

	it("refuses a file that may hold secrets, without reading it", function()
		local buf = edit(".env")
		local text, err = send.compose(buf, "selection", { line1 = 1, line2 = 1 })
		assert.is_nil(text)
		assert.is_truthy(err:find("send.deny", 1, true))
		assert.is_nil(select(1, send.compose(buf, "file")))
	end)

	it("refuses a buffer that is not a file, and a selection without a range", function()
		vim.cmd.enew()
		assert.is_nil(select(1, send.compose(vim.api.nvim_get_current_buf(), "file")))
		local buf = edit("mod.lua")
		local text, err = send.compose(buf, "selection")
		assert.is_nil(text)
		assert.is_truthy(err:find("visual", 1, true))
	end)

	it("sends nothing when the template has an unknown placeholder", function()
		require("kcrew.config").get().send.templates.file = "{file} {oops}"
		local buf = edit("mod.lua")
		local text, err = send.compose(buf, "file")
		assert.is_nil(text)
		assert.is_truthy(err:find("{oops}", 1, true))
	end)

	it("puts the text in the message box of the chosen bot, and does not send it", function()
		local chats = require("kcrew.core.chats")
		local sent = false
		chats.send = function()
			sent = true
		end
		require("kcrew.ui.chat").open = function() end
		edit("mod.lua")
		send.run("file", "mate")
		assert.is_false(sent)
		assert.are.same({ "@mod.lua", "" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
		assert.is_truthy(vim.api.nvim_buf_get_name(0):find("bot/mate/input", 1, true))
	end)

	it("keeps what was already typed and adds the new text below it", function()
		require("kcrew.ui.chat").open = function() end
		edit("mod.lua")
		send.run("file", "mate")
		vim.cmd.stopinsert()
		vim.api.nvim_buf_set_lines(0, 0, 1, false, { "my question" })
		edit("mod.lua")
		send.run("file", "mate")
		local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
		assert.are.equal("my question", lines[1])
		assert.is_truthy(vim.tbl_contains(lines, "@mod.lua"))
	end)

	it("reports an unknown kind and does nothing else", function()
		edit("mod.lua")
		send.run("everything", "mate")
		assert.is_truthy(notified[1].message:find("unknown kind", 1, true))
	end)

	it("asks which bot when none is given", function()
		require("kcrew.core.bots").list = function()
			return { { slug = "a", display = "A" } }
		end
		require("kcrew.core.bots").ordered = function()
			return { { slug = "a", display = "A" } }
		end
		local prompt
		package.loaded["honcho"] = {
			choose = function(title, choices)
				prompt = title
				assert.are.equal(1, #choices)
				assert.are.equal("a", choices[1].value)
			end,
		}
		edit("mod.lua")
		send.run("file")
		package.loaded["honcho"] = nil
		assert.are.equal("Send to which bot?", prompt)
	end)

	it("goes to the last bot used when none is given, and to the picker when there is none", function()
		require("kcrew.ui.chat").open = function() end
		require("kcrew.ui.chat").last_slug = "mate"
		edit("mod.lua")
		send.run("file")
		assert.is_truthy(vim.api.nvim_buf_get_name(0):find("bot/mate/input", 1, true))
	end)

	it("send_file() sends the file, or the selected lines in Visual mode, to the last bot", function()
		require("kcrew.ui.chat").open = function() end
		require("kcrew.ui.chat").last_slug = "mate"
		edit("mod.lua")
		require("kcrew").send_file()
		assert.are.same({ "@mod.lua", "" }, vim.api.nvim_buf_get_lines(0, 0, -1, false))
		vim.cmd("silent! %bwipeout!")
		edit("mod.lua")
		vim.cmd("normal! Vj")
		require("kcrew").send_file()
		assert.is_truthy(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("mod.lua:1-2", 1, true))
	end)

	it("goes to the window that already shows the bot, in any tab, instead of a new split", function()
		local chat = require("kcrew.ui.chat")
		local opened = 0
		chat.open = function()
			opened = opened + 1
		end
		local chat_buf = vim.api.nvim_create_buf(false, true)
		chat.identity = function(buf)
			return buf == chat_buf and { kind = "bot", key = "mate" } or nil
		end
		vim.api.nvim_win_set_buf(0, chat_buf)
		local chat_win = vim.api.nvim_get_current_win()
		chat.window_for = function()
			return chat_win
		end
		local chat_tab = vim.api.nvim_get_current_tabpage()
		vim.cmd.tabnew()
		edit("mod.lua")
		send.run("file", "mate")
		assert.are.equal(0, opened)
		assert.are.equal(chat_tab, vim.api.nvim_get_current_tabpage())
		assert.is_truthy(vim.api.nvim_buf_get_name(0):find("bot/mate/input", 1, true))
		vim.cmd("silent! tabonly")
	end)

	it("send_file() refuses a denied file", function()
		require("kcrew.ui.chat").last_slug = "mate"
		edit(".env")
		require("kcrew").send_file()
		assert.is_truthy(notified[1].message:find("send.deny", 1, true))
	end)

	it("runs from the :Kcrew command with a range, and defaults to the file without one", function()
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		require("kcrew.ui.chat").open = function() end
		edit("mod.lua")
		vim.cmd("2,3Kcrew send selection mate")
		assert.is_truthy(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("mod.lua:2-3", 1, true))
		vim.cmd("silent! %bwipeout!")
		edit("mod.lua")
		vim.cmd("Kcrew send mate")
		assert.is_truthy(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("@mod.lua", 1, true))
	end)

	it("completes @ with the project files, never the denied ones", function()
		local input = require("kcrew.ui.input")
		vim.fn.system({ "git", "init", "-q", root })
		vim.fn.writefile({ "x" }, root .. "/notes.md")
		require("kcrew.ui.files").reset()
		require("kcrew.ui.files").load()
		support.wait(require("kcrew.ui.files").ready)
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "look at @no" })
		vim.api.nvim_win_set_cursor(0, { 1, 11 })
		assert.are.equal(8, input.complete(1, ""))
		local found = input.complete(0, "@no")
		assert.is_true(vim.tbl_contains(
			vim.tbl_map(function(item)
				return item.word
			end, found),
			"@notes.md "
		))
		for _, item in ipairs(input.complete(0, "@")) do
			assert.is_nil(item.word:find(".env", 1, true))
		end
	end)
end)
