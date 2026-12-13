local helpers = require("tests.helpers")
local support = require("tests.support")

local SLOT = "member-mate.memory-member-mate-00000000000000000000000000000065"

describe("kcrew.api.dashboard", function()
	local api, client, requests, reply

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		api = require("kcrew.api.dashboard")
		client = require("kcrew.gateway.client")
		requests, reply = {}, {}
		client.request = function(opts, cb)
			table.insert(requests, opts)
			cb(reply.response, reply.err)
		end
	end)

	it("reads the work board: items, what waits for the person, links and events", function()
		local board = api.decode_board(support.json_fixture("crew_board.json"))
		assert.are.equal("Ship the example release", board.goal)
		assert.are.equal(2, #board.items)
		local first = board.items[1]
		assert.are.same({ "it_synthetic_1", "open", "question", 12 }, { first.id, first.state, first.status, first.pr })
		assert.is_true(first.awaits_person)
		assert.are.equal("https://example.com/pr/12", first.pr_url)
		assert.are.equal("Merge or wait?", first.ask)
		assert.are.same(
			{ "log", "note", "report" },
			vim.tbl_map(function(link)
				return link.name
			end, first.artifacts)
		)
		assert.are.equal(1796979600, first.events[1].ts)
		assert.is_true(board.items[2].terminal)
		assert.is_false(board.items[2].awaits_person)
	end)

	it("answers an error, never an exception, for a payload of the wrong shape", function()
		local value, err = api.decode_board("nope")
		assert.is_nil(value)
		assert.are.equal("E_PROTOCOL", err.code)
	end)

	it("only reads, with the key of the chat encoded", function()
		reply.response = { status = 200, json = support.json_fixture("crew_board.json"), headers = {} }
		local board
		api.board(SLOT, function(value)
			board = value
		end)
		assert.are.same({ "GET", "cookie" }, { requests[1].method, requests[1].auth })
		assert.are.equal("/api/crew-board?conductor=" .. SLOT, requests[1].path)
		assert.are.equal(2, #board.items)
	end)

	it("reads a chat without ledger (404) as nothing, and says what any other refusal was", function()
		reply.response = { status = 404, json = { code = "no_ledger" }, headers = {} }
		local called, board, err = false, "unset", "unset"
		api.board("chat 1", function(b, e)
			called, board, err = true, b, e
		end)
		assert.is_true(called)
		assert.is_nil(board)
		assert.is_nil(err)
		assert.are.equal("/api/crew-board?conductor=chat%201", requests[1].path)
		reply.response = { status = 403, json = { code = "owner_only" }, headers = {} }
		api.board("x", function(_, e)
			err = e
		end)
		assert.is_truthy(err.message:find("HTTP 403 (owner_only)", 1, true))
	end)

	it("decodes the key results and the reports of the goals", function()
		local inspect = require("kcrew.api.inspect")
		local goals = inspect.decode_goals(support.json_fixture("member_goals_krs.json"))
		local result = inspect.decode_key_result(goals.key_results[1])
		assert.are.same({ "Open bugs", "10", "4" }, { result.text, result.target, result.current })
		assert.is_nil(inspect.decode_key_result("x"))
		local report = inspect.decode_report(goals.reports[1])
		assert.are.same({ "weekly", "weekly-report", "Week 50" }, { report.kind, report.slug, report.title })
		assert.is_nil(inspect.decode_report({ slug = "" }))
	end)
end)

describe("kcrew.ui.dashboard", function()
	local ui, core, inspect_api, board_api, bots, chats, cards, bus, reads, boards, notified, restore, board_reply

	local function bot(state)
		return { slug = "mate", name = "mate", display = "Mate", slot_key = SLOT, state = state or "idle" }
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

	local function data(board)
		return {
			goals = inspect_api.decode_goals(support.json_fixture("member_goals_krs.json")),
			board = board,
			activity = { { ts = 1796981000, via = "chat", project = "" } },
			loaded_at = 1796981415,
		}
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		require("kcrew.config").reset()
		ui = require("kcrew.ui.dashboard")
		core = require("kcrew.core.dashboard")
		inspect_api = require("kcrew.api.inspect")
		board_api = require("kcrew.api.dashboard")
		bots = require("kcrew.core.bots")
		chats = require("kcrew.core.chats")
		cards = require("kcrew.core.cards")
		bus = require("kcrew.core.bus")
		chats.reset()
		cards.reset()
		reads, boards = {}, 0
		board_reply = board_api.decode_board(support.json_fixture("crew_board.json"))
		bots.list = function()
			return { bot() }
		end
		require("kcrew.core.connection").ensure = function(cb)
			cb(true)
		end
		inspect_api.read = function(kind, _, cb)
			table.insert(reads, kind)
			if kind == "goals" then
				return cb(inspect_api.decode_goals(support.json_fixture("member_goals_krs.json")), nil)
			end
			cb(inspect_api.decode_activity(support.json_fixture("member_activity.json")), nil)
		end
		board_api.board = function(_, cb)
			boards = boards + 1
			cb(board_reply, nil)
		end
		notified, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		restore()
		vim.cmd("silent! %bwipeout!")
	end)

	describe("progress bar", function()
		it("draws a bar when the reading and the target are numbers", function()
			assert.are.equal("[####------] 40%", ui.bar("4", "10"))
			assert.are.equal("[########--] 75%", ui.bar("60%", "80%"))
			assert.are.equal("[##########] 100%", ui.bar("1,200", "1000"))
			assert.are.equal("[----------] 0%", ui.bar("-3", "10"))
		end)

		it("draws nothing for a reading or a target that is not a number, or a target of zero", function()
			assert.is_nil(ui.bar("fine", "good"))
			assert.is_nil(ui.bar("", "10"))
			assert.is_nil(ui.bar("5", "0"))
		end)
	end)

	describe("page", function()
		local waiting = { cards = {} }

		it("starts with what waits for the person and says when nothing does", function()
			local view = ui.build({ bot = bot(), data = data(nil), waiting = waiting })
			assert.are.equal("# Dashboard · Mate", view.lines[1])
			assert.is_true(line_of(view, "Waiting on you") < line_of(view, "Nothing waits for you."))
			assert.is_true(line_of(view, "Nothing waits for you.") < line_of(view, "Workstreams"))
		end)

		it(
			"lists the tool call, the question, the cards and the items that need the person, each opening the chat",
			function()
				local view = ui.build({
					bot = bot(),
					data = data(board_reply),
					waiting = {
						approval = { tool = "git push", input = "{}", kind = "x", request_id = "1", request_mid = "", origin = "" },
						question = {
							ask_id = "q",
							questions = { { question = "Which branch?", header = "", options = {}, multi = false } },
						},
						cards = { { id = "c1", title = "Add a goal", risk = "high", status = "pending", changes = {} } },
					},
				})
				for _, needle in ipairs({
					"Approval · git push",
					"Question · Which branch?",
					"Card · Add a goal · high risk",
					"Needs you · Fix the parser: Merge or wait?",
				}) do
					assert.are.same({ kind = "chat" }, view.actions[line_of(view, needle)], needle)
				end
			end
		)

		it("shows the goals, and the key results with a bar only when it is a number", function()
			local view = ui.build({ bot = bot(), data = data(nil), waiting = waiting })
			assert.is_truthy(view.lines[line_of(view, "Keep the example project")])
			assert.is_truthy(view.lines[line_of(view, "1.50 credits")])
			assert.is_truthy(view.lines[line_of(view, "Open bugs: 4 / 10  [####------] 40%")])
			assert.is_truthy(view.lines[line_of(view, "Coverage: 60% / 80%  [########--] 75%")])
			local mood = view.lines[line_of(view, "Mood: fine / good")]
			assert.is_nil(mood:find("%[#", 1))
		end)

		it("shows the work items of the ledger with their state, and says when the chat keeps none", function()
			local view = ui.build({ bot = bot(), data = data(board_reply), waiting = waiting })
			assert.is_truthy(view.lines[line_of(view, "Fix the parser  needs you")])
			assert.is_truthy(view.lines[line_of(view, "Write the docs  accepted")])
			assert.is_truthy(view.lines[line_of(view, "Ship the example release")])
			local empty = ui.build({ bot = bot(), data = data(nil), waiting = waiting })
			assert.is_truthy(empty.lines[line_of(empty, "This chat keeps no work ledger.")])
			local broken = data(nil)
			broken.board_error = "the work board answered HTTP 500"
			local failed = ui.build({ bot = bot(), data = broken, waiting = waiting })
			assert.is_truthy(failed.lines[line_of(failed, "Unable to read the work board")])
		end)

		it("collects the links and what each opens", function()
			local own = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")
			local board = vim.deepcopy(board_reply)
			board.items[1].artifacts = {
				{ name = "log", value = "https://example.com/ci/1" },
				{ name = "file", value = own },
				{ name = "lost", value = "no/such/file.md" },
			}
			require("kcrew.core.artifacts").all()[1] = nil
			local view = ui.build({ bot = bot(), data = data(board), waiting = waiting })
			assert.are.same({ kind = "url", url = "https://example.com/pr/12" }, view.actions[line_of(view, "PR #12")])
			assert.are.same({ kind = "url", url = "https://example.com/ci/1" }, view.actions[line_of(view, "log: https")])
			assert.are.same({ kind = "file", path = own }, view.actions[line_of(view, "file: ")])
			assert.is_nil(table.concat(view.lines, "\n"):find("lost:", 1, true))
			assert.are.same(
				{ kind = "artifact", slug = "weekly-report" },
				view.actions[line_of(view, "weekly report: Week 50")]
			)
		end)

		it("never offers a file that send.deny names", function()
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir, "p")
			local secret = dir .. "/.env"
			vim.fn.writefile({ "x" }, secret)
			local board = vim.deepcopy(board_reply)
			board.items[1].artifacts = { { name = "env", value = secret } }
			local view = ui.build({ bot = bot(), data = data(board), waiting = waiting })
			assert.is_nil(table.concat(view.lines, "\n"):find("env:", 1, true))
			vim.fn.delete(dir, "rf")
		end)

		it("says why it has nothing yet", function()
			local view = ui.build({ bot = bot(), waiting = waiting, message = "Unable to read this: down" })
			assert.is_truthy(view.lines[3]:find("Unable to read this: down", 1, true))
			assert.are.equal("Nothing waits for you.", view.lines[#view.lines])
		end)
	end)

	describe("core", function()
		it("keeps the pending cards of the chat of the bot, and nothing else", function()
			local function card(id, slot, status)
				return {
					id = id,
					slot_key = slot,
					status = status,
					title = id,
					risk = "",
					reason = "",
					changes = {},
					kind = "k",
					revision = 1,
				}
			end
			cards.all().a = card("a", SLOT, "pending")
			cards.all().b = card("b", SLOT, "applied")
			cards.all().c = card("c", "other-slot", "pending")
			local waiting = core.waiting(bot())
			assert.are.same(
				{ "a" },
				vim.tbl_map(function(item)
					return item.id
				end, waiting.cards)
			)
		end)

		it("reads the goals, the activity and the board in one go", function()
			local loaded
			core.load(bot(), function(value)
				loaded = value
			end)
			assert.is_truthy(loaded.goals)
			assert.are.equal(1, #loaded.activity)
			assert.are.equal(2, #loaded.board.items)
			table.sort(reads)
			assert.are.same({ "activity", "goals" }, reads)
		end)

		it("reads no board for a bot that has no chat yet", function()
			local without = vim.tbl_extend("force", bot(), { slot_key = false })
			local loaded
			core.load(without, function(value)
				loaded = value
			end)
			assert.is_truthy(loaded)
			assert.are.equal(0, boards)
		end)

		it("passes on the message when the gateway cannot be reached", function()
			require("kcrew.core.connection").ensure = function(cb)
				cb(false, "the gateway is down")
			end
			local message
			core.load(bot(), function(_, reason)
				message = reason
			end)
			assert.are.equal("the gateway is down", message)
		end)
	end)

	describe("buffer", function()
		---@return integer
		local function open()
			require("kcrew.ui.inspect").open("mate", "dashboard")
			local buf = vim.api.nvim_get_current_buf()
			support.wait(function()
				return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "# Dashboard · Mate" and #reads >= 2
			end)
			return buf
		end

		local function cursor_on(buf, needle)
			for lnum, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
				if line:find(needle, 1, true) then
					return vim.api.nvim_win_set_cursor(0, { lnum, 0 })
				end
			end
			error("no line with " .. needle)
		end

		it("is the dashboard facet: a read-only page named kcrew://bot/<slug>/dashboard", function()
			local buf = open()
			assert.are.equal("kcrew://bot/mate/dashboard", vim.api.nvim_buf_get_name(buf):match("kcrew://%S+"))
			assert.are.equal("nofile", vim.bo[buf].buftype)
			assert.are.equal("markdown", vim.bo[buf].filetype)
			assert.is_false(vim.bo[buf].modifiable)
			assert.is_false(vim.bo[buf].modified)
			assert.is_true(vim.tbl_contains(require("kcrew.ui.inspect").FACETS, "dashboard"))
			assert.are.same({ "mate", "dashboard" }, { require("kcrew.ui.inspect").parse("kcrew://bot/mate/dashboard") })
		end)

		it("opens through the scheme of the plugin too", function()
			vim.cmd("edit kcrew://bot/mate/dashboard")
			local buf = vim.api.nvim_get_current_buf()
			support.wait(function()
				return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "# Dashboard · Mate" and #reads >= 2
			end)
			assert.is_false(vim.bo[buf].modifiable)
		end)

		it("reads again on R, and only then", function()
			local buf = open()
			local before = #reads
			vim.api.nvim_feedkeys("R", "x", false)
			support.wait(function()
				return #reads == before + 2
			end)
			assert.are.equal(2, boards)
		end)

		it("redraws what waits for the person when a card arrives, without a request", function()
			local buf = open()
			local before = { #reads, boards }
			cards.all().n = {
				id = "n",
				slot_key = SLOT,
				status = "pending",
				title = "Add a goal",
				risk = "",
				reason = "",
				changes = {},
				kind = "k",
				revision = 1,
			}
			bus.emit("cards:updated")
			local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
			assert.is_truthy(text:find("Card · Add a goal", 1, true))
			assert.are.same(before, { #reads, boards })
			cards.all().n.status = "applied"
			bus.emit("cards:updated")
			text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
			assert.is_nil(text:find("Card · Add a goal", 1, true))
		end)

		it("reads again when a turn of the bot ends, not for another bot", function()
			open()
			local before = boards
			bus.emit("chat:done", "other")
			assert.are.equal(before, boards)
			bus.emit("chat:done", "mate")
			support.wait(function()
				return boards == before + 1
			end)
		end)

		it("opens the chat from a line that waits for the person", function()
			local buf = open()
			local chatted
			require("kcrew").chat = function(slug)
				chatted = slug
			end
			cursor_on(buf, "Needs you · Fix the parser")
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			assert.are.equal("mate", chatted)
		end)

		it("opens a URL with the system, an artifact with the artifact buffer", function()
			local buf = open()
			local url, artifact
			vim.ui.open = function(target)
				url = target
				return {}
			end
			require("kcrew.ui.artifacts").open = function(slug)
				artifact = slug
			end
			cursor_on(buf, "PR #12")
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			assert.are.equal("https://example.com/pr/12", url)
			cursor_on(buf, "weekly report: Week 50")
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			assert.are.equal("weekly-report", artifact)
		end)

		it("opens the PR of the line in a prs.nvim buffer with gb", function()
			local opened = {}
			package.loaded["prs.hover"] = {
				parse_url = function(url)
					local number = url:match("/pr/(%d+)$")
					return number and "acme/app" or nil, tonumber(number)
				end,
			}
			package.loaded["prs.view"] = {
				open = function(repo, number, opts)
					table.insert(opened, { repo, number, opts.split })
				end,
			}
			local buf = open()
			cursor_on(buf, "PR #12")
			vim.api.nvim_feedkeys("gb", "x", false)
			package.loaded["prs.hover"] = nil
			package.loaded["prs.view"] = nil
			assert.are.same({ { "acme/app", 12, true } }, opened)
		end)

		it("says there is nothing to open on a line without a link", function()
			local buf = open()
			vim.api.nvim_win_set_cursor(0, { 1, 0 })
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			assert.is_truthy(notified[#notified].message:find("Nothing to open", 1, true))
			assert.is_false(vim.bo[buf].modifiable)
		end)

		it("shows a failure instead of the data", function()
			require("kcrew.core.connection").ensure = function(cb)
				cb(false, "the gateway is down")
			end
			require("kcrew.ui.inspect").open("mate", "dashboard")
			local buf = vim.api.nvim_get_current_buf()
			support.wait(function()
				return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):find("the gateway is down", 1, true)
					~= nil
			end)
		end)
	end)

	describe("menus", function()
		it("offers the dashboard in the general menu, the chat menu and the menu of the bot", function()
			local menus = require("kcrew.ui.menus")
			local general = vim.tbl_map(
				function(item)
					return item.label
				end,
				helpers.pickable(menus.launcher_items({
					nav = { cycle = false, bots = 1, muted = false },
					bot = bot(),
					closed = false,
					file = false,
					diagnostics = false,
				}))
			)
			assert.is_true(vim.tbl_contains(general, "Dashboard"))
			assert.is_true(vim.tbl_contains(general, "Artifacts"))
			local labels = vim.tbl_map(function(item)
				return item.label
			end, helpers.pickable(menus.items(bot())))
			assert.is_true(vim.tbl_contains(labels, "Dashboard"))
		end)

		it("completes the dashboard facet of :Kcrew inspect", function()
			assert.is_true(vim.tbl_contains(vim.fn.getcompletion("Kcrew inspect ", "cmdline"), "dashboard"))
		end)
	end)
end)
