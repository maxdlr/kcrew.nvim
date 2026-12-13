local helpers = require("tests.helpers")
local support = require("tests.support")

describe("cards", function()
	local cards_api, chat_api, render, cards, client, requests, reply

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		cards_api = require("kcrew.api.cards")
		chat_api = require("kcrew.api.chat")
		render = require("kcrew.ui.render")
		cards = require("kcrew.core.cards")
		cards.reset()
		client = require("kcrew.gateway.client")
		requests, reply = {}, {}
		client.request = function(opts, cb)
			table.insert(requests, opts)
			if reply.err then
				return cb(nil, reply.err)
			end
			cb(reply.response)
		end
	end)

	local function pending()
		return cards_api.decode_pending(support.json_fixture("cards_pending.json"))
	end

	describe("api", function()
		it("reads the card list by id, with the changes of each card", function()
			local list = pending()
			local card = list["card_synthetic_0002"]
			assert.are.equal("pending", card.status)
			assert.are.equal("crewmate.key_results", card.kind)
			assert.are.equal(2, #card.changes[1].add)
			assert.are.equal("Keep the example project healthy.", list["card_synthetic_0001"].changes[1].after)
			assert.is_nil(list["card_synthetic_0001"].changes[1].before)
			assert.are.equal(1797073200, card.expires_at)
		end)

		it("tolerates a row that is not a card and a payload of the wrong shape", function()
			local list = cards_api.decode_pending({ cards = { "x", { id = "" }, { id = "c1" } } })
			assert.is_truthy(list.c1)
			assert.are.equal("unknown", list.c1.status)
			local value, err = cards_api.decode_pending("nope")
			assert.is_nil(value)
			assert.are.equal("E_PROTOCOL", err.code)
		end)

		it("reads the card of a transcript row", function()
			local message = chat_api.decode_message(support.json_fixture("history_card_row.json"))
			assert.are.equal("card", message.role)
			assert.are.equal("card_synthetic_0002", message.card.id)
			assert.are.equal("pending", message.card.status)
			assert.are.equal("normal", message.card.risk)
			assert.is_nil(chat_api.decode_message({ role = "card", content = "ui.show" }).card)
		end)

		it("declines with the revision of the card, on the cancel route, and sends nothing else", function()
			reply.response = { status = 200, json = { ok = true }, headers = {} }
			local ok
			cards_api.decline(pending()["card_synthetic_0002"], function(value)
				ok = value
			end)
			assert.is_true(ok)
			assert.are.equal("POST", requests[1].method)
			assert.are.equal("/api/cards/card_synthetic_0002/cancel", requests[1].path)
			assert.are.same({ revision = 1 }, requests[1].json)
			assert.are.equal(1, #requests)
		end)

		it("reports the code of a refusal", function()
			reply.response = { status = 409, json = { code = "stale_revision" }, headers = {} }
			local err
			cards_api.decline(pending()["card_synthetic_0002"], function(_, e)
				err = e
			end)
			assert.is_truthy(err.message:find("stale_revision", 1, true))
		end)
	end)

	describe("core", function()
		it("refuses to decline a card that is no longer waiting, without a request", function()
			local ok, message
			cards.decline(pending()["card_synthetic_0001"], function(o, m)
				ok, message = o, m
			end)
			assert.is_false(ok)
			assert.is_truthy(message:find("no longer waiting", 1, true))
			assert.are.equal(0, #requests)
		end)

		it("keeps the list it read and tells the chat windows", function()
			require("kcrew.core.connection").state = function()
				return "online"
			end
			reply.response = { status = 200, json = support.json_fixture("cards_pending.json"), headers = {} }
			local updated = false
			require("kcrew.core.bus").on("cards:updated", function()
				updated = true
			end)
			cards.refresh()
			assert.is_true(updated)
			assert.is_truthy(cards.get("card_synthetic_0002"))
		end)
	end)

	describe("render", function()
		---@param opts table?
		---@return string[]
		local function lines(opts)
			local message = chat_api.decode_message(support.json_fixture("history_card_row.json"))
			return render.build({ message }, vim.tbl_extend("force", { bot_name = "Mate", now = 1796990400 }, opts or {})).lines
		end

		it("shows the title and the status of a card, from the row alone", function()
			local out = lines()
			assert.are.equal("▌ Card · Set the milestones for “mate”  [pending]", out[1])
			assert.is_truthy(out[#out]:find("<CR> apply or decline", 1, true))
		end)

		it("shows why, what changes and how long is left, with the full card", function()
			local out = table.concat(lines({ cards = pending() }), "\n")
			assert.is_truthy(out:find("Why: Each one is a command", 1, true))
			assert.is_truthy(out:find("+ Tests pass → 4 of 4", 1, true))
			assert.is_truthy(out:find("go open in the app", 1, true))
			assert.is_truthy(out:find("answer within", 1, true))
		end)

		it("offers no decision on a card that is already applied", function()
			local list = pending()
			local message = chat_api.decode_message(support.json_fixture("history_card_row.json"))
			message.card.id = "card_synthetic_0001"
			local out = render.build({ message }, { bot_name = "Mate", now = 1796990400, cards = list }).lines
			local text = table.concat(out, "\n")
			assert.is_truthy(text:find("[applied]", 1, true))
			assert.is_truthy(text:find("Goal 1: Keep the example project healthy.", 1, true))
			assert.is_nil(text:find("<CR> apply or decline", 1, true))
		end)

		it("falls back to the old one-line form for a card row it knows nothing about", function()
			local out = render.build(
				{ chat_api.decode_message({ role = "card", content = "ui.show" }) },
				{ bot_name = "Mate" }
			)
			assert.are.equal("▤ card · ui.show", out.lines[1])
		end)
	end)

	describe("menu", function()
		it("offers Apply, then Decline the card first among the cursor actions, only when the card waits", function()
			local menus = require("kcrew.ui.menus")
			local act = setmetatable({}, {
				__index = function()
					return function() end
				end,
			})
			local ctx = {
				approval = false,
				destructive = false,
				question = false,
				busy = false,
				message = "card",
				block = false,
				ref = false,
				refs = false,
				card = true,
				conversation = false,
				nav = { cycle = true, bots = 1, muted = false },
			}
			local labels = vim.tbl_map(function(item)
				return item.label
			end, menus.chat_items(ctx, act))
			assert.are.equal("Apply the card", labels[1])
			assert.are.equal("Decline the card", labels[2])
			ctx.card = false
			labels = vim.tbl_map(function(item)
				return item.label
			end, menus.chat_items(ctx, act))
			assert.is_false(vim.tbl_contains(labels, "Decline the card"))
			assert.is_false(vim.tbl_contains(labels, "Apply the card"))
		end)
	end)
end)
