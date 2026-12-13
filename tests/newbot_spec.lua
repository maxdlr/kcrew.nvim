local helpers = require("tests.helpers")
local support = require("tests.support")

describe("creating a bot", function()
	local client, requests, replies, notified, restore

	---@param body any
	---@param status integer?
	local function reply(body, status)
		return { status = status or 200, headers = {}, body = "", json = body }
	end

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		client = require("kcrew.gateway.client")
		requests = {}
		replies = {}
		client.request = function(opts, cb)
			table.insert(requests, opts)
			local answer = replies[opts.method .. " " .. opts.path]
			cb(answer or reply({ error = "unexpected request" }, 500))
		end
		notified, restore = helpers.capture_notifications()
	end)

	after_each(function()
		restore()
		pcall(function()
			require("kcrew.ui.newbot").close()
		end)
	end)

	describe("api", function()
		it("creates the bot on the built-in agent and reads its name", function()
			replies["POST /api/agents"] = reply(support.json_fixture("agent_created.json"))
			local created, failure
			require("kcrew.api.members").create({ name = "Release bot", request_id = "r" }, function(bot, err)
				created, failure = bot, err
			end)
			assert.is_nil(failure)
			assert.are.equal("release-bot", created.name)
			assert.are.equal("release-bot-0001", created.member_id)
			assert.are.same({ name = "Release bot", kiro_agent = "kirocrew", request_id = "r" }, requests[1].json)
		end)

		it("sends the workspace only when one is named, and keeps the warnings", function()
			replies["POST /api/agents"] = reply(support.json_fixture("agent_created_warning.json"))
			local created
			require("kcrew.api.members").create({ name = "x", workspace = "elsewhere" }, function(bot)
				created = bot
			end)
			assert.are.equal("elsewhere", requests[1].json.workspace)
			assert.are.equal(1, #created.warnings)
		end)

		it("hands back the message and the code of the gateway", function()
			replies["POST /api/agents"] = reply(support.json_fixture("agent_exists_error.json"), 409)
			local bot, failure, code
			require("kcrew.api.members").create({ name = "x" }, function(...)
				bot, failure, code = ...
			end)
			assert.is_nil(bot)
			assert.are.equal("Agent 'release-bot' already exists", failure.message)
			assert.are.equal("agent_exists", code)
		end)

		it("adds a goal through the route of the Goals tab", function()
			replies["PUT /api/members/release-bot/goals/long-term"] = reply(support.json_fixture("goal_saved.json"))
			local saved
			require("kcrew.api.members").set_goal({ slug = "release-bot", name = "release-bot" }, "Ship", function(ok)
				saved = ok
			end)
			assert.is_true(saved)
			assert.are.same({ member = "release-bot", long_term = "Ship" }, requests[1].json)
		end)

		it("reads the configured workspaces", function()
			local list = require("kcrew.api.workspaces").decode(support.json_fixture("workspaces_list.json"))
			assert.are.same({ "default", "shared" }, { list[1].name, list[2].name })
			assert.is_true(list[1].is_default)
		end)
	end)

	describe("core", function()
		local newbot, bots
		local roster = {
			{ slug = "release-bot", name = "release-bot", display = "Release bot", state = "idle" },
		}

		before_each(function()
			newbot = require("kcrew.core.newbot")
			bots = require("kcrew.core.bots")
			bots.refresh = function(cb)
				cb(roster, nil)
			end
			replies["GET /api/workspaces"] = reply(support.json_fixture("workspaces_list.json"))
			replies["POST /api/agents"] = reply(support.json_fixture("agent_created.json"))
			replies["PUT /api/members/release-bot/goals/long-term"] = reply(support.json_fixture("goal_saved.json"))
			newbot.load()
		end)

		it("asks for a name, trimmed and without line breaks", function()
			assert.are.equal("Ada", (newbot.check_name("  Ada ")))
			assert.is_truthy(select(2, newbot.check_name("   ")))
			assert.is_truthy(select(2, newbot.check_name("a\tb")))
			assert.is_truthy(select(2, newbot.check_name(string.rep("n", 501))))
		end)

		it("starts in the git root of the file on screen", function()
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir .. "/.git", "p")
			vim.fn.mkdir(dir .. "/src", "p")
			vim.cmd.edit(dir .. "/src/a.lua")
			assert.are.equal(vim.uv.fs_realpath(dir), vim.uv.fs_realpath(newbot.default_workspace()))
			vim.cmd("bwipeout!")
			assert.are.equal(vim.fn.getcwd(), newbot.default_workspace(vim.api.nvim_create_buf(false, true)))
			vim.fn.delete(dir, "rf")
		end)

		it("takes an empty workspace as one of the bot's own", function()
			assert.are.equal("own", newbot.check_workspace("  ", newbot.workspaces()).kind)
		end)

		it("takes a configured workspace by name and refuses an unknown name", function()
			local choice = newbot.check_workspace("shared", newbot.workspaces())
			assert.are.same({ kind = "named", name = "shared" }, choice)
			local none, message = newbot.check_workspace("nope", newbot.workspaces())
			assert.is_nil(none)
			assert.is_truthy(message:find("not a configured workspace", 1, true))
		end)

		it("refuses a directory that does not exist", function()
			local none, message = newbot.check_workspace("/no/such/dir", newbot.workspaces())
			assert.is_nil(none)
			assert.is_truthy(message:find("does not exist", 1, true))
		end)

		it("registers a directory no workspace covers, then creates the bot on it, then adds the goal", function()
			local dir = vim.fn.tempname() .. "/My Project"
			vim.fn.mkdir(dir, "p")
			replies["POST /api/workspaces"] = reply({ ok = true, name = "My-Project" })
			local result, field
			newbot.create({ name = "Release bot", goal = " Ship ", workspace = dir }, function(...)
				result, field = ...
			end)
			local order = {}
			for _, request in ipairs(requests) do
				table.insert(order, request.method .. " " .. request.path)
			end
			assert.are.same({
				"GET /api/workspaces",
				"POST /api/workspaces",
				"POST /api/agents",
				"PUT /api/members/release-bot/goals/long-term",
			}, order)
			assert.are.equal("My-Project", requests[2].json.name)
			assert.are.equal(vim.uv.fs_realpath(dir), requests[2].json.dir)
			assert.are.equal("My-Project", requests[3].json.workspace)
			assert.are.equal("Ship", requests[4].json.long_term)
			assert.are.equal("release-bot", result.bot.slug)
			assert.is_nil(result.goal)
			assert.is_nil(field)
			vim.fn.delete(vim.fn.fnamemodify(dir, ":h"), "rf")
		end)

		it("reuses the workspace that already covers a directory", function()
			local dir = vim.fn.tempname()
			vim.fn.mkdir(dir, "p")
			replies["GET /api/workspaces"] = reply({
				workspaces = { { name = "mine", path = vim.uv.fs_realpath(dir), is_default = false } },
			})
			newbot.load()
			newbot.create({ name = "x", goal = "", workspace = dir }, function() end)
			assert.are.equal("mine", requests[#requests].json.workspace)
			for _, request in ipairs(requests) do
				assert.are_not.equal("/api/workspaces", request.method == "POST" and request.path)
			end
			vim.fn.delete(dir, "rf")
		end)

		it("sends no goal request when there is no goal", function()
			newbot.create({ name = "Release bot", goal = "  ", workspace = "" }, function() end)
			for _, request in ipairs(requests) do
				assert.is_nil(request.path:find("goals", 1, true))
			end
			assert.is_nil(requests[#requests].json.workspace)
		end)

		it("blames the name when the gateway says it is taken", function()
			replies["POST /api/agents"] = reply(support.json_fixture("agent_exists_error.json"), 409)
			local result, field, message
			newbot.create({ name = "Release bot", goal = "", workspace = "" }, function(...)
				result, field, message = ...
			end)
			assert.is_nil(result)
			assert.are.equal("name", field)
			assert.are.equal("Agent 'release-bot' already exists", message)
		end)

		it("keeps the goal for the message box when it cannot be saved", function()
			replies["PUT /api/members/release-bot/goals/long-term"] = reply({ error = "owner authorization required" }, 403)
			local result
			newbot.create({ name = "Release bot", goal = "Ship", workspace = "" }, function(value)
				result = value
			end)
			assert.are.equal("Ship", result.goal)
			assert.are.equal("owner authorization required", result.goal_error)
			assert.are.equal("release-bot", result.bot.slug)
		end)
	end)

	describe("form", function()
		local ui, newbot, opened

		---@param field string
		---@return string
		local function footer(field)
			local config = vim.api.nvim_win_get_config(ui.form.wins[field])
			local text = {}
			for _, chunk in ipairs(config.footer or {}) do
				table.insert(text, chunk[1])
			end
			return vim.trim(table.concat(text))
		end

		---@param field string
		---@param value string
		local function type_in(field, value)
			vim.api.nvim_buf_set_lines(ui.form.bufs[field], 0, -1, false, vim.split(value, "\n", { plain = true }))
		end

		---@param lhs string
		---@param mode string
		local function press(lhs, mode)
			vim.fn.maparg(lhs, mode, false, true).callback()
		end

		before_each(function()
			ui = require("kcrew.ui.newbot")
			newbot = require("kcrew.core.newbot")
			replies["GET /api/workspaces"] = reply(support.json_fixture("workspaces_list.json"))
			replies["POST /api/agents"] = reply(support.json_fixture("agent_created.json"))
			replies["PUT /api/members/release-bot/goals/long-term"] = reply(support.json_fixture("goal_saved.json"))
			require("kcrew.core.bots").refresh = function(cb)
				cb({ { slug = "release-bot", name = "release-bot", display = "Release bot", state = "idle" } }, nil)
			end
			opened = {}
			require("kcrew.ui.chat").open = function(slug)
				table.insert(opened, "chat " .. slug)
			end
			require("kcrew.ui.input").open = function(slug, opts)
				table.insert(opened, "input " .. slug .. (opts and opts.draft and (" draft " .. opts.draft) or ""))
			end
		end)

		it("opens three labeled fields, the workspace filled in", function()
			ui.open({})
			assert.are.same({ "name", "goal", "workspace" }, ui.FIELDS)
			for _, field in ipairs(ui.FIELDS) do
				assert.is_true(vim.api.nvim_win_is_valid(ui.form.wins[field]))
			end
			assert.are.equal(ui.form.wins.name, vim.api.nvim_get_current_win())
			assert.are.equal(newbot.default_workspace(), ui.values().workspace)
			assert.are.equal("", ui.values().name)
			local title = vim.api.nvim_win_get_config(ui.form.wins.name).title[1][1]
			assert.is_truthy(title:find("Name", 1, true))
		end)

		it("moves between the fields and wraps", function()
			ui.open({})
			ui.move(1)
			assert.are.equal(ui.form.wins.goal, vim.api.nvim_get_current_win())
			press("<Tab>", "n")
			assert.are.equal(ui.form.wins.workspace, vim.api.nvim_get_current_win())
			press("<Tab>", "n")
			assert.are.equal(ui.form.wins.name, vim.api.nvim_get_current_win())
			press("<S-Tab>", "n")
			assert.are.equal(ui.form.wins.workspace, vim.api.nvim_get_current_win())
			press("<C-p>", "n")
			assert.are.equal(ui.form.wins.goal, vim.api.nvim_get_current_win())
		end)

		it("shows the error under the field, keeps the form and clears it when the field changes", function()
			ui.open({})
			press("<CR>", "n")
			assert.is_truthy(footer("name"):find("name is required", 1, true))
			assert.is_not_nil(ui.form)
			assert.are.equal(1, #requests)
			type_in("name", "Ada")
			vim.api.nvim_exec_autocmds("TextChanged", { buffer = ui.form.bufs.name })
			assert.are.equal("", footer("name"))
		end)

		it("shows the message of the gateway under the name when it is taken, values kept", function()
			replies["POST /api/agents"] = reply(support.json_fixture("agent_exists_error.json"), 409)
			ui.open({})
			type_in("name", "Release bot")
			type_in("goal", "Ship\nmonthly")
			type_in("workspace", "")
			ui.submit()
			assert.is_truthy(footer("name"):find("already exists", 1, true))
			assert.are.equal("Release bot", ui.values().name)
			assert.are.equal("Ship\nmonthly", ui.values().goal)
			assert.are.same({}, opened)
		end)

		it("shows a workspace that does not exist under the workspace field", function()
			ui.open({})
			type_in("name", "Ada")
			type_in("workspace", "/no/such/dir")
			ui.submit()
			assert.is_truthy(footer("workspace"):find("does not exist", 1, true))
		end)

		it("notifies and stays open for an error that belongs to no field", function()
			replies["POST /api/agents"] = reply({ error = "owner authorization required" }, 403)
			ui.open({})
			type_in("name", "Ada")
			type_in("workspace", "")
			ui.submit()
			assert.is_not_nil(ui.form)
			assert.are.equal("owner authorization required", notified[#notified].message)
			assert.are.equal("Ada", ui.values().name)
		end)

		it("creates the bot, closes and opens its chat and its box", function()
			ui.open({})
			type_in("name", "Release bot")
			type_in("goal", "Ship")
			type_in("workspace", "")
			press("<C-s>", "n")
			assert.is_nil(ui.form)
			assert.are.same({ "chat release-bot", "input release-bot" }, opened)
		end)

		it("puts the goal in the message box when it could not be saved", function()
			replies["PUT /api/members/release-bot/goals/long-term"] = reply({ error = "no" }, 403)
			ui.open({})
			type_in("name", "Release bot")
			type_in("goal", "Ship")
			type_in("workspace", "")
			ui.submit()
			assert.are.same({ "chat release-bot", "input release-bot draft Ship" }, opened)
		end)

		it("cancels with q or <Esc> and closes every window", function()
			ui.open({})
			local wins = vim.deepcopy(ui.form.wins)
			press("q", "n")
			assert.is_nil(ui.form)
			for _, win in pairs(wins) do
				assert.is_false(vim.api.nvim_win_is_valid(win))
			end
			ui.open({})
			press("<Esc>", "n")
			assert.is_nil(ui.form)
			assert.are.same({}, opened)
		end)

		it("leaves no window option behind in the other windows", function()
			local before = { vim.go.wrap, vim.go.linebreak, vim.go.winhighlight }
			ui.open({})
			ui.close()
			assert.are.same(before, { vim.go.wrap, vim.go.linebreak, vim.go.winhighlight })
		end)

		it("prefills the name given to :Kcrew new", function()
			require("kcrew").new_bot("Ada")
			assert.are.equal("Ada", ui.values().name)
		end)
	end)

	describe("entry points", function()
		it("adds New bot and New chat to the general menu, and <C-n> to the bots picker", function()
			local menus = require("kcrew.ui.menus")
			local labels = vim.tbl_map(
				function(item)
					return item.label
				end,
				helpers.pickable(menus.launcher_items({
					nav = { cycle = false, bots = 2, muted = false },
					bot = { slug = "a", display = "A" },
					file = false,
					diagnostics = false,
				}))
			)
			assert.are.same({ "Chat", "New bot", "New chat", "New chat…", "Bots", "Chats" }, vim.list_slice(labels, 1, 6))
			local picked = require("kcrew.ui.pickers").options({
				title = "Bots",
				open = function() end,
				menu = function() end,
				new = function() end,
				new_desc = "New bot",
				refresh = function() end,
			})
			assert.are.equal("kcrew_new", picked.win.input.keys["<C-n>"][1])
		end)

		it("lists both subcommands", function()
			assert.is_true(vim.tbl_contains(require("kcrew").SUBCOMMANDS, "new"))
			assert.is_true(vim.tbl_contains(require("kcrew").SUBCOMMANDS, "newchat"))
			assert.are.same({ "new", "newchat" }, require("kcrew").complete("new", "Kcrew new"))
		end)
	end)
end)
