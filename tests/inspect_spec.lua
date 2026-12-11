local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.api.inspect", function()
	local inspect, client, requests, reply

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		inspect = require("kcrew.api.inspect")
		client = require("kcrew.gateway.client")
		requests = {}
		reply = {}
		client.request = function(opts, cb)
			table.insert(requests, opts)
			if reply.err then
				return cb(nil, reply.err)
			end
			cb(reply.response)
		end
	end)

	it("reads a briefing, empty or not", function()
		local empty = inspect.decode_briefing(support.json_fixture("member_briefing_empty.json"))
		assert.are.equal("", empty.text)
		assert.is_nil(empty.updated)
		assert.is_true(empty.supported)
		local full = inspect.decode_briefing(support.json_fixture("member_briefing_text.json"))
		assert.is_truthy(full.text:find("Prefer small commits", 1, true))
		assert.are.equal(1796990400, full.updated)
		assert.is_false(full.redacted)
	end)

	it("reads the rules and their size limit", function()
		local rules = inspect.decode_rules(support.json_fixture("member_rules_text.json"))
		assert.is_truthy(rules.text:find("short sentences", 1, true))
		assert.are.equal(8000, rules.max_chars)
		assert.are.equal("", inspect.decode_rules(support.json_fixture("member_rules_empty.json")).text)
	end)

	it("reads the goals and keeps the rows it does not know yet as they are", function()
		local none = inspect.decode_goals(support.json_fixture("member_goals_empty.json"))
		assert.are.equal(0, #none.goals)
		local one = inspect.decode_goals(support.json_fixture("member_goals_one.json"))
		assert.are.equal(1, #one.goals)
		assert.are.equal(1, one.goals[1].number)
		assert.are.equal("owner", one.goals[1].updated_by)
		local odd = inspect.decode_goals({ goals = {}, key_results = { { weird = true } }, reports = { "x" } })
		assert.are.equal(1, #odd.key_results)
		assert.are.equal(1, #odd.reports)
	end)

	it("reads the activity and drops rows without a time", function()
		local entries = inspect.decode_activity(support.json_fixture("member_activity.json"))
		assert.are.equal(1, #entries)
		assert.are.equal("chat", entries[1].via)
		assert.are.equal(0, #inspect.decode_activity({ entries = { { via = "x" }, "y" } }))
	end)

	it("answers an error, never an exception, for a payload of the wrong shape", function()
		for _, decode in ipairs({
			inspect.decode_briefing,
			inspect.decode_rules,
			inspect.decode_goals,
			inspect.decode_activity,
		}) do
			local value, err = decode("nope")
			assert.is_nil(value)
			assert.are.equal("E_PROTOCOL", err.code)
		end
	end)

	it("asks for the exact name of the bot in the query, with the slug in the route", function()
		reply.response = { status = 200, json = support.json_fixture("member_rules_text.json"), headers = {} }
		local rules
		inspect.read("rules", { slug = "mate", name = "my bot" }, function(value)
			rules = value
		end)
		assert.are.equal("GET", requests[1].method)
		assert.are.equal("/api/members/mate/rules?member=my%20bot", requests[1].path)
		assert.is_truthy(rules)
	end)

	it("only ever reads: a facet it does not know sends nothing", function()
		local err
		inspect.read("soul", { slug = "mate", name = "mate" }, function(_, e)
			err = e
		end)
		support.wait(function()
			return err ~= nil
		end)
		assert.are.equal(0, #requests)
		for _, request in ipairs(requests) do
			assert.are.equal("GET", request.method)
		end
	end)

	it("reports the code of a refusal", function()
		reply.response = { status = 400, json = { code = "missing_member" }, headers = {} }
		local err
		inspect.read("briefing", { slug = "mate", name = "mate" }, function(_, e)
			err = e
		end)
		assert.is_truthy(err.message:find("missing_member", 1, true))
	end)
end)

describe("kcrew.ui.inspect", function()
	local ui, api

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		ui = require("kcrew.ui.inspect")
		api = require("kcrew.api.inspect")
	end)

	local NOW = 1796990400 + 120

	it("parses the facet buffers and nothing else", function()
		assert.are.same({ "mate", "rules" }, { ui.parse("kcrew://bot/mate/rules") })
		assert.is_nil((ui.parse("kcrew://bot/mate/input")))
		assert.is_nil((ui.parse("kcrew://bot/mate")))
	end)

	it("shows a briefing with its age and what was hidden from it", function()
		local data = api.decode_briefing(support.json_fixture("member_briefing_text.json"))
		data.redacted = true
		local lines = ui.lines("briefing", data, "Mate", NOW)
		assert.are.equal("# Briefing · Mate", lines[1])
		assert.is_truthy(lines[3]:find("2 min ago", 1, true))
		assert.is_truthy(lines[3]:find("secret was replaced", 1, true))
		assert.is_truthy(table.concat(lines, "\n"):find("Prefer small commits", 1, true))
	end)

	it("says so when there is nothing to show", function()
		local function text(kind, data)
			return table.concat(ui.lines(kind, data, "Mate", NOW), "\n")
		end
		assert.is_truthy(
			text("briefing", api.decode_briefing(support.json_fixture("member_briefing_empty.json"))):find(
				"No notes yet",
				1,
				true
			)
		)
		assert.is_truthy(
			text("rules", api.decode_rules(support.json_fixture("member_rules_empty.json"))):find("No rules", 1, true)
		)
		assert.is_truthy(
			text("goals", api.decode_goals(support.json_fixture("member_goals_empty.json"))):find("No goal yet", 1, true)
		)
		assert.is_truthy(text("activity", {}):find("No activity", 1, true))
	end)

	it("numbers the goals and lists the check-ins", function()
		local data = api.decode_goals(support.json_fixture("member_goals_one.json"))
		local text = table.concat(ui.lines("goals", data, "Mate", NOW), "\n")
		assert.is_truthy(text:find("1. Keep the example project healthy", 1, true))
		assert.is_truthy(text:find("set by owner", 1, true))
		assert.is_truthy(text:find("daily", 1, true))
	end)

	it("describes a row of an unknown shape without failing", function()
		assert.are.equal("Ship it", ui.describe_row({ text = "Ship it" }))
		assert.are.equal("plain", ui.describe_row("plain"))
		assert.is_truthy(ui.describe_row({ a = 1 }):find('"a"', 1, true))
		assert.are.equal("5", ui.describe_row(5))
	end)

	it("lists the activity newest first", function()
		local lines = ui.lines(
			"activity",
			{ { ts = 100, via = "cron", project = "" }, { ts = 900, via = "chat", project = "/p" } },
			"Mate",
			1000
		)
		assert.is_truthy(lines[#lines - 1]:find("chat", 1, true))
		assert.is_truthy(lines[#lines]:find("cron", 1, true))
	end)

	it("offers one menu item per facet, and opens the buffer of the facet", function()
		local opened
		ui.open = function(slug, kind)
			opened = { slug, kind }
		end
		local items = ui.menu_items("mate")
		assert.are.same(
			{ "Briefing", "Rules", "Goals", "Activity" },
			vim.tbl_map(function(item)
				return item.label
			end, items)
		)
		items[2].action()
		assert.are.same({ "mate", "rules" }, opened)
	end)
end)
