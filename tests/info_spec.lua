local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.ui.info", function()
	local ops_api, reads, target, restore_notify

	---@return integer[] Windows that are not floats
	local function tiled()
		return vim.tbl_filter(function(win)
			return vim.api.nvim_win_get_config(win).relative == ""
		end, vim.api.nvim_list_wins())
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		require("kcrew.config").reset()
		_, restore_notify = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
		vim.cmd("only")
		target = vim.fn.tempname() .. ".lua"
		vim.fn.writefile({ "one", "two", "three" }, target)
		reads = 0
		ops_api = require("kcrew.api.ops")
		ops_api.lessons = function(cb)
			reads = reads + 1
			cb("see " .. target .. ":2 for details", nil)
		end
		ops_api.crons = function(cb)
			cb("nothing scheduled", nil)
		end
		ops_api.usage = function(_, cb)
			cb({ from = "a", to = "b", by = "day", credits = 1, turns = 1, rows = {}, truncated = false }, nil)
		end
	end)

	after_each(function()
		require("kcrew.ui.info").close()
		restore_notify()
		vim.cmd("silent! %bwipeout!")
		vim.fn.delete(target)
	end)

	it("opens an ops view in a centered float with its name, never in a split or the current window", function()
		local origin = vim.api.nvim_get_current_win()
		local before = vim.api.nvim_win_get_buf(origin)
		require("kcrew").lessons()
		local float = vim.api.nvim_get_current_win()
		local config = vim.api.nvim_win_get_config(float)
		assert.are_not.equal(origin, float)
		assert.are.equal("editor", config.relative)
		assert.are.equal("rounded", config.border[1] == "╭" and "rounded" or "other")
		assert.is_truthy(vim.inspect(config.title):find("Lessons", 1, true))
		assert.are.equal("kcrew://lessons", vim.api.nvim_buf_get_name(0))
		assert.are.same({ origin }, tiled())
		assert.are.equal(before, vim.api.nvim_win_get_buf(origin))
		assert.is_true(config.width <= 140 and config.width >= math.floor(vim.o.columns * 0.8) - 1 or config.width == 140)
	end)

	it("replaces its content when another view opens, in the same window", function()
		require("kcrew").lessons()
		local float = vim.api.nvim_get_current_win()
		require("kcrew").crons()
		assert.are.equal(float, vim.api.nvim_get_current_win())
		assert.are.equal("kcrew://crons", vim.api.nvim_buf_get_name(0))
		assert.are.equal(2, #vim.api.nvim_list_wins())
		assert.is_truthy(vim.inspect(vim.api.nvim_win_get_config(float).title):find("Scheduled jobs", 1, true))
	end)

	it("opens the artifact view and the inspect facets in the float too", function()
		local origin = vim.api.nvim_get_current_win()
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "a", "b" })
		vim.api.nvim_win_set_cursor(origin, { 2, 0 })
		require("kcrew.api.artifacts").get = function(_, cb)
			cb("body", nil)
		end
		require("kcrew.core.artifacts").refresh = function(cb)
			cb({}, nil)
		end
		require("kcrew.ui.artifacts").open("doc")
		assert.are.equal("editor", vim.api.nvim_win_get_config(0).relative)
		assert.are.equal("kcrew://artifact/doc", vim.api.nvim_buf_get_name(0))
		require("kcrew.core.bots").list = function()
			return { { slug = "mate", display = "Mate", name = "mate", state = "idle" } }
		end
		require("kcrew.api.inspect").read = function(_, _, cb)
			cb({ text = "", max_chars = 0 }, nil)
		end
		require("kcrew.ui.inspect").open("mate", "rules")
		assert.are.equal("kcrew://bot/mate/rules", vim.api.nvim_buf_get_name(0))
		assert.are.equal(2, #vim.api.nvim_list_wins())
		vim.api.nvim_feedkeys("q", "x", false)
		assert.are.equal(origin, vim.api.nvim_get_current_win())
		assert.are.same({ 2, 0 }, vim.api.nvim_win_get_cursor(origin))
	end)

	it("keeps R to refresh inside the float", function()
		require("kcrew").lessons()
		assert.are.equal(1, reads)
		vim.api.nvim_feedkeys("R", "x", false)
		assert.are.equal(2, reads)
	end)

	it("closes before gf opens a file, which then opens in the window the float came from", function()
		local origin = vim.api.nvim_get_current_win()
		require("kcrew").lessons()
		local float = vim.api.nvim_get_current_win()
		vim.api.nvim_win_set_cursor(float, { vim.fn.search("see", "nw"), 6 })
		vim.api.nvim_feedkeys("gf", "x", false)
		support.wait(function()
			return vim.api.nvim_buf_get_name(0) == target
		end)
		assert.is_false(vim.api.nvim_win_is_valid(float))
		assert.are.equal(origin, vim.api.nvim_get_current_win())
		assert.are.equal(2, vim.api.nvim_win_get_cursor(0)[1])
	end)

	it("opens like before in the current window with ui.info = split", function()
		require("kcrew.config").setup({ ui = { info = "split" } })
		local origin = vim.api.nvim_get_current_win()
		require("kcrew").lessons()
		assert.are.equal(origin, vim.api.nvim_get_current_win())
		assert.are.equal("kcrew://lessons", vim.api.nvim_buf_get_name(0))
		assert.are.equal(1, #vim.api.nvim_list_wins())
	end)

	it("refuses another value of ui.info", function()
		local errors = require("kcrew.config").setup({ ui = { info = "tab" } })
		assert.are.equal(1, #errors)
		assert.are.equal("float", require("kcrew.config").get().ui.info)
	end)
end)
