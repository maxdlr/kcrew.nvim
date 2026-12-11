local connection = require("kcrew.core.connection")
local chats = require("kcrew.core.chats")
local bots = require("kcrew.core.bots")

local SLUG = vim.env.KCREW_LIVE_BOT or "mate"
local failures = 0

---@param text string
local function say(text)
	io.stdout:write(text .. "\n")
end

---@param name string
---@param ok boolean
---@param detail string?
local function check(name, ok, detail)
	if ok then
		say("OK    " .. name .. (detail and (": " .. detail) or ""))
	else
		failures = failures + 1
		say("FAIL  " .. name .. (detail and (": " .. detail) or ""))
	end
end

---@param predicate fun(): boolean
---@param ms integer
---@return boolean
local function wait(predicate, ms)
	return vim.wait(ms, predicate, 50)
end

local settled = false
connection.connect(function()
	settled = true
end, { silent = true })
wait(function()
	return settled
end, 15000)
if connection.state() ~= "online" then
	say("FAIL  the gateway is not online: " .. connection.describe())
	vim.cmd("cquit 1")
end

local listed = false
bots.refresh(function()
	listed = true
end)
wait(function()
	return listed
end, 10000)

local chat = chats.get(SLUG)
local loaded = false
chats.refresh(SLUG, function(_, message)
	loaded = message == nil
end)
wait(function()
	return loaded
end, 10000)
check("history loaded for " .. SLUG, loaded)
if not loaded then
	vim.cmd("cquit 1")
end
chats.follow(SLUG, function()
	return true
end)

local function assistant_count()
	local count = 0
	for _, message in ipairs(chat.messages) do
		if message.role == "assistant" then
			count = count + 1
		end
	end
	return count
end

local before = assistant_count()
local started = vim.uv.hrtime()
local sent, send_message = nil, nil
chats.send(SLUG, "kcrew live test: reply with the single word PONG.", function(ok, message)
	sent, send_message = ok, message
end)
wait(function()
	return sent ~= nil
end, 15000)
check("send accepted", sent == true, send_message or chat.receipt)
local answered = wait(function()
	return assistant_count() > before and not chats.busy(SLUG)
end, 90000)
local elapsed = (vim.uv.hrtime() - started) / 1e9
check("answer arrived by polling", answered, string.format("%.1f s", elapsed))
local last = chat.messages[#chat.messages]
check("last message is the bot's answer", last and last.role == "assistant")

local before_stop = #chat.messages
local sent_long = nil
chats.send(SLUG, "kcrew live test: run the shell command `sleep 25` with a tool, then reply done.", function(ok)
	sent_long = ok
end)
wait(function()
	return sent_long ~= nil
end, 15000)
check("second send accepted", sent_long == true)
local busy = wait(function()
	return chat.running
end, 20000)
check("the bot is seen busy", busy)
vim.wait(2500)
local stopped = nil
chats.stop(SLUG, function(ok, message)
	stopped = { ok = ok, message = message }
end)
wait(function()
	return stopped ~= nil
end, 10000)
check("stop accepted", stopped and stopped.ok == true, stopped and stopped.message)
local idle = wait(function()
	return not chats.busy(SLUG)
end, 60000)
check("the bot returns to idle", idle)
local stop_event = false
for position = before_stop + 1, #chat.messages do
	if chat.messages[position].stop then
		stop_event = true
	end
end
check("a stop event is in the history", stop_event)

say(failures == 0 and "live send check passed" or string.format("live send check: %d problem(s)", failures))
vim.cmd(failures == 0 and "qa!" or "cquit 1")
