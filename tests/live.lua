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

say(failures == 0 and "live check passed" or string.format("live check: %d problem(s)", failures))
vim.cmd(failures == 0 and "qa!" or "cquit 1")
