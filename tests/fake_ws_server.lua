local sha1 = require("kcrew.gateway.sha1")
local wsframe = require("kcrew.gateway.wsframe")

local M = {}

---@class KcrewFakeWsOpts
---@field bad_accept boolean?
---@field status integer?
---@field no_upgrade boolean?

---@param opts KcrewFakeWsOpts?
---@return table server { port, requests, received, send_text, send_frame, ping, close, drop, stop }
function M.start(opts)
	opts = opts or {}
	local listener = assert(vim.uv.new_tcp())
	assert(listener:bind("127.0.0.1", 0))
	local port = listener:getsockname().port
	local server = { port = port, requests = {}, received = {}, connections = 0, closed_by_client = false }
	local client
	local parser = wsframe.new_parser({ require_mask = true })
	local buffer, upgraded = "", false

	listener:listen(8, function()
		client = assert(vim.uv.new_tcp())
		listener:accept(client)
		server.connections = server.connections + 1
		buffer, upgraded = "", false
		parser = wsframe.new_parser({ require_mask = true })
		client:read_start(function(err, data)
			if err or not data then
				server.closed_by_client = true
				return
			end
			if upgraded then
				local frames = wsframe.feed(parser, data)
				for _, frame in ipairs(frames) do
					table.insert(server.received, frame)
				end
				return
			end
			buffer = buffer .. data
			local head_end = buffer:find("\r\n\r\n", 1, true)
			if not head_end then
				return
			end
			local head = buffer:sub(1, head_end - 1)
			local headers = {}
			for line in head:gmatch("[^\r\n]+") do
				local name, value = line:match("^([^:]+):%s*(.*)$")
				if name then
					headers[name:lower()] = value
				end
			end
			table.insert(server.requests, { line = head:match("^[^\r\n]+"), headers = headers })
			local accept =
				vim.base64.encode(sha1.digest((headers["sec-websocket-key"] or "") .. "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
			if opts.bad_accept then
				accept = "AAAAAAAAAAAAAAAAAAAAAAAAAAA="
			end
			local lines = { string.format("HTTP/1.1 %d X", opts.status or 101) }
			if not opts.no_upgrade then
				table.insert(lines, "Upgrade: websocket")
				table.insert(lines, "Connection: Upgrade")
			end
			table.insert(lines, "Sec-WebSocket-Accept: " .. accept)
			client:write(table.concat(lines, "\r\n") .. "\r\n\r\n")
			upgraded = true
			local rest = buffer:sub(head_end + 4)
			if rest ~= "" then
				for _, frame in ipairs(wsframe.feed(parser, rest)) do
					table.insert(server.received, frame)
				end
			end
		end)
	end)

	---@param opcode integer
	---@param payload string
	---@param fin boolean?
	function server.send_frame(opcode, payload, fin)
		client:write(wsframe.encode(opcode, payload, nil, fin))
	end

	---@param raw string Bytes written as they are (to send a malformed frame)
	function server.send_raw(raw)
		client:write(raw)
	end

	---@param text string
	function server.send_text(text)
		server.send_frame(wsframe.OP.TEXT, text)
	end

	---@param payload string
	function server.ping(payload)
		server.send_frame(wsframe.OP.PING, payload)
	end

	---@param code integer
	function server.close(code)
		server.send_frame(wsframe.OP.CLOSE, string.char(math.floor(code / 256), code % 256) .. "bye")
	end

	function server.drop()
		if client and not client:is_closing() then
			client:close()
		end
	end

	function server.stop()
		server.drop()
		if not listener:is_closing() then
			listener:close()
		end
	end

	return server
end

return M
