local M = {}

---@class KcrewFakeRequest
---@field method string
---@field path string
---@field headers table<string, string>
---@field body string

---@class KcrewFakeReply
---@field status integer?
---@field headers table<string, string>?
---@field body string?
---@field raw string?
---@field hang boolean?
---@field stream string? Raw bytes to write; the connection then stays open

---@param reply KcrewFakeReply
---@return string
local function build(reply)
	if reply.raw then
		return reply.raw
	end
	local body = reply.body or ""
	local lines =
		{ string.format("HTTP/1.1 %d X", reply.status or 200), "Content-Length: " .. #body, "Connection: close" }
	for name, value in pairs(reply.headers or {}) do
		table.insert(lines, name .. ": " .. value)
	end
	return table.concat(lines, "\r\n") .. "\r\n\r\n" .. body
end

---@param handler fun(request: KcrewFakeRequest): KcrewFakeReply?
---@return { port: integer, requests: KcrewFakeRequest[], state: { streams: integer, disconnected: boolean }, close: fun() }
function M.start(handler)
	local server = assert(vim.uv.new_tcp())
	assert(server:bind("127.0.0.1", 0))
	local port = server:getsockname().port
	local requests = {}
	local sockets = {}
	local state = { streams = 0, disconnected = false }

	server:listen(16, function()
		local client = assert(vim.uv.new_tcp())
		server:accept(client)
		table.insert(sockets, client)
		local buffer = ""
		client:read_start(function(err, chunk)
			if err or not chunk then
				return
			end
			buffer = buffer .. chunk
			local head_end = buffer:find("\r\n\r\n", 1, true)
			if not head_end then
				return
			end
			local head = buffer:sub(1, head_end - 1)
			local length = tonumber(head:lower():match("content%-length:%s*(%d+)")) or 0
			if #buffer - (head_end + 3) < length then
				return
			end
			local method, path = head:match("^(%S+) (%S+)")
			local headers = {}
			for line in head:gmatch("[^\r\n]+") do
				local name, value = line:match("^([^:]+):%s*(.*)$")
				if name then
					headers[name:lower()] = value
				end
			end
			local request =
				{ method = method, path = path, headers = headers, body = buffer:sub(head_end + 4, head_end + 3 + length) }
			table.insert(requests, request)
			client:read_stop()
			local reply = handler(request) or {}
			if reply.hang then
				return
			end
			if reply.stream then
				state.streams = state.streams + 1
				client:write(reply.stream)
				client:read_start(function(_, data)
					if not data then
						state.disconnected = true
					end
				end)
				return
			end
			client:write(build(reply), function()
				client:shutdown(function()
					if not client:is_closing() then
						client:close()
					end
				end)
			end)
		end)
	end)

	return {
		port = port,
		requests = requests,
		state = state,
		close = function()
			for _, socket in ipairs(sockets) do
				if not socket:is_closing() then
					socket:close()
				end
			end
			if not server:is_closing() then
				server:close()
			end
		end,
	}
end

---@return integer port Nothing listens on it
function M.closed_port()
	local server = assert(vim.uv.new_tcp())
	assert(server:bind("127.0.0.1", 0))
	local port = server:getsockname().port
	server:close()
	return port
end

return M
