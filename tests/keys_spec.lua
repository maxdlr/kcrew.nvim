local helpers = require("tests.helpers")

describe("kcrew.ui.keys", function()
	local keys

	before_each(function()
		helpers.unload({ "kcrew" })
		keys = require("kcrew.ui.keys")
	end)

	---@param buf integer
	---@return table<string, string>
	local function mapped(buf)
		local found = {}
		for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
			found[map.lhs] = map.desc
		end
		return found
	end

	it("maps only the keys that mean something for the buffer", function()
		local buf = vim.api.nvim_create_buf(false, true)
		keys.attach(buf, { refresh = function() end })
		local found = mapped(buf)
		assert.is_truthy(found.R)
		assert.is_truthy(found.q)
		assert.is_nil(found["<CR>"])
	end)

	it("adds go and <CR> when the buffer has an app and an action", function()
		local buf = vim.api.nvim_create_buf(false, true)
		local seen = {}
		keys.attach(buf, {
			refresh = function() end,
			open_in_app = function()
				table.insert(seen, "go")
			end,
			act = function()
				table.insert(seen, "act")
			end,
		})
		vim.api.nvim_set_current_buf(buf)
		vim.api.nvim_feedkeys("go", "x", false)
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		assert.are.same({ "go", "act" }, seen)
	end)

	it("maps go and gf with nowait", function()
		local buf = vim.api.nvim_create_buf(false, true)
		keys.attach(buf, {})
		local found = {}
		for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
			found[map.lhs] = map
		end
		assert.are.equal(1, found.go.nowait)
		assert.are.equal(1, found.gf.nowait)
	end)

	it("opens the URL under the cursor with go, else the buffer in the app", function()
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_set_current_buf(buf)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "see https://example.com/a here", "no link" })
		local opened, app = {}, 0
		local original = vim.ui.open
		vim.ui.open = function(url)
			table.insert(opened, url)
		end
		keys.attach(buf, {
			open_in_app = function()
				app = app + 1
			end,
		})
		vim.api.nvim_win_set_cursor(0, { 1, 8 })
		vim.api.nvim_feedkeys("go", "x", false)
		vim.api.nvim_win_set_cursor(0, { 2, 0 })
		vim.api.nvim_feedkeys("go", "x", false)
		vim.ui.open = original
		assert.are.same({ "https://example.com/a" }, opened)
		assert.are.equal(1, app)
	end)

	it("tells that no file is under the cursor instead of running the native gf", function()
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_set_current_buf(buf)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "plain words" })
		keys.attach(buf, {})
		local notified, restore = helpers.capture_notifications()
		vim.api.nvim_feedkeys("gf", "x", false)
		restore()
		assert.are.equal(buf, vim.api.nvim_get_current_buf())
		assert.are.equal(1, #notified)
	end)

	it("never shadows the native gx", function()
		local buf = vim.api.nvim_create_buf(false, true)
		keys.attach(buf, { refresh = function() end, open_in_app = function() end, act = function() end })
		local found = {}
		for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
			found[map.lhs] = true
		end
		for _, lhs in ipairs({ "gx", "gd", "gq", "gc", "ga", "gA", "gQ" }) do
			assert.is_nil(found[lhs], lhs)
		end
	end)

	it("closes the buffer with q when it is the only window", function()
		local buf = vim.api.nvim_create_buf(true, true)
		vim.api.nvim_set_current_buf(buf)
		keys.attach(buf, {})
		vim.api.nvim_feedkeys("q", "x", false)
		assert.is_false(vim.api.nvim_buf_is_loaded(buf))
	end)

	describe("with prs.nvim", function()
		local PR = "https://github.com/acme/app/pull/12"
		local opened, shown

		---@param lines string[]
		---@param spec table?
		---@return integer buf
		local function pr_buffer(lines, spec)
			local buf = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_set_current_buf(buf)
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
			keys.attach(buf, spec or {})
			return buf
		end

		before_each(function()
			opened, shown = {}, {}
			package.loaded["prs.hover"] = {
				parse_url = function(url)
					local repo, number = url:match("^https?://[^/]+/([^/]+/[^/]+)/pull/(%d+)")
					return repo, tonumber(number)
				end,
				show = function(repo, number)
					table.insert(shown, { repo, number })
				end,
			}
			package.loaded["prs.view"] = {
				open = function(repo, number, opts)
					table.insert(opened, { repo = repo, number = number, split = opts.split })
				end,
			}
		end)

		after_each(function()
			package.loaded["prs.hover"] = nil
			package.loaded["prs.view"] = nil
		end)

		it("opens the PR under the cursor with gb in a split", function()
			pr_buffer({ "see " .. PR .. " here" })
			vim.api.nvim_win_set_cursor(0, { 1, 8 })
			vim.api.nvim_feedkeys("gb", "x", false)
			assert.are.same({ { repo = "acme/app", number = 12, split = true } }, opened)
		end)

		it("says so on gb when the link is not a PR", function()
			pr_buffer({ "see https://example.com/a here" })
			vim.api.nvim_win_set_cursor(0, { 1, 8 })
			local notified, restore = helpers.capture_notifications()
			vim.api.nvim_feedkeys("gb", "x", false)
			restore()
			assert.are.same({}, opened)
			assert.are.equal(1, #notified)
		end)

		it("prefers the URL of the line over a truncated one under the cursor", function()
			pr_buffer({ "PR #12 https://github.com/acme/app/pu…" }, {
				url = function()
					return PR
				end,
			})
			vim.api.nvim_win_set_cursor(0, { 1, 10 })
			vim.api.nvim_feedkeys("gb", "x", false)
			assert.are.equal(12, opened[1].number)
		end)

		it("previews the PR with K", function()
			pr_buffer({ "see " .. PR .. " here" })
			vim.api.nvim_win_set_cursor(0, { 1, 8 })
			vim.api.nvim_feedkeys("K", "x", false)
			vim.wait(200, function()
				return #shown > 0
			end)
			assert.are.same({ { "acme/app", 12 } }, shown)
		end)

		it("maps neither gb nor K without prs.nvim", function()
			package.loaded["prs.hover"] = nil
			package.preload["prs.hover"] = function()
				error("prs.nvim is not installed")
			end
			local buf = pr_buffer({ "plain" })
			package.preload["prs.hover"] = nil
			assert.is_nil(mapped(buf).gb)
			assert.is_nil(mapped(buf).K)
		end)
	end)
end)
