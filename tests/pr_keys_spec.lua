local helpers = require("tests.helpers")

describe("kcrew.ui.keys pull requests", function()
	local keys, github, opened

	before_each(function()
		helpers.unload({ "kcrew" })
		github = require("kcrew.github")
		opened = {}
		github.available = function()
			return true
		end
		github.parse = function(url)
			local repo, number = (url or ""):match("github%.com/([^/]+/[^/]+)/pull/(%d+)")
			return repo, tonumber(number)
		end
		github.open = function(repo, number)
			table.insert(opened, { repo = repo, number = number, win = vim.api.nvim_get_current_win() })
		end
		keys = require("kcrew.ui.keys")
		vim.cmd("silent! only")
	end)

	it("reads the pull request under the cursor, or the one the line gives", function()
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "see https://github.com/acme/app/pull/12 now" })
		vim.api.nvim_win_set_cursor(0, { 1, 12 })
		assert.are.same({ "acme/app", 12 }, { keys.pr_under_cursor() })
		assert.are.same(
			{ "acme/other", 7 },
			{ keys.pr_under_cursor(function()
				return "https://github.com/acme/other/pull/7"
			end) }
		)
	end)

	it("gives nothing without prs.nvim", function()
		github.available = function()
			return false
		end
		vim.api.nvim_buf_set_lines(0, 0, -1, false, { "https://github.com/acme/app/pull/12" })
		vim.api.nvim_win_set_cursor(0, { 1, 3 })
		assert.is_nil(keys.pr_under_cursor())
	end)

	it("never opens the pull request from a float", function()
		local normal = vim.api.nvim_get_current_win()
		local float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, {
			relative = "editor",
			row = 1,
			col = 1,
			width = 20,
			height = 3,
		})
		assert.are.equal(float, vim.api.nvim_get_current_win())
		keys.open_pr("acme/app", 12)
		pcall(vim.api.nvim_win_close, float, true)
		for _, call in ipairs(opened) do
			assert.are_not.equal(float, call.win)
		end
		assert.is_true(#opened == 0 or opened[1].win == normal)
	end)
end)
