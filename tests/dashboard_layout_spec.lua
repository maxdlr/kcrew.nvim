local helpers = require("tests.helpers")
local support = require("tests.support")

local SLOT = "member-mate.memory-member-mate-00000000000000000000000000000065"
local NOW = 1797000000

describe("kcrew.ui.dashboard layout", function()
	local ui, inspect_api, board_api, bots, chats, cards, restore

	local function bot()
		return { slug = "mate", name = "mate", display = "Mate", slot_key = SLOT, state = "idle" }
	end

	---@param id string
	---@param state string
	---@param status string
	---@param minutes integer Age of the last report
	---@param extra table?
	local function item(id, state, status, minutes, extra)
		return vim.tbl_extend("force", {
			id = id,
			title = "Item " .. id,
			state = state,
			status = status,
			summary = "SUMMARY-" .. id,
			artifacts = {},
			awaits_person = false,
			alive = "closed",
			terminal = state ~= "open",
			events = { { ts = NOW - minutes * 60, kind = "report", status = status, text = "step " .. id } },
		}, extra or {})
	end

	local function data(items, goal_text)
		local goals = inspect_api.decode_goals(support.json_fixture("member_goals_krs.json"))
		if goal_text then
			goals.goals[1].text = goal_text
		end
		return {
			goals = goals,
			board = { goal = "Ship it. Then rest.", items = items },
			activity = {},
			loaded_at = NOW,
		}
	end

	local function build(items, extra)
		return ui.build(vim.tbl_extend("force", {
			bot = bot(),
			data = data(items),
			waiting = { cards = {} },
			now = NOW,
			width = 80,
		}, extra or {}))
	end

	---@param view KcrewDashboardView
	---@param needle string
	---@return integer
	local function line_of(view, needle)
		for lnum, line in ipairs(view.lines) do
			if line:find(needle, 1, true) then
				return lnum
			end
		end
		error("no line with " .. needle .. ":\n" .. table.concat(view.lines, "\n"))
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		require("kcrew.config").reset()
		ui = require("kcrew.ui.dashboard")
		inspect_api = require("kcrew.api.inspect")
		board_api = require("kcrew.api.dashboard")
		bots = require("kcrew.core.bots")
		chats = require("kcrew.core.chats")
		cards = require("kcrew.core.cards")
		chats.reset()
		cards.reset()
		bots.list = function()
			return { bot() }
		end
		require("kcrew.core.connection").ensure = function(cb)
			cb(true)
		end
		_, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		restore()
		vim.cmd("silent! %bwipeout!")
	end)

	it("orders the sections: goal, in progress, waiting, workstreams, key results, links", function()
		local view = build({ item("a", "open", "progress", 3), item("b", "accepted", "done", 9) })
		local order = {}
		for _, name in ipairs({ "Goal", "In progress", "Waiting on you", "Workstreams", "Key results", "Links" }) do
			table.insert(order, line_of(view, name))
		end
		local sorted = vim.deepcopy(order)
		table.sort(sorted)
		assert.are.same(sorted, order)
		assert.is_nil(table.concat(view.lines, "\n"):find("\nNext\n", 1, true))
		assert.is_truthy(view.lines[line_of(view, "Waiting on you") + 1]:find("─", 1, true))
	end)

	it("says nothing runs when no worker does", function()
		local view = build({ item("b", "accepted", "done", 9) })
		assert.is_truthy(line_of(view, "Nothing is running."))
		assert.is_truthy(line_of(view, "Nothing waits for you."))
	end)

	it("shows a running worker with its current step and elapsed time", function()
		local view = build({ item("a", "open", "progress", 3) })
		local line = view.lines[line_of(view, "in progress · step a")]
		assert.is_truthy(line:find("3m 00s", 1, true))
	end)

	it("wraps the goal to the width instead of cutting it", function()
		local text = string.rep("word ", 60) .. "THE-END ~/Documents/perso/"
		local view = ui.build({
			bot = bot(),
			data = data({}, text),
			waiting = { cards = {} },
			now = NOW,
			width = 40,
		})
		local joined = table.concat(view.lines, " ")
		assert.is_truthy(joined:find("THE-END ~/Documents/perso/", 1, true))
		assert.is_nil(joined:find("…", 1, true))
		for _, line in ipairs(view.lines) do
			if line:find("word", 1, true) then
				assert.is_true(vim.fn.strdisplaywidth(line) <= 40)
			end
		end
	end)

	it("draws the workstream bar from the delivered items and shows only the 5 newest", function()
		local items = {}
		for index = 1, 10 do
			local state = index <= 7 and "abandoned" or (index == 8 and "accepted" or "open")
			local status = index <= 8 and "done" or "progress"
			table.insert(items, item(tostring(index), state, status, index))
		end
		local view = build(items)
		assert.is_truthy(line_of(view, "Ship it."))
		assert.is_truthy(line_of(view, "[########--] 8/10 closed"))
		local recent = vim
			.iter(view.lines)
			:filter(function(line)
				return line:find("ago", 1, true) ~= nil
			end)
			:totable()
		assert.are.equal(5, #recent)
		assert.is_truthy(recent[1]:find("Item 1 ", 1, true))
		assert.is_truthy(recent[1]:find("1 min ago", 1, true))
		assert.is_truthy(line_of(view, "+ 5 older"))
	end)

	it("lists the older items on <CR> of the older line", function()
		local items = {}
		for index = 1, 8 do
			table.insert(items, item(tostring(index), "accepted", "done", index))
		end
		local view = build(items)
		assert.are.same({ kind = "older" }, view.actions[line_of(view, "+ 3 older")])
		local full = build(items, { expanded = true })
		assert.is_truthy(line_of(full, "Item 8 "))
		assert.is_nil(table.concat(full.lines, "\n"):find("older", 1, true))
	end)

	it("reads an abandoned item with a done report as delivered, in green, not red", function()
		local view = build({
			item("a", "abandoned", "done", 1),
			item("b", "abandoned", "progress", 2),
			item("c", "rejected", "done", 3),
			item("d", "open", "blocked", 4),
			item("e", "open", "question", 5),
		})
		local function word_group(needle, word)
			local lnum = line_of(view, needle)
			assert.is_truthy(view.lines[lnum]:find(word, 1, true), view.lines[lnum])
			for _, mark in ipairs(view.marks) do
				if mark.lnum == lnum and mark.col and mark.col > 0 then
					return mark.group
				end
			end
		end
		assert.are.equal("KcrewStateDone", word_group("Item a", "delivered"))
		assert.are.equal("KcrewStateDropped", word_group("Item b", "dropped"))
		assert.are.equal("KcrewStateRejected", word_group("Item c", "rejected"))
		assert.are.equal("KcrewStateBlocked", word_group("Item d", "blocked"))
		assert.are.equal("KcrewStateBlocked", word_group("Item e", "needs you"))
		assert.is_nil(table.concat(view.lines, "\n"):find("abandoned", 1, true))
		assert.is_nil(table.concat(view.lines, "\n"):find("SUMMARY-", 1, true))
	end)

	it("keeps URLs and files of the working directory, drops notes and scratch paths", function()
		local own = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")
		local scratch = vim.fn.tempname()
		vim.fn.writefile({ "x" }, scratch)
		local first = item("a", "accepted", "done", 1, {
			pr = 7,
			pr_url = "https://example.com/pr/7",
			artifacts = {
				{ name = "doc", value = "https://example.com/doc" },
				{ name = "file", value = own },
				{ name = "again", value = own },
				{ name = "shims", value = "shims: 0" },
				{ name = "test", value = "make test: 853 pass, 0 fail" },
				{ name = "tmp", value = scratch },
				{ name = "env", value = "$KIROCREW_SCRATCH/out.log" },
				{ name = "gone", value = "no/such/file.md" },
			},
		})
		local view = build({ first })
		local text = table.concat(view.lines, "\n")
		assert.are.same({ kind = "url", url = "https://example.com/pr/7" }, view.actions[line_of(view, "PR #7")])
		assert.are.same({ kind = "url", url = "https://example.com/doc" }, view.actions[line_of(view, "doc: https")])
		assert.are.same({ kind = "file", path = own }, view.actions[line_of(view, "file: ")])
		for _, dropped in ipairs({ "again:", "shims", "make test", scratch, "KIROCREW_SCRATCH", "no/such" }) do
			assert.is_nil(text:find(dropped, 1, true), dropped)
		end
		vim.fn.delete(scratch)
	end)

	it("caps the links at 15 and says how many more", function()
		local links = {}
		for index = 1, 18 do -- plus the report of the goals: 19 links
			table.insert(links, { name = "l" .. index, value = "https://example.com/" .. index })
		end
		local view = build({ item("a", "accepted", "done", 1, { artifacts = links }) })
		assert.is_truthy(line_of(view, "l15: https"))
		assert.is_nil(table.concat(view.lines, "\n"):find("l16: https", 1, true))
		assert.is_truthy(line_of(view, "+ 4 more"))
	end)

	it("opens the detail float with the summary on <CR> of an item", function()
		local board = board_api.decode_board(support.json_fixture("crew_board.json"))
		board.items[2].summary = "Docs are written"
		require("kcrew.api.inspect").read = function(kind, _, cb)
			if kind == "goals" then
				return cb(inspect_api.decode_goals(support.json_fixture("member_goals_krs.json")), nil)
			end
			cb({}, nil)
		end
		board_api.board = function(_, cb)
			cb(board, nil)
		end
		require("kcrew.ui.inspect").open("mate", "dashboard")
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):find("Write the docs", 1, true)
		end)
		for lnum, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
			if line:find("Write the docs", 1, true) then
				vim.api.nvim_win_set_cursor(0, { lnum, 0 })
				break
			end
		end
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		local float = vim.api.nvim_get_current_win()
		assert.are.equal("editor", vim.api.nvim_win_get_config(float).relative)
		local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(float), 0, -1, false), "\n")
		assert.is_truthy(text:find("Docs are written", 1, true))
		assert.is_truthy(text:find("State: accepted", 1, true))
	end)
end)
