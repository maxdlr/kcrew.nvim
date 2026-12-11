local helpers = require("tests.helpers")

describe("closing Neovim", function()
	local stopped

	before_each(function()
		helpers.unload({ "kcrew" })
		stopped = {}
		for _, name in ipairs({ "live", "scheduler" }) do
			package.loaded["kcrew.core." .. name] = {
				reset = function()
					table.insert(stopped, name)
				end,
			}
		end
	end)

	after_each(function()
		pcall(vim.api.nvim_del_augroup_by_name, "kcrew_exit")
		helpers.unload({ "kcrew" })
	end)

	it("stops the WebSocket and the scheduler, once, however many times setup() ran", function()
		local kcrew = require("kcrew")
		kcrew.setup({})
		kcrew.setup({})
		assert.are.equal(1, #vim.api.nvim_get_autocmds({ group = "kcrew_exit", event = "VimLeavePre" }))
		vim.api.nvim_exec_autocmds("VimLeavePre", { group = "kcrew_exit" })
		assert.are.same({ "live", "scheduler" }, stopped)
	end)

	it("starts nothing when kcrew never ran", function()
		require("kcrew").watch_exit()
		helpers.unload({ "kcrew.core" })
		package.loaded["kcrew.core.live"], package.loaded["kcrew.core.scheduler"] = nil, nil
		vim.api.nvim_exec_autocmds("VimLeavePre", { group = "kcrew_exit" })
		assert.is_nil(package.loaded["kcrew.core.live"])
	end)
end)
