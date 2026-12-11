local helpers = require("tests.helpers")

describe("kcrew.ui.sidebar", function()
	local sidebar, chat, bots, notified, restore, opened, deferred

	local function bot(slug, extra)
		return vim.tbl_extend("force", {
			slug = slug,
			name = slug,
			display = slug,
			state = "idle",
			unread = false,
			has_dm = true,
			last_active = 100,
		}, extra or {})
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		sidebar = require("kcrew.ui.sidebar")
		chat = require("kcrew.ui.chat")
		bots = require("kcrew.core.bots")
		sidebar.reset()
		chat.reset()
		local list =
			{ bot("alpha", { state = "approval" }), bot("beta", { unread = true }), bot("gamma", { has_dm = false }) }
		bots.list = function()
			return list
		end
		bots.refresh = function(cb)
			require("kcrew.core.bus").emit("bots:updated", list)
			cb(list)
		end
		opened = {}
		chat.open = function(slug)
			table.insert(opened, slug)
			chat.last_slug = slug
		end
		deferred = {}
		sidebar.defer = function(_, fn)
			table.insert(deferred, fn)
		end
		notified, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		restore()
		vim.cmd("silent! %bwipeout!")
	end)

	describe("rows", function()
		it("puts the bots that need attention first and shows their state", function()
			local rows = sidebar.rows(bots.list(), nil)
			assert.are.equal(3, #rows.lines)
			assert.is_truthy(rows.lines[1]:find("alpha", 1, true))
			assert.is_truthy(rows.lines[1]:find("approval", 1, true))
			assert.are.equal("alpha", rows.bots[1].slug)
		end)

		it("marks the unread bots and the chat being read", function()
			local rows = sidebar.rows(bots.list(), "gamma")
			local by_slug = {}
			for index, row in ipairs(rows.bots) do
				by_slug[row.slug] = rows.lines[index]
			end
			assert.are.equal("●", by_slug.beta:sub(1, 3))
			assert.are.equal("▶", by_slug.gamma:sub(1, 3))
			assert.are.equal("  ", by_slug.alpha:sub(1, 2))
		end)
	end)

	it("opens as a narrow split on the left and lists the bots", function()
		local before = #vim.api.nvim_tabpage_list_wins(0)
		sidebar.open()
		assert.are.equal(before + 1, #vim.api.nvim_tabpage_list_wins(0))
		assert.are.equal(sidebar.WIDTH, vim.api.nvim_win_get_width(0))
		assert.are.equal("kcrew://bots", vim.api.nvim_buf_get_name(0):match("kcrew://bots"))
		assert.are.equal(3, vim.api.nvim_buf_line_count(0))
		assert.is_false(vim.bo.modifiable)
	end)

	it("opens the chat of the bot under the cursor with <CR>", function()
		sidebar.open()
		vim.api.nvim_win_set_cursor(0, { 2, 0 })
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
		assert.are.same({ "beta" }, opened)
	end)

	it("toggles", function()
		sidebar.toggle()
		local windows = #vim.api.nvim_tabpage_list_wins(0)
		sidebar.toggle()
		assert.are.equal(windows - 1, #vim.api.nvim_tabpage_list_wins(0))
		sidebar.toggle()
		assert.are.equal(windows, #vim.api.nvim_tabpage_list_wins(0))
	end)

	it("repaints when the bots change", function()
		sidebar.open()
		local list = bots.list()
		list[3].state = "busy"
		require("kcrew.core.bus").emit("bots:updated", list)
		local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
		assert.is_truthy(text:find("busy", 1, true))
	end)

	it("refreshes by itself while visible, and stops when closed", function()
		local refreshed = 0
		local refresh = bots.refresh
		bots.refresh = function(cb)
			refreshed = refreshed + 1
			refresh(cb)
		end
		sidebar.open()
		assert.are.equal(1, refreshed)
		table.remove(deferred, 1)()
		assert.are.equal(2, refreshed)
		sidebar.close()
		table.remove(deferred, 1)()
		assert.are.equal(2, refreshed)
	end)
end)
