local helpers = require("tests.helpers")
local support = require("tests.support")

local NOW = 1797174000

describe("kcrew.ui.dashboard page fields", function()
	local ui, api, core, restore

	local function bot()
		return { slug = "case", name = "Case", display = "Case", state = "idle" }
	end

	---@param fixture string
	---@return KcrewPage
	local function page_of(fixture)
		local page = api.decode_page(support.json_fixture(fixture))
		assert.is_not_nil(page)
		return page
	end

	---@param island table
	---@param manifest table?
	---@return KcrewPage
	local function inline_page(island, manifest)
		local html = '<html><script type="application/json" id="kirocrew-dashboard-data">'
			.. vim.json.encode(island)
			.. "</script></html>"
		return api.decode_page({ state = "live", rendered_html = html, manifest = manifest })
	end

	---@param page KcrewPage?
	---@param extra table?
	---@return KcrewDashboardView
	local function build(page, extra)
		return ui.build({
			bot = bot(),
			data = vim.tbl_extend("force", {
				goals = { goals = { { number = 1, text = "Review pull requests" } }, key_results = {}, reports = {} },
				activity = {},
				loaded_at = NOW,
				page = page,
			}, extra or {}),
			waiting = { cards = {} },
			now = NOW,
			width = 100,
		})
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
		api = require("kcrew.api.dashboard")
		core = require("kcrew.core.dashboard")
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

	describe("the data island", function()
		it("is read from the page as the gateway sends it, with the labels of the model", function()
			local page = page_of("member_dashboard_page_prs.json")
			assert.are.same({ "my_prs", "review_requests", "snapshot" }, page.order)
			assert.are.equal(12, #page.fields.my_prs)
			assert.are.equal("My pull requests", page.labels.my_prs)
			assert.is_true(page.agentic.my_prs)
			assert.are.equal(1797167179, page.written.my_prs)
		end)

		it("is read from an escaped srcdoc too", function()
			local html = support.read_fixture("member_dashboard_srcdoc.html")
			assert.is_truthy(html:find("&quot;", 1, true))
			local page = api.decode_page({ state = "live", rendered_html = html })
			assert.are.equal(12, #page.fields.my_prs)
			assert.are.equal("example CLI, read-only", page.fields.snapshot.source)
		end)

		it("is nothing for a bot without page of its own, and an error for a broken island", function()
			assert.is_nil(api.decode_page(support.json_fixture("member_dashboard_page_empty.json")))
			local page, err = api.decode_page({
				state = "live",
				rendered_html = '<script id="kirocrew-dashboard-data">{nope</script>',
			})
			assert.is_nil(page)
			assert.are.equal("E_PROTOCOL", err.code)
		end)

		it("is read with the same owner-only route as the Dashboard tab, and only read", function()
			local requests = {}
			require("kcrew.gateway.client").request = function(opts, cb)
				table.insert(requests, opts)
				cb({ status = 404, json = {}, headers = {} }, nil)
			end
			local called, page = false, "unset"
			api.page(bot(), function(value)
				called, page = true, value
			end)
			assert.are.same({ "GET", "cookie" }, { requests[1].method, requests[1].auth })
			assert.are.equal("/api/members/case/dashboard?member=Case", requests[1].path)
			assert.is_true(called)
			assert.is_nil(page)
		end)
	end)

	describe("loading", function()
		it("shows a loading line, delivers the rest first and the page after, once each", function()
			local late
			api.page = function(_, cb)
				late = cb
			end
			require("kcrew.api.inspect").read = function(_, _, cb)
				cb({ goals = {}, key_results = {}, reports = {} }, nil)
			end
			api.board = function(_, cb)
				cb(nil, nil)
			end
			local seen = {}
			core.load({ slug = "case", name = "Case", slot_key = "k" }, function(data)
				table.insert(seen, data)
			end)
			assert.are.equal(1, #seen)
			assert.is_true(seen[1].page_loading)
			local view = build(nil, { page_loading = true })
			assert.is_truthy(line_of(view, "Loading the page…"))
			late(page_of("member_dashboard_page_prs.json"), nil)
			assert.are.equal(2, #seen)
			assert.is_nil(seen[2].page_loading)
			assert.is_not_nil(seen[2].page)
		end)

		it("says why the page could not be read", function()
			local view = build(nil, { page_error = "the page answered HTTP 403 (owner_only)" })
			assert.is_truthy(line_of(view, "Unable to read the page: the page answered HTTP 403"))
		end)
	end)

	describe("generic rendering", function()
		it("shows scalars, objects, short lists, empty and missing fields", function()
			local page = inline_page({
				fields = {
					status_text = "All quiet",
					owner = { at = "2026-12-13T14:00:00Z", where = "here", nested = { 1, 2 } },
					names = { "a", "b" },
					nothing = {},
				},
				agentic = { "status_text" },
				missing = { "gone" },
				written_at = { status_text = "2026-12-13T12:00:00+00:00" },
			}, { types = { status_text = { label = "Mood" } } })
			local view = build(page)
			assert.is_truthy(line_of(view, "Mood: All quiet · written 3 h ago"))
			assert.is_truthy(line_of(view, "Owner"))
			assert.is_truthy(line_of(view, "  at: 1 h ago"))
			assert.is_truthy(line_of(view, "  where: here"))
			assert.is_truthy(line_of(view, "Names: a, b"))
			assert.is_truthy(line_of(view, "Nothing: none"))
			assert.is_truthy(line_of(view, "Gone: not current"))
		end)

		it("puts the page right after the goal, and keeps the other sections below", function()
			local view = build(page_of("member_dashboard_page_prs.json"))
			local order = {}
			for _, name in ipairs({ "Goal", "Page", "In progress", "Waiting on you", "Workstreams", "Links" }) do
				table.insert(order, line_of(view, name))
			end
			local sorted = vim.deepcopy(order)
			table.sort(sorted)
			assert.are.same(sorted, order)
		end)

		it("puts the page first when the bot has no goal", function()
			local view =
				build(page_of("member_dashboard_page_prs.json"), { goals = { goals = {}, key_results = {}, reports = {} } })
			assert.is_true(line_of(view, "Page") < line_of(view, "Goal"))
		end)

		it("shows no Page section for a bot without page fields", function()
			local view = build(nil)
			assert.is_nil(table.concat(view.lines, "\n"):find("## .- Page"))
			assert.is_nil(table.concat(view.lines, "\n"):find("Loading the page", 1, true))
		end)
	end)

	describe("a page of pull requests", function()
		local view

		before_each(function()
			view = build(page_of("member_dashboard_page_prs.json"))
		end)

		it("groups the rows, with title, id, tags and age", function()
			assert.is_truthy(line_of(view, "My pull requests (12)"))
			assert.is_true(line_of(view, "  Ready") < line_of(view, "  Waiting"))
			local line = view.lines[line_of(view, "Example change 1")]
			assert.is_truthy(line:find("example-api#101 Example change 1", 1, true))
			assert.is_truthy(line:find("[approved] [passing] [clean] [S]", 1, true))
			assert.is_truthy(line:find("2 h ago", 1, true))
			assert.is_truthy(view.lines[line_of(view, "Example change 3")]:find("[draft]", 1, true))
		end)

		it("shows the failing list as an extra line of its row", function()
			local lnum = line_of(view, "Example change 5")
			assert.is_truthy(view.lines[lnum + 1]:find("failing: unit", 1, true))
			assert.are.equal(view.actions[lnum], view.actions[lnum + 1])
		end)

		it("collapses after 10 rows and names the rest", function()
			assert.is_nil(table.concat(view.lines, "\n"):find("Example change 10", 1, true))
			assert.are.equal("rows", view.actions[line_of(view, "+ 2 more")].kind)
		end)

		it("shows an object field as indented lines and an empty array as none", function()
			assert.is_truthy(line_of(view, "Snapshot"))
			assert.is_truthy(line_of(view, "  at: 2 h ago"))
			assert.is_truthy(line_of(view, "  source: example CLI, read-only"))
			local empty = build(inline_page({ fields = { my_prs = {} }, agentic = {}, missing = {} }))
			assert.is_truthy(line_of(empty, "My prs: none"))
		end)

		it("marks agentic fields with their write age", function()
			assert.is_truthy(line_of(view, "My pull requests (12) · written 1 h ago"))
		end)
	end)

	describe("a page of feature flags", function()
		local view

		before_each(function()
			view = build(page_of("member_dashboard_page_flags.json"))
		end)

		it("shows each flag with title, id, on/off, env, rollout bar and age", function()
			local on = view.lines[line_of(view, "New checkout")]
			assert.is_truthy(on:find("new-checkout New checkout", 1, true))
			assert.is_truthy(on:find("[on] [prod] [team-pay]", 1, true))
			assert.is_truthy(on:find("[##----] 40%", 1, true))
			assert.is_truthy(on:find("4 h ago", 1, true))
			local off = view.lines[line_of(view, "Dark mode")]
			assert.is_truthy(off:find("[off] [staging] [team-ui]", 1, true))
			assert.is_truthy(off:find("[###---] 50%", 1, true))
			assert.is_truthy(off:find("4 h ago", 1, true))
		end)

		it("shows nested arrays as a count or a short list", function()
			assert.is_truthy(view.lines[line_of(view, "New checkout") + 1]:find("rules: 2 items", 1, true))
			assert.is_truthy(view.lines[line_of(view, "Dark mode") + 1]:find("tags: ui, beta", 1, true))
		end)

		it("shows a map of objects as one row per key", function()
			assert.is_truthy(line_of(view, "Environments (2)"))
			local prod = view.lines[line_of(view, "prod Production")]
			assert.is_truthy(prod:find("[on] [eu]  7 h ago", 1, true))
			assert.is_truthy(view.lines[line_of(view, "staging")]:find("[eu]", 1, true))
		end)

		it("shows plain objects, strings, the write age and the field that is not current", function()
			assert.is_truthy(line_of(view, "Flags (2) · written 2 h ago"))
			assert.is_truthy(line_of(view, "  total: 2"))
			assert.is_truthy(line_of(view, "Note: All good"))
			assert.is_truthy(line_of(view, "Owner notes: not current"))
		end)
	end)

	describe("on a row", function()
		---@param fixture string
		---@param needle string
		local function open_on(fixture, needle)
			local page = page_of(fixture)
			require("kcrew.core.bots").list = function()
				return { bot() }
			end
			core.load = function(_, cb)
				cb({ goals = { goals = {}, key_results = {}, reports = {} }, activity = {}, loaded_at = NOW, page = page }, nil)
			end
			local origin = vim.api.nvim_get_current_win()
			vim.api.nvim_win_set_cursor(origin, { 1, 0 })
			ui.open("case")
			local float = vim.api.nvim_get_current_win()
			local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
			for lnum, line in ipairs(lines) do
				if line:find(needle, 1, true) then
					vim.api.nvim_win_set_cursor(float, { lnum, 0 })
					return origin, float
				end
			end
			error("no line with " .. needle)
		end

		it("<CR> opens every key of the row in the info float, q gives the focus back", function()
			local origin = open_on("member_dashboard_page_prs.json", "Example change 2")
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			local detail = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
			assert.is_truthy(detail:find("# Example change 2", 1, true))
			assert.is_truthy(detail:find("url: https://example.com/pr/102", 1, true))
			assert.is_truthy(detail:find("head: feat/2", 1, true))
			assert.is_true(vim.api.nvim_get_current_win() ~= origin)
			vim.api.nvim_feedkeys("q", "x", false)
			assert.are.equal(origin, vim.api.nvim_get_current_win())
			assert.are.same({ 1, 0 }, vim.api.nvim_win_get_cursor(origin))
		end)

		it("<CR> on the + N more line lists the rows that were cut", function()
			local origin = open_on("member_dashboard_page_prs.json", "+ 2 more")
			vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
			local listed = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
			assert.is_truthy(listed:find("Example change 11", 1, true))
			assert.is_truthy(listed:find("Example change 0", 1, true))
			vim.api.nvim_feedkeys("q", "x", false)
			assert.are.equal(origin, vim.api.nvim_get_current_win())
		end)

		it("go opens the url of the row", function()
			local opened = {}
			local original = vim.ui.open
			vim.ui.open = function(target)
				table.insert(opened, target)
			end
			open_on("member_dashboard_page_prs.json", "Example change 2")
			vim.api.nvim_feedkeys("go", "x", false)
			vim.ui.open = original
			assert.are.same({ "https://example.com/pr/102" }, opened)
		end)
	end)
end)
