local helpers = require("tests.helpers")

describe("kcrew.health", function()
	local health, installed, gateway

	---@param items KcrewHealthItem[]
	---@param status string
	---@param fragment string
	---@return boolean
	local function has(items, status, fragment)
		for _, item in ipairs(items) do
			if item.status == status and item.message:find(fragment, 1, true) then
				return true
			end
		end
		return false
	end

	before_each(function()
		vim.env.KIROCREW_PORT = "5476"
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		health = require("kcrew.health")
		installed = { snacks = true, honcho = true }
		gateway = { inst = { version = "0.15.0", edition = "oss", id = "gw" }, verify = true }
		health.has_module = function(name)
			return installed[name] == true
		end
		health.exepath = function(bin)
			return "/usr/bin/" .. bin
		end
		health.system = function(cmd)
			if cmd[2] == "--version" and cmd[1]:find("kirocrew", 1, true) then
				return helpers.fake_system_result({ code = 0, stdout = "kirocrew 0.14.3\n" })
			end
			return helpers.fake_system_result({ code = 0, stdout = "curl 8.7.1 (x86_64)\nProtocols: http" })
		end
		health.probe = function()
			return gateway.inst, gateway.probe_err
		end
		health.verify = function()
			return gateway.verify, gateway.verify_err
		end
	end)

	it("reports everything healthy on a good install", function()
		local items = health.collect()
		assert.is_true(has(items, "ok", "Neovim"))
		assert.is_true(has(items, "ok", "snacks.nvim found"))
		assert.is_true(has(items, "ok", "honcho.nvim found"))
		assert.is_true(has(items, "ok", "kirocrew 0.14.3"))
		assert.is_true(has(items, "ok", "curl 8.7.1"))
		assert.is_true(has(items, "ok", "gateway 0.15.0 reachable at 127.0.0.1:5476 (tested series: 0.15)"))
		assert.is_true(has(items, "ok", "accepted by the gateway"))
		assert.is_true(has(items, "info", "log file:"))
		for _, item in ipairs(items) do
			assert.is_not.equal("error", item.status)
		end
	end)

	it("presents the CLI as a token source, not as the version that counts", function()
		assert.is_true(has(health.collect(), "ok", "only used to obtain the token"))
	end)

	it("errors when a dependency is missing", function()
		installed.snacks = false
		installed.honcho = false
		local items = health.collect()
		assert.is_true(has(items, "error", "snacks.nvim not found"))
		assert.is_true(has(items, "error", "honcho.nvim not found"))
	end)

	it("errors and names the option when kirocrew is not in PATH", function()
		health.exepath = function(bin)
			return bin == "kirocrew" and "" or "/usr/bin/" .. bin
		end
		assert.is_true(has(health.collect(), "error", "kirocrew_bin"))
	end)

	it("errors when the version command fails", function()
		health.system = function()
			return helpers.fake_system_result({ code = 1, stderr = "boom" })
		end
		assert.is_true(has(health.collect(), "error", "--version` failed"))
	end)

	it("errors when curl is missing", function()
		health.exepath = function(bin)
			return bin == "curl" and "" or "/usr/bin/" .. bin
		end
		assert.is_true(has(health.collect(), "error", "curl"))
	end)

	describe("gateway", function()
		it("only warns when the gateway is off, and says how to start it", function()
			gateway.inst = nil
			gateway.probe_err = require("kcrew.gateway.errors").new("E_OFFLINE", "HTTP", "connection refused")
			local items = health.collect()
			assert.is_true(has(items, "warn", "gateway not reachable at 127.0.0.1:5476"))
			assert.is_true(has(items, "warn", "start the Kiro Crew app"))
			for _, item in ipairs(items) do
				assert.is_not.equal("error", item.status)
			end
			assert.is_false(has(items, "ok", "accepted by the gateway"))
		end)

		it("warns on a gateway newer than the tested series", function()
			gateway.inst.version = "0.16.0"
			assert.is_true(has(health.collect(), "warn", "newer than the tested series (0.15)"))
		end)

		it("warns that an older gateway is read-only", function()
			gateway.inst.version = "0.9.0"
			assert.is_true(has(health.collect(), "warn", "not supported (tested series: 0.15): read-only mode"))
		end)

		it("errors when the token is rejected", function()
			gateway.verify = nil
			gateway.verify_err = require("kcrew.gateway.errors").new("E_AUTH", "Auth", "the gateway rejected the token")
			assert.is_true(has(health.collect(), "error", "token check failed: the gateway rejected the token"))
		end)
	end)

	it("renders every item through vim.health", function()
		local calls = {}
		local original = vim.health
		vim.health = setmetatable({}, {
			__index = function(_, name)
				return function(message)
					table.insert(calls, { name = name, message = message })
				end
			end,
		})
		health.check()
		vim.health = original
		assert.are.equal("start", calls[1].name)
		assert.are.equal("kcrew", calls[1].message)
		assert.are.equal(#health.collect() + 1, #calls)
	end)
end)
