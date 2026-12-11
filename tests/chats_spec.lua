local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.core.chats", function()
	local chats, chat_api, connection, bots, pages, calls

	---@param ids string[]
	---@param extra table?
	---@return KcrewHistoryPage
	local function page(ids, extra)
		local messages = {}
		for _, id in ipairs(ids) do
			table.insert(messages, { id = id, role = "user", raw_role = "user", text = id })
		end
		return vim.tbl_extend("force", {
			messages = messages,
			skipped = 0,
			total = 10,
			has_more = false,
			next_before = 0,
			running = false,
			etag = '"e1"',
		}, extra or {})
	end

	---@param chat KcrewChat
	---@return string[]
	local function ids_of(chat)
		return vim.tbl_map(function(message)
			return message.id
		end, chat.messages)
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		chats = require("kcrew.core.chats")
		chat_api = require("kcrew.api.chat")
		connection = require("kcrew.core.connection")
		bots = require("kcrew.core.bots")
		require("kcrew.core.bus").reset()
		chats.reset()
		pages = {}
		calls = { thread = 0, history = {} }
		connection.state = function()
			return "online"
		end
		bots.list = function()
			return { { slug = "mate", slot_key = "slot-mate" }, { slug = "fresh" } }
		end
		chat_api.open_thread = function(_, cb)
			calls.thread = calls.thread + 1
			cb("slot-new")
		end
		chat_api.history = function(slot_key, opts, cb)
			table.insert(calls.history, { slot_key = slot_key, opts = opts })
			local reply = table.remove(pages, 1)
			if reply == "304" then
				return cb(nil, nil, true)
			end
			if reply and reply.err then
				return cb(nil, reply.err)
			end
			cb(reply, nil, false)
		end
	end)

	---@param slug string
	---@return KcrewChat? chat
	---@return string? message
	---@return boolean? changed
	local function refresh(slug)
		local done, chat, message, changed = false, nil, nil, nil
		chats.refresh(slug, function(c, m, ch)
			done, chat, message, changed = true, c, m, ch
		end)
		support.wait(function()
			return done
		end)
		return chat, message, changed
	end

	---@param slug string
	---@return integer? added
	local function load_older(slug)
		local done, added = false, nil
		chats.load_older(slug, function(_, _, count)
			done, added = true, count
		end)
		support.wait(function()
			return done
		end)
		return added
	end

	it("loads the newest page with the slot key of the roster", function()
		table.insert(pages, page({ "a", "b" }))
		local chat, _, changed = refresh("mate")
		assert.is_true(changed)
		assert.are.same({ "a", "b" }, ids_of(chat))
		assert.are.equal("slot-mate", calls.history[1].slot_key)
		assert.are.equal(0, calls.thread)
		assert.is_nil(calls.history[1].opts.etag)
	end)

	it("opens the thread first when the bot has no chat yet", function()
		table.insert(pages, page({ "a" }))
		refresh("fresh")
		assert.are.equal(1, calls.thread)
		assert.are.equal("slot-new", calls.history[1].slot_key)
	end)

	it("reports a thread error and keeps nothing", function()
		chat_api.open_thread = function(_, cb)
			cb(nil, support.err("E_PROTOCOL", "refused"))
		end
		local chat, message = refresh("fresh")
		assert.is_nil(chat)
		assert.are.equal("refused", message)
	end)

	it("sends the validator on the second refresh and reports nothing changed on 304", function()
		table.insert(pages, page({ "a" }))
		refresh("mate")
		table.insert(pages, "304")
		local chat, message, changed = refresh("mate")
		assert.is_nil(message)
		assert.is_false(changed)
		assert.are.equal('"e1"', calls.history[2].opts.etag)
		assert.are.equal(1, #chat.messages)
	end)

	it("keeps the displayed history when a refresh fails", function()
		table.insert(pages, page({ "a" }))
		refresh("mate")
		table.insert(pages, { err = support.err("E_OFFLINE", "offline") })
		local chat, message = refresh("mate")
		assert.is_nil(chat)
		assert.are.equal("offline", message)
		assert.are.equal(1, #chats.get("mate").messages)
	end)

	it("says why when the gateway is offline", function()
		connection.state = function()
			return "offline"
		end
		connection.connect = function(cb)
			cb({ state = "offline" })
		end
		connection.describe = function()
			return "Offline", vim.log.levels.WARN
		end
		local chat, message = refresh("mate")
		assert.is_nil(chat)
		assert.are.equal("Offline", message)
		assert.are.same({}, calls.history)
	end)

	describe("older pages", function()
		it("prepends the older page without duplicates or gaps", function()
			table.insert(pages, page({ "c", "d" }, { has_more = true, next_before = 5 }))
			refresh("mate")
			table.insert(pages, page({ "a", "b", "c" }))
			assert.are.equal(2, load_older("mate"))
			assert.are.same({ "a", "b", "c", "d" }, ids_of(chats.get("mate")))
			assert.are.equal(5, calls.history[2].opts.before)
			assert.is_false(chats.get("mate").has_more)
		end)

		it("does nothing when there is nothing older", function()
			table.insert(pages, page({ "a" }))
			refresh("mate")
			assert.are.equal(0, load_older("mate"))
			assert.are.equal(1, #calls.history)
		end)

		it("keeps the older messages already loaded when the newest page is refreshed", function()
			table.insert(pages, page({ "c", "d" }, { has_more = true, next_before = 5 }))
			refresh("mate")
			table.insert(pages, page({ "a", "b" }))
			load_older("mate")
			table.insert(pages, page({ "c", "d", "e" }, { has_more = true, next_before = 5, etag = '"e2"' }))
			local chat = refresh("mate")
			assert.are.same({ "a", "b", "c", "d", "e" }, ids_of(chat))
			assert.is_false(chat.has_more)
			assert.are.equal('"e2"', chat.etag)
		end)
	end)

	it("announces an update on the bus", function()
		local seen
		require("kcrew.core.bus").on("chat:updated", function(slug)
			seen = slug
		end)
		table.insert(pages, page({ "a" }))
		refresh("mate")
		assert.are.equal("mate", seen)
	end)
end)
