local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.ui.bots", function()
	local ui, highlights, bots_core

	---@param overrides table?
	---@return KcrewBot
	local function bot(overrides)
		return vim.tbl_extend("force", {
			slug = "mate",
			name = "mate",
			display = "nvim-test",
			slot_key = "member-mate.x",
			state = "idle",
			running = false,
			unread = false,
			has_dm = true,
			last_message = "Hello there",
			last_active = 1000 - 120,
			model = "sonnet",
			description = "",
		}, overrides or {})
	end

	---@param segments table[]
	---@return string
	local function joined(segments)
		return table.concat(vim.tbl_map(function(segment)
			return segment[1]
		end, segments))
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		ui = require("kcrew.ui.bots")
		highlights = require("kcrew.ui.highlights")
		bots_core = require("kcrew.core.bots")
		ui.now = function()
			return 1000
		end
	end)

	describe("to_items", function()
		it("builds one item per bot, searchable by name, slug and last message", function()
			local items = ui.to_items({ bot(), bot({ slug = "x", display = "Other", last_message = "bye" }) })
			assert.are.equal(2, #items)
			assert.are.equal(1, items[1].idx)
			assert.is_truthy(items[1].text:find("nvim-test", 1, true))
			assert.is_truthy(items[1].text:find("mate", 1, true))
			assert.is_truthy(items[1].text:find("Hello there", 1, true))
			assert.are.equal(items[1].bot, items[1].bot)
		end)

		it("aligns the name column on the longest name, capped", function()
			local items = ui.to_items({ bot({ display = "a" }), bot({ display = "a rather long bot name" }) })
			assert.are.equal(#"a rather long bot name", items[1].name_width)
			local capped = ui.to_items({ bot({ display = string.rep("n", 60) }) })
			assert.are.equal(24, capped[1].name_width)
		end)

		it("returns nothing for an empty list", function()
			assert.are.same({}, ui.to_items({}))
		end)
	end)

	describe("format", function()
		---@param overrides table?
		---@return table[] segments
		local function line(overrides)
			local items = ui.to_items({ bot(overrides) })
			return ui.format(items[1])
		end

		it("writes the state as a word", function()
			for _, state in ipairs({ "idle", "busy", "approval", "question" }) do
				assert.is_truthy(joined(line({ state = state })):find(state, 1, true))
			end
		end)

		it("colours the state with its own group", function()
			assert.are.equal("KcrewBotBusy", line({ state = "busy" })[3][2])
			assert.are.equal("KcrewBotApproval", line({ state = "approval" })[3][2])
			assert.are.equal("KcrewBotQuestion", line({ state = "question" })[3][2])
			assert.are.equal("KcrewBotIdle", line({ state = "idle" })[3][2])
		end)

		it("marks an unread bot with a dot", function()
			assert.is_truthy(line({ unread = true })[1][1]:find("●", 1, true))
			assert.is_nil(line({ unread = false })[1][1]:find("●", 1, true))
		end)

		it("marks the chat on screen with an arrow, before the unread dot", function()
			require("kcrew.ui.chat").last_slug = "mate"
			assert.is_truthy(line({ unread = true })[1][1]:find("▶", 1, true))
			assert.is_nil(line({ slug = "other", unread = false })[1][1]:find("▶", 1, true))
			require("kcrew.ui.chat").last_slug = nil
		end)

		it("greys out a bot that has no chat yet", function()
			local segments = line({ has_dm = false })
			assert.are.equal("KcrewBotDim", segments[2][2])
			assert.are.equal("KcrewBotDim", segments[4][2])
			assert.are.equal("SnacksPickerLabel", line({ has_dm = true })[2][2])
		end)

		it("shows the age from the injected clock", function()
			assert.is_truthy(joined(line({ last_active = 1000 - 120 })):find("2 min", 1, true))
		end)

		it("truncates a long last message to one line", function()
			local text = joined(line({ last_message = string.rep("long words ", 20) .. "\nsecond line" }))
			assert.is_nil(text:find("\n", 1, true))
			assert.is_truthy(text:find("…", 1, true))
		end)

		it("copes with empty optional fields", function()
			local text = joined(line({ last_message = "", model = "", last_active = nil }))
			assert.is_truthy(text:find("nvim-test", 1, true))
		end)
	end)

	describe("highlights", function()
		it("defines every group as a default link", function()
			highlights.setup()
			for name, link in pairs(highlights.LINKS) do
				assert.are.equal(link, vim.api.nvim_get_hl(0, { name = name, link = true }).link, name)
			end
		end)

		it("derives the code groups, different from each other, and lets the user override them", function()
			vim.api.nvim_set_hl(0, "ColorColumn", { bg = 0x303030 })
			vim.api.nvim_set_hl(0, "String", { fg = 0x00ff00 })
			vim.api.nvim_set_hl(0, "Normal", { bg = 0x101010 })
			vim.api.nvim_set_hl(0, "Visual", { bg = 0x404060 })
			local derived = highlights.derive()
			local block, inline = derived.KcrewCodeBlock, derived.KcrewCodeInline
			assert.are.equal(0x303030, block.bg)
			assert.are.equal(0x00ff00, inline.fg)
			assert.is_truthy(inline.bg)
			assert.are_not.equal(block.bg, inline.bg)
			vim.api.nvim_set_hl(0, "KcrewCodeInline", { fg = 0x123456 })
			highlights.setup()
			assert.are.equal(0x123456, vim.api.nvim_get_hl(0, { name = "KcrewCodeInline" }).fg)
		end)

		it("keeps a colour the user already chose", function()
			vim.api.nvim_set_hl(0, "KcrewBotBusy", { fg = "#123456" })
			highlights.setup()
			assert.are.equal(0x123456, vim.api.nvim_get_hl(0, { name = "KcrewBotBusy" }).fg)
		end)

		it("maps unknown states to the dim group", function()
			assert.are.equal("KcrewBotDim", highlights.for_state("weird"))
		end)
	end)

	describe("open", function()
		local notified, restore, picked

		before_each(function()
			notified, restore = helpers.capture_notifications()
			picked = 0
			ui.picker = function()
				picked = picked + 1
			end
		end)

		after_each(function()
			restore()
		end)

		it("opens the picker when there are bots", function()
			bots_core.refresh = function(cb)
				cb({ bot() })
			end
			ui.open()
			assert.are.equal(1, picked)
		end)

		it("explains why instead of showing an empty picker when offline", function()
			bots_core.refresh = function(cb)
				cb(nil, "Offline · gateway unreachable at 127.0.0.1:5476: start the Kiro Crew app")
			end
			ui.open()
			assert.are.equal(0, picked)
			assert.are.equal(1, #notified)
			assert.are.equal(vim.log.levels.WARN, notified[1].level)
			assert.is_truthy(notified[1].message:find("start the Kiro Crew app", 1, true))
		end)

		it("says so when the gateway has no bot", function()
			bots_core.refresh = function(cb)
				cb({})
			end
			ui.open()
			assert.are.equal(0, picked)
			assert.is_truthy(notified[1].message:find("No bots found", 1, true))
		end)
	end)

	describe("menus", function()
		local menus, notified, restore

		before_each(function()
			menus = require("kcrew.ui.menus")
			notified, restore = helpers.capture_notifications()
		end)

		after_each(function()
			restore()
		end)

		it("offers to open the app, the dashboard, the artifacts, to inspect the bot and to copy the slug", function()
			local items = helpers.pickable(menus.items(bot()))
			assert.are.equal("Open in the app", items[1].label)
			assert.is_falsy(items[1].disabled)
			assert.are.equal("Dashboard", items[2].label)
			assert.are.equal("Artifacts", items[3].label)
			assert.are.equal("Inspect the bot", items[4].label)
			assert.are.equal("Copy the slug", items[5].label)
		end)

		it("hands the bot to the core when opening the app, and surfaces an error", function()
			local opened
			bots_core.open_in_app = function(b, cb)
				opened = b
				cb(nil, "the app could not be opened: boom")
			end
			local item = menus.items(bot())[1]
			item.action()
			support.wait(function()
				return #notified > 0
			end)
			assert.are.equal("mate", opened.slug)
			assert.is_truthy(notified[1].message:find("boom", 1, true))
		end)

		it("copies the slug", function()
			helpers.pickable(menus.items(bot()))[5].action()
			assert.are.equal("mate", vim.fn.getreg('"'))
			assert.is_truthy(notified[1].message:find("mate", 1, true))
		end)
	end)
end)
