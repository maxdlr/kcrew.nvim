local helpers = require("tests.helpers")
local support = require("tests.support")

---@param fields table
---@return KcrewMessage
local function message(fields)
	return vim.tbl_extend(
		"force",
		{ id = tostring(math.random()), role = "assistant", raw_role = "assistant", text = "" },
		fields
	)
end

describe("kcrew.ui.options", function()
	local options

	before_each(function()
		helpers.unload({ "kcrew" })
		options = require("kcrew.ui.options")
	end)

	it("reads the marker of the last line and keeps the body", function()
		local parsed = options.parse("Pick one.\n\n[OPTIONS: Merge it | Show the diff | Skip]\n\n")
		assert.are.same({ "Merge it", "Show the diff", "Skip" }, parsed.labels)
		assert.are.equal("Pick one.\n", parsed.body)
	end)

	it("ignores what follows the closing bracket", function()
		local parsed = options.parse("Q?\n[OPTIONS: A | B] and some stray text")
		assert.are.same({ "A", "B" }, parsed.labels)
		assert.are.equal("Q?", parsed.body)
	end)

	it("splits on commas only when there is no pipe", function()
		assert.are.same({ "yes", "no" }, options.parse("[OPTIONS: yes, no]").labels)
		assert.are.same({ "yes, sure", "no" }, options.parse("[OPTIONS: yes, sure | no]").labels)
	end)

	it("refuses a marker that is not the last line, is not exact or has no label", function()
		assert.is_nil(options.parse("[OPTIONS: A | B]\nmore"))
		assert.is_nil(options.parse("text [OPTIONS: A | B]"))
		assert.is_nil(options.parse("[options: A | B]"))
		assert.is_nil(options.parse("[OPTIONS: A | B"))
		assert.is_nil(options.parse("[OPTIONS: | ]"))
		assert.is_nil(options.parse("plain"))
	end)

	it("wraps the pills to the width without splitting one", function()
		local lines = options.pills({ "Alpha", "Beta", "Gamma delta" }, 24)
		assert.are.same({ "  ( Alpha )  ( Beta )", "  ( Gamma delta )" }, lines)
	end)
end)

describe("kcrew.ui.render options", function()
	local render

	before_each(function()
		helpers.unload({ "kcrew" })
		render = require("kcrew.ui.render")
	end)

	it("hides the marker line and draws pills on a line of their own", function()
		local out = render.build({ message({ id = "a", text = "Which?\n[OPTIONS: One | Two]" }) }, { bot_name = "Mate" })
		assert.are.same({ "Which?", "  ( One )  ( Two )" }, { out.lines[2], out.lines[3] })
		assert.are.equal(3, #out.lines)
		assert.are.same({ "a", 3, 3 }, { out.options[1].id, out.options[1].first, out.options[1].last })
		assert.are.equal(3, out.index[1].last)
	end)

	it("activates only the options of the last answer and dims the older ones", function()
		local out = render.build({
			message({ id = "a", text = "1\n[OPTIONS: X | Y]" }),
			message({ id = "u", role = "user", raw_role = "user", text = "hm" }),
			message({ id = "b", text = "2\n[OPTIONS: Z]" }),
		}, { bot_name = "Mate" })
		assert.is_false(out.options[1].active)
		assert.is_true(out.options[2].active)
		local groups = {}
		for _, mark in ipairs(out.marks) do
			if mark.group:find("^KcrewOption") then
				table.insert(groups, mark.group)
			end
		end
		assert.are.same({ "KcrewOptionOld", "KcrewOption" }, groups)
	end)

	it("does not read the marker of an answer that is still being written", function()
		local out = render.build(
			{ message({ id = "a", streaming = true, text = "x\n[OPTIONS: A]" }) },
			{ bot_name = "Mate" }
		)
		assert.are.equal(0, #out.options)
		assert.are.equal("[OPTIONS: A]", out.lines[3])
	end)

	it("wraps to the width given", function()
		local out = render.build(
			{ message({ text = "Hi\n[OPTIONS: Alpha | Beta | Gamma]" }) },
			{ bot_name = "Mate", width = 20 }
		)
		assert.are.same({ "  ( Alpha )", "  ( Beta )", "  ( Gamma )" }, { out.lines[3], out.lines[4], out.lines[5] })
	end)
end)

describe("kcrew.ui.chat options", function()
	local ui, chat_api, connection, bots, picked, menu

	---@param texts string[]
	---@return table
	local function page(texts)
		local messages = {}
		for position, text in ipairs(texts) do
			table.insert(messages, {
				id = "m" .. position,
				role = position % 2 == 1 and "user" or "assistant",
				raw_role = position % 2 == 1 and "user" or "assistant",
				text = text,
			})
		end
		return {
			messages = messages,
			skipped = 0,
			total = #messages,
			has_more = false,
			next_before = 0,
			running = false,
			etag = '"e1"',
		}
	end

	---@param texts string[]
	---@return integer
	local function open(texts)
		chat_api.history = function(_, _, cb)
			cb(page(texts), nil, false)
		end
		ui.open("mate")
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= "Loading…"
		end)
		return buf
	end

	---@param pattern string
	local function cursor_on(pattern)
		for lnum, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
			if line:find(pattern, 1, true) then
				return vim.api.nvim_win_set_cursor(0, { lnum, 0 })
			end
		end
		error("no line with " .. pattern)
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
		picked, menu = nil, nil
		require("kcrew.ui.input").open = function(slug, opts)
			picked = { slug = slug, draft = opts and opts.draft }
		end
		package.loaded["honcho"] = {
			menu = function(title, items)
				menu = { title = title, items = items }
			end,
		}
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		package.loaded["honcho"] = nil
		vim.cmd("silent! %bwipeout!")
	end)

	it("opens the options on <CR> over the pills and puts the choice in the box, sending nothing", function()
		open({ "go", "Which?\n[OPTIONS: One | Two]" })
		cursor_on("( One )")
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		assert.are.equal("Reply with…", menu.title)
		assert.are.same(
			{ "One", "Two" },
			vim.tbl_map(function(item)
				return item.label
			end, menu.items)
		)
		menu.items[2].action()
		assert.are.same({ slug = "mate", draft = "Two" }, picked)
	end)

	it("says the options are old once a newer answer came", function()
		open({ "go", "First\n[OPTIONS: One | Two]", "again", "Second" })
		cursor_on("( One )")
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		assert.are.equal("Old options", menu.title)
		assert.is_false(menu.items[1].action)
		assert.is_truthy(menu.items[1].label:find("old", 1, true))
	end)

	it("offers the options in the message menu from any line of the answer", function()
		open({ "go", "Which?\n[OPTIONS: One | Two]" })
		cursor_on("Which?")
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		local labels = vim.tbl_map(function(item)
			return item.label
		end, helpers.pickable(menu.items))
		assert.is_true(vim.tbl_contains(labels, "Reply with an option"))
	end)
end)

describe("kcrew.ui.chat card menu", function()
	local ui, chat_api, connection, bots, cards, menu, opened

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
		cards = require("kcrew.core.cards")
		cards.reset()
		require("kcrew.core.chats").reset()
		ui.reset()
		connection.state = function()
			return "online"
		end
		bots.list = function()
			return { { slug = "mate", name = "mate", display = "Mate", slot_key = "slot-mate", state = "idle" } }
		end
		bots.open_in_app = function()
			opened = true
		end
		require("kcrew.core.chats").open_in_app = function(_, cb)
			opened = true
			cb(true)
		end
		opened = false
		package.loaded["honcho"] = {
			menu = function(title, items)
				menu = { title = title, items = items }
			end,
		}
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		package.loaded["honcho"] = nil
		vim.cmd("silent! %bwipeout!")
	end)

	it("shows the card with its risk and rows and offers the app, never an apply call", function()
		local card =
			require("kcrew.api.cards").decode_pending(support.json_fixture("cards_pending.json"))["card_synthetic_0002"]
		assert.are.equal("pending", card.status)
		cards.all()[card.id] = card
		chat_api.history = function(_, _, cb)
			cb({
				messages = {
					{
						id = "c1",
						role = "card",
						raw_role = "card",
						text = card.title,
						card = { id = card.id, title = card.title, status = "pending", risk = "normal", summary = "" },
					},
				},
				skipped = 0,
				total = 1,
				has_more = false,
				next_before = 0,
				running = false,
				etag = '"e1"',
			}, nil, false)
		end
		ui.open("mate")
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] ~= "Loading…"
		end)
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		local apply
		for _, item in ipairs(menu.items) do
			if item.label == "Apply the card" then
				apply = item
			end
		end
		assert.is_truthy(apply)
		apply.action()
		assert.are.equal("Apply a card?", menu.title)
		local labels = vim.tbl_map(function(item)
			return item.label
		end, menu.items)
		assert.is_truthy(labels[1]:find(card.title, 1, true))
		assert.is_truthy(labels[2]:find("Risk:", 1, true))
		assert.is_true(vim.tbl_contains(labels, "Open in the app to apply"))
		local here
		for _, item in ipairs(menu.items) do
			if item.label == "Apply here" then
				here = item
			end
		end
		assert.is_truthy(here.disabled)
		for _, item in ipairs(menu.items) do
			if item.label == "Open in the app to apply" then
				item.action()
			end
		end
		assert.is_true(opened)
	end)
end)
