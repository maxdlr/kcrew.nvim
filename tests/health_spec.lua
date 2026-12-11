local helpers = require("tests.helpers")

describe("kcrew.health", function()
	local health, installed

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
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		health = require("kcrew.health")
		installed = { snacks = true, honcho = true }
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
	end)

	it("reports everything healthy on a good install", function()
		local items = health.collect()
		assert.is_true(has(items, "ok", "Neovim"))
		assert.is_true(has(items, "ok", "snacks.nvim found"))
		assert.is_true(has(items, "ok", "honcho.nvim found"))
		assert.is_true(has(items, "ok", "kirocrew 0.14.3 (tested series: 0.14)"))
		assert.is_true(has(items, "ok", "curl 8.7.1"))
		assert.is_true(has(items, "info", "log file:"))
		for _, item in ipairs(items) do
			assert.is_not.equal("error", item.status)
		end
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

	it("warns on a version newer than the tested series", function()
		health.system = function(cmd)
			if cmd[1]:find("kirocrew", 1, true) then
				return helpers.fake_system_result({ code = 0, stdout = "kirocrew 0.15.0" })
			end
			return helpers.fake_system_result({ code = 0, stdout = "curl 8.7.1" })
		end
		assert.is_true(has(health.collect(), "warn", "newer than the tested series"))
	end)

	it("warns when the version cannot be parsed", function()
		health.system = function(cmd)
			if cmd[1]:find("kirocrew", 1, true) then
				return helpers.fake_system_result({ code = 0, stdout = "banana" })
			end
			return helpers.fake_system_result({ code = 0, stdout = "curl 8.7.1" })
		end
		assert.is_true(has(health.collect(), "warn", "could not parse"))
	end)

	it("errors when curl is missing", function()
		health.exepath = function(bin)
			return bin == "curl" and "" or "/usr/bin/" .. bin
		end
		assert.is_true(has(health.collect(), "error", "curl"))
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
