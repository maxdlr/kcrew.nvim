local auth = require("kcrew.gateway.auth")
local endpoint = require("kcrew.gateway.endpoint")
local ws = require("kcrew.gateway.ws")

local M = {}

M.connect = ws.connect

---Opens the dashboard WebSocket (`/api/ws`) with the session cookie.
---A refused handshake drops the token, so the next attempt asks for a new one.
---@param handlers KcrewWsHandlers
---@return KcrewWsConnection
function M.open(handlers)
	local inner
	local cancelled = false
	local opened = false
	auth.ensure(function(_, err)
		if cancelled then
			return
		end
		if err then
			return handlers.on_close(nil, err.message)
		end
		inner = M.connect({
			host = "127.0.0.1",
			port = endpoint.port(),
			path = "/api/ws",
			headers = auth.headers("cookie") or {},
		}, {
			on_open = function()
				opened = true
				handlers.on_open()
			end,
			on_message = handlers.on_message,
			on_close = function(code, reason)
				if not opened then
					auth.invalidate()
				end
				handlers.on_close(code, reason)
			end,
		})
	end)
	return {
		send_text = function(text)
			return inner ~= nil and inner.send_text(text)
		end,
		close = function(code)
			cancelled = true
			if inner then
				inner.close(code)
			end
		end,
		is_open = function()
			return inner ~= nil and inner.is_open()
		end,
	}
end

return M
