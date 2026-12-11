local helpers = require("tests.helpers")

describe("loading kcrew", function()
	local original_system, original_tcp, original_fn_system, calls

	before_each(function()
		helpers.unload({ "kcrew" })
		calls = {}
		original_system = vim.system
		original_tcp = vim.uv.new_tcp
		original_fn_system = vim.fn.system
		vim.system = function()
			table.insert(calls, "vim.system")
			error("vim.system must not be called while loading")
		end
		vim.uv.new_tcp = function()
			table.insert(calls, "vim.uv.new_tcp")
			error("vim.uv.new_tcp must not be called while loading")
		end
		vim.fn.system = function()
			table.insert(calls, "vim.fn.system")
			error("vim.fn.system must not be called while loading")
		end
	end)

	after_each(function()
		vim.system = original_system
		vim.uv.new_tcp = original_tcp
		vim.fn.system = original_fn_system
	end)

	it("starts no process and opens no socket", function()
		for _, name in ipairs({
			"kcrew",
			"kcrew.config",
			"kcrew.log",
			"kcrew.notify",
			"kcrew.compat",
			"kcrew.health",
			"kcrew.gateway.errors",
			"kcrew.gateway.endpoint",
			"kcrew.gateway.http",
			"kcrew.gateway.auth",
			"kcrew.gateway.client",
			"kcrew.api.instance",
			"kcrew.core.bus",
			"kcrew.core.connection",
			"kcrew.core.bots",
			"kcrew.api.members",
			"kcrew.api.app",
			"kcrew.ui.format",
			"kcrew.ui.highlights",
			"kcrew.ui.menus",
			"kcrew.ui.bots",
			"kcrew.api.iso",
			"kcrew.api.chat",
			"kcrew.core.chats",
			"kcrew.ui.render",
			"kcrew.ui.refs",
			"kcrew.ui.chat",
			"kcrew.ui.input",
			"kcrew.ui.sidebar",
			"kcrew.core.presence",
			"kcrew.core.context",
			"kcrew.core.starter",
			"kcrew.core.sessions",
			"kcrew.api.sessions",
			"kcrew.ui.sessions",
			"kcrew.ui.chats",
			"kcrew.api.inspect",
			"kcrew.api.cards",
			"kcrew.api.ops",
			"kcrew.ui.ops",
			"kcrew.core.cards",
			"kcrew.ui.inspect",
			"kcrew.ui.send",
			"kcrew.api.approvals",
			"kcrew.api.questions",
			"kcrew.api.socket",
			"kcrew.api.frames",
			"kcrew.core.live",
			"kcrew.core.scheduler",
		}) do
			require(name)
		end
		assert.are.same({}, calls)
	end)

	it("does not touch the log file at require time", function()
		local before = vim.uv.fs_stat(require("kcrew.log").path())
		helpers.unload({ "kcrew" })
		require("kcrew")
		local after = vim.uv.fs_stat(require("kcrew.log").path())
		assert.are.same(before and before.size, after and after.size)
	end)
end)
