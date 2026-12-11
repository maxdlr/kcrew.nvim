local helpers = require("tests.helpers")
local support = require("tests.support")

describe("ops", function()
	local ops, ui, calls, outcome

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		ops = require("kcrew.api.ops")
		ui = require("kcrew.ui.ops")
		calls, outcome = {}, { code = 0, stdout = "", stderr = "" }
		ops.system = function(command, _, on_exit)
			table.insert(calls, command)
			on_exit(outcome)
		end
	end)

	---@param fn fun(cb: fun(value: any, err: KcrewGatewayError?))
	---@return any value
	---@return KcrewGatewayError? err
	local function wait(fn)
		local done, value, err = false, nil, nil
		fn(function(v, e)
			done, value, err = true, v, e
		end)
		support.wait(function()
			return done
		end)
		return value, err
	end

	it("reads the usage of the real CLI, by day and by model", function()
		local by_day = ops.decode_usage(vim.json.decode(support.read_fixture("usage_by_day.json")))
		assert.are.equal("day", by_day.by)
		assert.are.equal(3, #by_day.rows)
		assert.is_true(by_day.credits > 0)
		assert.are.equal(60, by_day.turns)
		local by_model = ops.decode_usage(vim.json.decode(support.read_fixture("usage_by_model.json")))
		assert.are.equal("model", by_model.by)
		assert.are.equal("auto", by_model.rows[1].key)
	end)

	it("answers an error for output that is not usage", function()
		local value, err = ops.decode_usage({ nope = true })
		assert.is_nil(value)
		assert.are.equal("E_PROTOCOL", err.code)
	end)

	it("asks the CLI for JSON, with the period and the grouping", function()
		outcome.stdout = support.read_fixture("usage_by_model.json")
		local usage = wait(function(cb)
			ops.usage({ days = 3, by = "model" }, cb)
		end)
		assert.are.same({ "kirocrew", "usage", "--json", "--days", "3", "--by", "model" }, calls[1])
		assert.are.equal("model", usage.by)
		wait(function(cb)
			ops.usage({}, cb)
		end)
		assert.are.same({ "kirocrew", "usage", "--json", "--days", "7" }, calls[2])
	end)

	it("only ever runs the three read-only commands", function()
		outcome.stdout = "{}"
		wait(function(cb)
			ops.usage({ days = 1 }, cb)
		end)
		wait(function(cb)
			ops.lessons(cb)
		end)
		wait(function(cb)
			ops.crons(cb)
		end)
		local words = vim.tbl_map(function(command)
			return table.concat(vim.list_slice(command, 2, 3), " ")
		end, calls)
		assert.are.same({ "usage --json", "learn list", "cron list" }, words)
		for _, command in ipairs(calls) do
			assert.is_nil(vim.tbl_contains(command, "add") or vim.tbl_contains(command, "remove") or nil)
		end
	end)

	it("reports a failing CLI, a CLI that cannot start and output that is not JSON", function()
		outcome = { code = 3, stdout = "", stderr = "gateway is not running" }
		local _, err = wait(function(cb)
			ops.lessons(cb)
		end)
		assert.are.equal("E_CLI", err.code)
		assert.is_truthy(err.message:find("gateway is not running", 1, true))
		ops.system = function()
			error("no such file")
		end
		_, err = wait(function(cb)
			ops.crons(cb)
		end)
		assert.are.equal("E_CLI", err.code)
		ops.system = function(_, _, on_exit)
			on_exit({ code = 0, stdout = "not json", stderr = "" })
		end
		_, err = wait(function(cb)
			ops.usage({}, cb)
		end)
		assert.are.equal("E_PROTOCOL", err.code)
	end)

	it("parses the buffer names of the three views", function()
		assert.are.equal("usage", ui.parse("kcrew://usage"))
		assert.are.equal("crons", ui.parse("kcrew://crons"))
		assert.is_nil(ui.parse("kcrew://bots"))
		assert.is_nil(ui.parse("kcrew://bot/mate"))
	end)

	it("renders the usage as a table with a total", function()
		local usage = ops.decode_usage(vim.json.decode(support.read_fixture("usage_by_day.json")))
		local lines = ui.usage_lines(usage, 3)
		assert.is_truthy(lines[1]:find("Usage · 2026-12-09 .. 2026-12-11", 1, true))
		assert.is_truthy(lines[3]:find("by day", 1, true))
		assert.is_truthy(lines[#lines]:find("total", 1, true))
		assert.is_truthy(lines[#lines]:find("26.59", 1, true))
	end)

	it("shows the raw text of the CLI for lessons and jobs, or says there is nothing", function()
		assert.are.same({ "# Lessons", "", "_read-only here_", "", "a", "b" }, ui.text_lines("Lessons", "a\nb\n", "none"))
		assert.are.equal("No cron jobs.", ui.text_lines("Jobs", "No cron jobs.\n", "none")[5])
		assert.are.equal("none", ui.text_lines("Jobs", "  \n", "none")[5])
	end)
end)
