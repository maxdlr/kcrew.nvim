local support = require("tests.support")
local connection = require("kcrew.core.connection")
local client = require("kcrew.gateway.client")

local failures = 0

---@param text string
local function say(text)
	io.stdout:write(text .. "\n")
end

---@param path string
---@return any? json
local function get(path)
	local done, response, err = false, nil, nil
	client.request({ path = path, auth = "cookie" }, function(r, e)
		done, response, err = true, r, e
	end)
	vim.wait(10000, function()
		return done
	end, 20)
	if err or not response or response.status ~= 200 then
		say(string.format("FAIL  %s: %s", path, err and err.message or ("HTTP " .. tostring(response and response.status))))
		failures = failures + 1
		return nil
	end
	return response.json
end

---@param rows table[]
---@return table<string, boolean>
local function key_union(rows)
	local keys = {}
	for _, row in ipairs(rows) do
		for key in pairs(row) do
			keys[key] = true
		end
	end
	return keys
end

---@param name string
---@param expected table<string, boolean> Keys the fixtures know
---@param live table<string, boolean> Keys seen on the live gateway
---@param optional string[]? Keys that only exist in some states (a session that has not started has no context usage)
local function compare(name, expected, live, optional)
	local missing, added = {}, {}
	for key in pairs(expected) do
		if not live[key] and not vim.tbl_contains(optional or {}, key) then
			table.insert(missing, key)
		end
	end
	for key in pairs(live) do
		if not expected[key] then
			table.insert(added, key)
		end
	end
	table.sort(missing)
	table.sort(added)
	if #missing > 0 then
		failures = failures + 1
		say(string.format("DRIFT %s: missing %s", name, table.concat(missing, ", ")))
	else
		say(string.format("OK    %s (%d keys known)", name, vim.tbl_count(expected)))
	end
	if #added > 0 then
		say(string.format("      new keys, harmless until we need them: %s", table.concat(added, ", ")))
	end
end

local settled = false
connection.connect(function()
	settled = true
end, { silent = true })
vim.wait(15000, function()
	return settled
end, 20)

local text = connection.describe()
say("connection: " .. text)
if connection.state() ~= "online" then
	say("FAIL  the gateway is not online: nothing more to check")
	vim.cmd("cquit 1")
end

local members = get("/api/members")
if members then
	compare("GET /api/members", key_union(support.json_fixture("members.json").members), key_union(members.members or {}))
end

local slots = get("/api/chat/slots")
if slots then
	compare(
		"GET /api/chat/slots",
		key_union({ support.json_fixture("slot_row_pending_approval.json") }),
		key_union(slots)
	)
	local used = vim.tbl_filter(function(row)
		return (row.messages or 0) > 0
	end, slots)[1]
	if not used then
		say("SKIP  GET /api/chat/slots/{slot}: no conversation with messages yet")
	else
		local history = get("/api/chat/slots/" .. used.key .. "?limit=3")
		if history then
			compare(
				"GET /api/chat/slots/{slot}",
				key_union({ support.json_fixture("slot_history.json") }),
				key_union({ history }),
				{ "context_pct", "context_stale", "context_used_tokens", "context_window_tokens" }
			)
		end
	end
end

local bots_done, bots, bots_err, bots_meta = false, nil, nil, nil
require("kcrew.api.members").list(function(list, err, meta)
	bots_done, bots, bots_err, bots_meta = true, list, err, meta
end)
vim.wait(10000, function()
	return bots_done
end, 20)
if bots_err or not bots then
	say("FAIL  bots: " .. (bots_err and bots_err.message or "no answer"))
	failures = failures + 1
elseif #bots == 0 then
	say("FAIL  bots: the gateway lists no bot")
	failures = failures + 1
else
	local names = vim.tbl_map(function(bot)
		return string.format("%s (%s%s)", bot.display, bot.state, bot.unread and ", unread" or "")
	end, bots)
	say(string.format("OK    bots: %d found: %s", #bots, table.concat(names, ", ")))
	if bots_meta and (bots_meta.skipped > 0 or bots_meta.partial) then
		say(string.format("DRIFT bots: %d row(s) ignored, partial=%s", bots_meta.skipped, tostring(bots_meta.partial)))
		failures = failures + 1
	end
end

do
	local sessions_done, list, sessions_err = false, nil, nil
	require("kcrew.api.sessions").list(function(value, err)
		sessions_done, list, sessions_err = true, value, err
	end)
	vim.wait(10000, function()
		return sessions_done
	end, 20)
	if sessions_err or not list then
		say("FAIL  chats: " .. (sessions_err and sessions_err.message or "no answer"))
		failures = failures + 1
	else
		local dms = 0
		for _, row in ipairs(get("/api/chat/slots") or {}) do
			if row.mode == "member" then
				dms = dms + 1
			end
		end
		say(string.format("OK    chats: %d conversation(s), %d bot DM(s) left out", #list, dms))
	end
end

if bots and #bots > 0 then
	local inspect_api = require("kcrew.api.inspect")
	local read, failed = 0, {}
	for _, bot in ipairs(bots) do
		for _, kind in ipairs(inspect_api.KINDS) do
			local done, data, err = false, nil, nil
			inspect_api.read(kind, bot, function(d, e)
				done, data, err = true, d, e
			end)
			vim.wait(10000, function()
				return done
			end, 20)
			if err or data == nil then
				table.insert(failed, bot.slug .. "/" .. kind .. ": " .. (err and err.message or "no answer"))
			else
				read = read + 1
			end
		end
	end
	if #failed > 0 then
		say("FAIL  inspect: " .. table.concat(failed, "; "))
		failures = failures + 1
	else
		say(string.format("OK    inspect: %d facet(s) read (briefing, rules, goals, activity)", read))
	end
end

do
	local done, list, err = false, nil, nil
	require("kcrew.api.cards").pending(function(value, e)
		done, list, err = true, value, e
	end)
	vim.wait(10000, function()
		return done
	end, 20)
	if err or not list then
		say("FAIL  cards: " .. (err and err.message or "no answer"))
		failures = failures + 1
	else
		local pending = 0
		for _, card in pairs(list) do
			if card.status == "pending" then
				pending = pending + 1
			end
		end
		say(string.format("OK    cards: %d known, %d waiting for a decision", vim.tbl_count(list), pending))
	end
end

do
	local done, usage, err = false, nil, nil
	require("kcrew.api.ops").usage({ days = 7 }, function(value, e)
		done, usage, err = true, value, e
	end)
	vim.wait(20000, function()
		return done
	end, 20)
	if err or not usage then
		say("FAIL  usage: " .. (err and err.message or "no answer"))
		failures = failures + 1
	else
		say(string.format("OK    usage: %.2f credits over 7 days (%d turns)", usage.credits, usage.turns))
	end
end

local with_chat = bots and vim.tbl_filter(function(bot)
	return bot.has_dm
end, bots)[1]
if with_chat then
	local chat_api = require("kcrew.api.chat")
	local thread_done, slot_key, thread_err = false, nil, nil
	chat_api.open_thread(with_chat.slug, function(key, err)
		thread_done, slot_key, thread_err = true, key, err
	end)
	vim.wait(10000, function()
		return thread_done
	end, 20)
	if not slot_key then
		say("FAIL  chat thread: " .. (thread_err and thread_err.message or "no answer"))
		failures = failures + 1
	else
		local history_done, newest, history_err, history_not_modified = false, nil, nil, nil
		chat_api.history(slot_key, { limit = 100 }, function(page, err, not_modified)
			history_done, newest, history_err, history_not_modified = true, page, err, not_modified
		end)
		vim.wait(10000, function()
			return history_done
		end, 20)
		if not newest then
			say("FAIL  chat history: " .. (history_err and history_err.message or "no answer"))
			failures = failures + 1
		else
			local unknown = #vim.tbl_filter(function(message)
				return message.role == "unknown"
			end, newest.messages)
			local detail =
				string.format("%d messages, total %d, has_more=%s", #newest.messages, newest.total, tostring(newest.has_more))
			if newest.skipped > 0 or unknown > 0 then
				say(
					string.format(
						"DRIFT chat history: %d row(s) ignored, %d unknown role(s) (%s)",
						newest.skipped,
						unknown,
						detail
					)
				)
				failures = failures + 1
			else
				say("OK    chat history: " .. detail)
			end
			local etag_done, etag_not_modified = false, nil
			chat_api.history(slot_key, { limit = 100, etag = newest.etag }, function(_, _, not_modified)
				etag_done, etag_not_modified = true, not_modified
			end)
			vim.wait(10000, function()
				return etag_done
			end, 20)
			say(
				etag_not_modified and "OK    chat history: 304 on the validator"
					or "NOTE  chat history: no 304 (the conversation moved or the validator is ignored)"
			)
			if newest.has_more then
				local older_done, older, older_err = false, nil, nil
				chat_api.history(slot_key, { limit = 100, before = newest.next_before }, function(page, err)
					older_done, older, older_err = true, page, err
				end)
				vim.wait(10000, function()
					return older_done
				end, 20)
				if not older then
					say("FAIL  chat older page: " .. (older_err and older_err.message or "no answer"))
					failures = failures + 1
				else
					local seen = {}
					for _, message in ipairs(newest.messages) do
						seen[message.id] = true
					end
					local duplicates = #vim.tbl_filter(function(message)
						return seen[message.id]
					end, older.messages)
					say(
						string.format(
							"%s chat older page: %d messages, %d duplicate(s) of the newest page",
							duplicates == 0 and "OK   " or "NOTE ",
							#older.messages,
							duplicates
						)
					)
				end
			end
		end
	end
else
	say("SKIP  chat history: no bot with a conversation yet")
end

do
	local auth = require("kcrew.gateway.auth")
	local endpoint = require("kcrew.gateway.endpoint")
	local frames, closed, opened = {}, nil, false
	local connection_ws = require("kcrew.gateway.ws").connect({
		host = "127.0.0.1",
		port = endpoint.port(),
		path = "/api/ws",
		headers = auth.headers("cookie") or {},
	}, {
		on_open = function()
			opened = true
		end,
		on_message = function(text)
			local ok, frame = pcall(vim.json.decode, text)
			if ok and type(frame) == "table" and type(frame.type) == "string" then
				frames[frame.type] = (frames[frame.type] or 0) + 1
			end
		end,
		on_close = function(code, reason)
			closed = { code = code, reason = reason }
		end,
	})
	vim.wait(6000, function()
		return opened and next(frames) ~= nil or closed ~= nil
	end, 20)
	if closed and not opened then
		say("FAIL  websocket: " .. tostring(closed.reason))
		failures = failures + 1
	else
		local names = vim.tbl_keys(frames)
		table.sort(names)
		say(string.format("OK    websocket: handshake done, first frames: %s", table.concat(names, ", ")))
	end
	connection_ws.close()
end

say(failures == 0 and "live check passed" or string.format("live check: %d problem(s)", failures))
vim.cmd(failures == 0 and "qa!" or "cquit 1")
