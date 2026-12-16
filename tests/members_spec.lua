local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.api.members", function()
	local members, client, replies

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		members = require("kcrew.api.members")
		client = require("kcrew.gateway.client")
		replies = {}
		client.request = function(opts, cb)
			local reply = replies[opts.path]
			if reply.err then
				return cb(nil, reply.err)
			end
			cb(reply.response)
		end
	end)

	---@param body any
	---@param status integer?
	local function ok(body, status)
		return { response = { status = status or 200, headers = {}, body = "", json = body } }
	end

	describe("decode_members", function()
		it("reads the real roster", function()
			local bots, skipped = members.decode_members(support.json_fixture("members.json"))
			assert.are.equal(0, skipped)
			assert.are.equal(2, #bots)
			local default, mate = bots[1], bots[2]
			assert.are.equal("default", default.slug)
			assert.are.equal("default", default.display)
			assert.is_nil(default.slot_key)
			assert.is_false(default.has_dm)
			assert.are.equal("mate", mate.slug)
			assert.are.equal("nvim-test", mate.display)
			assert.are.equal("mate", mate.name)
			assert.is_truthy(mate.slot_key:find("^member%-mate"))
			assert.is_true(mate.has_dm)
			assert.are.equal("number", type(mate.last_active))
			assert.are.equal(mate.last_active, math.floor(mate.last_active))
			assert.are.equal("idle", mate.state)
		end)

		it("fills defaults for missing fields", function()
			local bots = members.decode_members({ members = { { slug = "x" } } })
			assert.are.same({
				slug = "x",
				name = "x",
				display = "x",
				state = "idle",
				running = false,
				unread = false,
				has_dm = false,
				last_message = "",
				model = "",
				description = "",
			}, bots[1])
		end)

		it("ignores fields of the wrong type", function()
			local bots = members.decode_members({
				members = {
					{
						slug = "x",
						name = 5,
						display_name = {},
						last_message = 7,
						running = "yes",
						last_active_ts = "oops",
						slot_key = 3,
					},
				},
			})
			assert.are.equal("x", bots[1].display)
			assert.are.equal("", bots[1].last_message)
			assert.is_false(bots[1].running)
			assert.is_nil(bots[1].last_active)
			assert.is_nil(bots[1].slot_key)
		end)

		it("ignores unknown fields", function()
			local bots = members.decode_members({ members = { { slug = "x", brand_new = { a = 1 } } } })
			assert.are.equal(1, #bots)
		end)

		it("skips rows without a slug and counts them", function()
			local bots, skipped = members.decode_members({
				members = { { slug = "a" }, { name = "no slug" }, "text", { slug = "" }, { slug = "b" } },
			})
			assert.are.equal(2, #bots)
			assert.are.equal(3, skipped)
		end)

		it("reports an unexpected payload instead of returning an empty roster", function()
			for _, payload in ipairs({ vim.NIL, "text", {}, { members = "no" } }) do
				local bots, _, err = members.decode_members(payload)
				assert.is_nil(bots)
				assert.are.equal("E_PROTOCOL", err.code)
			end
		end)

		it("treats a zero or negative activity as unknown", function()
			local bots = members.decode_members({
				members = { { slug = "a", last_active_ts = 0 }, { slug = "b", last_active_ts = -3 } },
			})
			assert.is_nil(bots[1].last_active)
			assert.is_nil(bots[2].last_active)
		end)
	end)

	describe("decode_slots", function()
		it("reads the real slot list", function()
			local slots = members.decode_slots(support.json_fixture("chat_slots.json"))
			local mate = vim.tbl_filter(function(key)
				return key:find("^member%-mate")
			end, vim.tbl_keys(slots))[1]
			assert.is_truthy(mate)
			assert.is_false(slots[mate].pending_approval)
			assert.is_false(slots[mate].unread, "read: unread_ts equals last_read_ts in the capture")
		end)

		it("tells a bot's own chat from a conversation of its own", function()
			local slots = members.decode_slots(support.json_fixture("chat_slots.json"))
			assert.is_false(slots["chat-1-1796892930"].dm)
			local dm = vim.tbl_filter(function(key)
				return key:find("^member%-mate")
			end, vim.tbl_keys(slots))[1]
			assert.is_true(slots[dm].dm)
		end)

		it("sees a pending approval", function()
			local row = support.json_fixture("slot_row_pending_approval.json")
			local slots = members.decode_slots({ row })
			assert.is_true(slots[row.key].pending_approval)
			assert.is_true(slots[row.key].running)
		end)

		it("ignores anything that is not a list of keyed rows", function()
			assert.are.same({}, members.decode_slots(nil))
			assert.are.same({}, members.decode_slots("x"))
			assert.are.same({}, members.decode_slots({ "x", { nokey = true }, { key = "" } }))
		end)
	end)

	describe("join", function()
		---@param slot table
		---@param running boolean?
		local function state_of(slot, running)
			local bots = { { slug = "a", slot_key = "k", running = running or false, unread = false } }
			return members.join(bots, { k = slot })[1]
		end

		it("is idle by default", function()
			assert.are.equal("idle", state_of({}).state)
		end)

		it("is busy when the slot runs", function()
			assert.are.equal("busy", state_of({ running = true }).state)
		end)

		it("is busy when only the roster says running", function()
			assert.are.equal("busy", state_of({}, true).state)
		end)

		it("puts a question before busy", function()
			assert.are.equal("question", state_of({ running = true, needs_input = true }).state)
		end)

		it("puts an approval before everything", function()
			assert.are.equal("approval", state_of({ running = true, needs_input = true, pending_approval = true }).state)
		end)

		it("carries the unread flag", function()
			assert.is_true(state_of({ unread = true }).unread)
		end)

		it("keeps a bot without a slot on the roster state", function()
			local bots = { { slug = "a", running = false, unread = false }, { slug = "b", running = true, unread = false } }
			members.join(bots, { k = { pending_approval = true } })
			assert.are.equal("idle", bots[1].state)
			assert.are.equal("busy", bots[2].state)
		end)
	end)

	describe("list", function()
		---@return KcrewBot[]? bots
		---@return KcrewGatewayError? err
		---@return KcrewBotsMeta? meta
		local function list()
			local done, bots, err, meta = false, nil, nil, nil
			members.list(function(b, e, m)
				done, bots, err, meta = true, b, e, m
			end)
			support.wait(function()
				return done
			end)
			return bots, err, meta
		end

		before_each(function()
			replies["/api/members"] = ok(support.json_fixture("members.json"))
			replies["/api/chat/slots"] = ok(support.json_fixture("chat_slots.json"))
		end)

		it("joins the roster and the slots", function()
			local bots, err, meta = list()
			assert.is_nil(err)
			assert.are.equal(2, #bots)
			assert.are.equal("mate", bots[2].slug)
			assert.is_false(bots[2].unread)
			assert.are.same({ skipped = 0, partial = false }, meta)
		end)

		it("falls back on the roster alone when the slots fail", function()
			replies["/api/chat/slots"] = { err = support.err("E_TIMEOUT") }
			local bots, err, meta = list()
			assert.is_nil(err)
			assert.are.equal(2, #bots)
			assert.is_true(meta.partial)
		end)

		it("falls back on the roster alone when the slots answer an error status", function()
			replies["/api/chat/slots"] = ok({}, 500)
			local bots, _, meta = list()
			assert.are.equal(2, #bots)
			assert.is_true(meta.partial)
		end)

		it("fails when the roster fails", function()
			replies["/api/members"] = { err = support.err("E_OFFLINE") }
			local bots, err = list()
			assert.is_nil(bots)
			assert.are.equal("E_OFFLINE", err.code)
		end)

		it("fails on an error status of the roster", function()
			replies["/api/members"] = ok({}, 500)
			local _, err = list()
			assert.are.equal("E_PROTOCOL", err.code)
			assert.is_truthy(err.message:find("500", 1, true))
		end)

		it("fails on an unreadable roster", function()
			replies["/api/members"] = ok({ members = "nope" })
			local _, err = list()
			assert.are.equal("E_PROTOCOL", err.code)
		end)

		it("uses the cookie for both routes", function()
			local seen = {}
			client.request = function(opts, cb)
				seen[opts.path] = opts.auth
				cb({ status = 200, headers = {}, body = "", json = opts.path == "/api/members" and { members = {} } or {} })
			end
			list()
			assert.are.same({ ["/api/members"] = "cookie", ["/api/chat/slots"] = "cookie" }, seen)
		end)
	end)
end)
