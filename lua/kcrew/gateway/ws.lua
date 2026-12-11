local sha1 = require("kcrew.gateway.sha1")
local wsframe = require("kcrew.gateway.wsframe")

local M = {}

M.GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
M.HANDSHAKE_TIMEOUT_MS = 5000
M.PING_MS = 20000
M.IDLE_MS = 50000

---@class KcrewWsHandlers
---@field on_open fun()
---@field on_message fun(text: string)
---@field on_close fun(code: integer?, reason: string)

---@class KcrewWsConnection
---@field send_text fun(text: string): boolean
---@field close fun(code: integer?)
---@field is_open fun(): boolean

---@param count integer
---@return string
local function random_bytes(count)
	local bytes = vim.uv.random(count)
	return type(bytes) == "string" and bytes or string.rep("\0", count)
end

---@param key string Value of `Sec-WebSocket-Key`
---@return string
function M.accept_for(key)
	return vim.base64.encode(sha1.digest(key .. M.GUID))
end

---@param head string Response head, without the final blank line
---@param key string
---@return string? err
local function check_handshake(head, key)
	local status = tonumber(head:match("^HTTP/[%d%.]+ (%d%d%d)"))
	if status ~= 101 then
		return "the gateway answered HTTP " .. tostring(status) .. " to the WebSocket upgrade"
	end
	local headers = {}
	for line in head:gmatch("[^\r\n]+") do
		local name, value = line:match("^([^:]+):%s*(.*)$")
		if name then
			headers[name:lower()] = value
		end
	end
	if (headers.upgrade or ""):lower() ~= "websocket" then
		return "the answer is not a WebSocket upgrade"
	end
	if headers["sec-websocket-accept"] ~= M.accept_for(key) then
		return "the WebSocket accept key does not match"
	end
	return nil
end

---@param opts { host: string, port: integer, path: string, headers: table<string, string>? }
---@param handlers KcrewWsHandlers
---@return KcrewWsConnection
function M.connect(opts, handlers)
	local socket = assert(vim.uv.new_tcp())
	local timer = assert(vim.uv.new_timer())
	local key = vim.base64.encode(random_bytes(16))
	local parser = wsframe.new_parser({ require_mask = false })
	local state = { phase = "connecting", closed = false, head = "", message = nil, kind = nil, size = 0 }
	local last_heard = vim.uv.now()

	local function release()
		if timer and not timer:is_closing() then
			timer:stop()
			timer:close()
		end
		if not socket:is_closing() then
			socket:read_stop()
			socket:close()
		end
	end

	local function finish(code, reason)
		if state.closed then
			return
		end
		state.closed = true
		release()
		vim.schedule(function()
			handlers.on_close(code, reason)
		end)
	end

	local function write(frame)
		if state.closed or socket:is_closing() then
			return false
		end
		local request, err = socket:write(frame, function(write_err)
			if write_err then
				finish(nil, "write failed: " .. tostring(write_err))
			end
		end)
		if not request then
			finish(nil, "write failed: " .. tostring(err))
			return false
		end
		return true
	end

	local function send_frame(opcode, payload)
		return write(wsframe.encode(opcode, payload, random_bytes(4)))
	end

	local function close_with(code, reason)
		if state.phase == "open" then
			send_frame(wsframe.OP.CLOSE, string.char(math.floor(code / 256), code % 256) .. reason:sub(1, 100))
		end
		finish(code, reason)
	end

	local function deliver(text)
		vim.schedule(function()
			if not state.closed then
				handlers.on_message(text)
			end
		end)
	end

	---@param frame KcrewWsFrame
	local function handle_frame(frame)
		local op = wsframe.OP
		if frame.opcode == op.PING then
			send_frame(op.PONG, frame.payload)
		elseif frame.opcode == op.PONG then
			return
		elseif frame.opcode == op.CLOSE then
			local code = #frame.payload >= 2 and frame.payload:byte(1) * 256 + frame.payload:byte(2) or 1005
			send_frame(op.CLOSE, frame.payload:sub(1, 2))
			finish(code, frame.payload:sub(3))
		elseif frame.opcode == op.CONTINUATION then
			if not state.message then
				return close_with(1002, "unexpected continuation")
			end
			table.insert(state.message, frame.payload)
			state.size = state.size + #frame.payload
			if state.size > wsframe.MAX_PAYLOAD then
				return close_with(1009, "message too large")
			end
		else
			if state.message then
				return close_with(1002, "a new message started inside a fragmented one")
			end
			state.message = { frame.payload }
			state.kind = frame.opcode
			state.size = #frame.payload
		end
		if frame.opcode <= 2 and frame.fin and state.message then
			local text = table.concat(state.message)
			state.message = nil
			if state.kind == op.TEXT then
				deliver(text)
			end
		end
	end

	---@param data string
	local function on_data(data)
		local frames, err = wsframe.feed(parser, data)
		for _, frame in ipairs(frames) do
			handle_frame(frame)
			if state.closed then
				return
			end
		end
		if err then
			close_with(err:find("too large", 1, true) and 1009 or 1002, err)
		end
	end

	local function on_handshake_data(data)
		state.head = state.head .. data
		local head_end = state.head:find("\r\n\r\n", 1, true)
		if not head_end then
			if #state.head > 16384 then
				finish(nil, "the handshake answer is too long")
			end
			return
		end
		local err = check_handshake(state.head:sub(1, head_end - 1), key)
		if err then
			return finish(nil, err)
		end
		local rest = state.head:sub(head_end + 4)
		state.head = ""
		state.phase = "open"
		last_heard = vim.uv.now()
		timer:start(M.PING_MS, M.PING_MS, function()
			if vim.uv.now() - last_heard >= M.IDLE_MS then
				return finish(nil, "the gateway stopped answering")
			end
			write(wsframe.encode(wsframe.OP.PING, "", random_bytes(4)))
		end)
		vim.schedule(function()
			if not state.closed then
				handlers.on_open()
			end
		end)
		if rest ~= "" then
			on_data(rest)
		end
	end

	timer:start(M.HANDSHAKE_TIMEOUT_MS, 0, function()
		finish(nil, "the WebSocket handshake timed out")
	end)

	socket:connect(opts.host, opts.port, function(connect_err)
		if connect_err then
			return finish(nil, "connection failed: " .. tostring(connect_err))
		end
		local lines = {
			"GET " .. opts.path .. " HTTP/1.1",
			string.format("Host: %s:%d", opts.host, opts.port),
			"Upgrade: websocket",
			"Connection: Upgrade",
			"Sec-WebSocket-Key: " .. key,
			"Sec-WebSocket-Version: 13",
		}
		local names = vim.tbl_keys(opts.headers or {})
		table.sort(names)
		for _, name in ipairs(names) do
			local value = opts.headers[name]
			if not name:find("[\r\n:]") and not value:find("[\r\n]") then
				table.insert(lines, name .. ": " .. value)
			end
		end
		socket:write(table.concat(lines, "\r\n") .. "\r\n\r\n", function(write_err)
			if write_err then
				finish(nil, "write failed: " .. tostring(write_err))
			end
		end)
		socket:read_start(function(read_err, data)
			if read_err then
				return finish(nil, "read failed: " .. tostring(read_err))
			end
			if not data then
				return finish(nil, "the gateway closed the connection")
			end
			last_heard = vim.uv.now()
			if state.phase == "connecting" then
				on_handshake_data(data)
			else
				on_data(data)
			end
		end)
	end)

	return {
		send_text = function(text)
			if state.phase ~= "open" then
				return false
			end
			return send_frame(wsframe.OP.TEXT, text)
		end,
		close = function(code)
			if state.closed then
				return
			end
			close_with(code or 1000, "")
		end,
		is_open = function()
			return state.phase == "open" and not state.closed
		end,
	}
end

return M
