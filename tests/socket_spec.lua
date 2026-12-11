local helpers = require("tests.helpers")

describe("kcrew.api.socket token handling", function()
	local socket, auth, invalidated, inner

	before_each(function()
		helpers.unload({ "kcrew" })
		auth = require("kcrew.gateway.auth")
		auth.ensure = function(cb)
			cb(true)
		end
		auth.headers = function()
			return { Cookie = "mc_token_1=x" }
		end
		invalidated = 0
		auth.invalidate = function()
			invalidated = invalidated + 1
		end
		require("kcrew.gateway.endpoint").getenv = function()
			return "1234"
		end
		socket = require("kcrew.api.socket")
		socket.connect = function(_, handlers)
			inner = handlers
			return {
				send_text = function()
					return true
				end,
				close = function() end,
				is_open = function()
					return true
				end,
			}
		end
	end)

	local function open()
		socket.open({ on_open = function() end, on_message = function() end, on_close = function() end })
	end

	it("drops the token when the handshake is refused", function()
		open()
		inner.on_close(nil, "HTTP 401")
		assert.are.equal(1, invalidated)
	end)

	it("drops the token when the gateway closes right after the open", function()
		open()
		inner.on_open()
		inner.on_close(1006, "gone")
		assert.are.equal(1, invalidated)
	end)

	it("drops the token on an auth close code, even a late one", function()
		open()
		inner.on_open()
		local now = vim.uv.now
		vim.uv.now = function()
			return now() + socket.EARLY_CLOSE_MS + 1000
		end
		inner.on_close(4401, "unauthorized")
		vim.uv.now = now
		assert.are.equal(1, invalidated)
	end)

	it("keeps the token when a long-lived connection drops", function()
		open()
		inner.on_open()
		local now = vim.uv.now
		vim.uv.now = function()
			return now() + socket.EARLY_CLOSE_MS + 1000
		end
		inner.on_close(1006, "network")
		vim.uv.now = now
		assert.are.equal(0, invalidated)
	end)
end)
