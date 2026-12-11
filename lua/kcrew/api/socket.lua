local auth = require("kcrew.gateway.auth")
local endpoint = require("kcrew.gateway.endpoint")
local ws = require("kcrew.gateway.ws")

local M = {}

M.connect = ws.connect
M.EARLY_CLOSE_MS = 2000

---@type table<integer, boolean>
local AUTH_CLOSE_CODES = { [1008] = true, [4001] = true, [4401] = true, [4403] = true }

---Opens the dashboard WebSocket (`/api/ws`) with the session cookie.
---A refused handshake, an auth close code, or a close right after the open drops the
---token, so the next attempt asks for a new one.
---@param handlers KcrewWsHandlers
---@return KcrewWsConnection
function M.open(handlers)
	local inner
	local cancelled = false
	local opened_at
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
				opened_at = vim.uv.now()
				handlers.on_open()
			end,
			on_message = handlers.on_message,
			on_close = function(code, reason)
				local early = opened_at and vim.uv.now() - opened_at < M.EARLY_CLOSE_MS
				if not opened_at or early or AUTH_CLOSE_CODES[code or 0] then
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
