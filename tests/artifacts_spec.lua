local helpers = require("tests.helpers")
local support = require("tests.support")

describe("kcrew.api.artifacts", function()
	local api, client, requests, reply

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		api = require("kcrew.api.artifacts")
		client = require("kcrew.gateway.client")
		requests, reply = {}, {}
		client.request = function(opts, cb)
			table.insert(requests, opts)
			cb(reply.response, reply.err)
		end
	end)

	it("reads a time as the store writes it, with or without an offset", function()
		assert.are.equal(1796981415, api.parse_time("2026-12-11T09:30:15.123456+00:00"))
		assert.are.equal(1796981415, api.parse_time("2026-12-11T10:30:15+01:00"))
		assert.are.equal(0, api.parse_time("1970-01-01T00:00:00+00:00"))
		assert.is_nil(api.parse_time("yesterday"))
		assert.is_nil(api.parse_time(nil))
	end)

	it("lists the artifacts with their kind, version, pin and age", function()
		local list = api.decode_list(support.json_fixture("artifacts_list.json"))
		assert.are.equal(3, #list)
		assert.are.same(
			{ "weekly-report", "Weekly report", "markdown", 3, true, 1796981415 },
			{ list[1].slug, list[1].name, list[1].kind, list[1].version, list[1].pinned, list[1].updated }
		)
		assert.are.same({ "report" }, list[1].tags)
		assert.are.equal("Mate", list[1].session_title)
		assert.is_false(list[2].pinned)
	end)

	it("tolerates a row that is not an artifact and a payload of the wrong shape", function()
		local list = api.decode_list({ artifacts = { "x", { slug = "" }, { slug = "a" } } })
		assert.are.equal(1, #list)
		assert.are.equal("a", list[1].name)
		assert.are.equal("widget", list[1].kind)
		local value, err = api.decode_list("nope")
		assert.is_nil(value)
		assert.are.equal("E_PROTOCOL", err.code)
	end)

	it("reads the content of one artifact", function()
		local body = api.decode_body(support.json_fixture("artifact_markdown.json"))
		assert.are.equal("markdown", body.kind)
		assert.is_truthy(body.content:find("shipped the example", 1, true))
		assert.is_false(body.redacted)
		assert.is_true(api.decode_body({ slug = "a", content_redacted = true }).redacted)
	end)

	it("only reads: a GET of the list and of one artifact, the name encoded", function()
		reply.response = { status = 200, json = support.json_fixture("artifact_markdown.json"), headers = {} }
		api.get("weekly report", function() end)
		assert.are.same(
			{ "GET", "/api/artifacts/weekly%20report", "cookie" },
			{ requests[1].method, requests[1].path, requests[1].auth }
		)
		reply.response = { status = 200, json = support.json_fixture("artifacts_list.json"), headers = {} }
		api.list(function() end)
		assert.are.same({ "GET", "/api/artifacts" }, { requests[2].method, requests[2].path })
	end)

	it("refuses a name that would reach another route, without a request", function()
		local got
		for _, name in ipairs({ "", "a/versions", "..", "." }) do
			got = nil
			api.get(name, function(_, err)
				got = err
			end)
			support.wait(function()
				return got ~= nil
			end)
			assert.are.equal("E_PROTOCOL", got.code)
		end
		assert.are.equal(0, #requests)
	end)

	it("says what the gateway answered", function()
		reply.response = { status = 404, json = { code = "not_found" }, headers = {} }
		local failed
		api.get("x", function(_, err)
			failed = err
		end)
		assert.is_truthy(failed.message:find("HTTP 404 (not_found)", 1, true))
	end)
end)

describe("kcrew.core.artifacts", function()
	local core, api, calls, ready

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		core = require("kcrew.core.artifacts")
		api = require("kcrew.api.artifacts")
		core.reset()
		calls = 0
		ready = {}
		api.get = function(_, cb)
			calls = calls + 1
			table.insert(ready, function()
				cb(api.decode_body(support.json_fixture("artifact_markdown.json")), nil)
			end)
		end
		require("kcrew.core.connection").ensure = function(cb)
			cb(true)
		end
		api.list = function(cb)
			cb(api.decode_list(support.json_fixture("artifacts_list.json")), nil)
		end
	end)

	it("keeps an artifact for the chats of the bot that saved it", function()
		local list = api.decode_list(support.json_fixture("artifacts_list.json"))
		assert.is_true(core.belongs(list[1], "mate", nil))
		assert.is_true(core.belongs(list[2], "mate", "chat-1-2"))
		assert.is_false(core.belongs(list[2], "mate", nil))
		assert.is_false(core.belongs(list[3], "mate", "chat-1-2"))
		assert.is_false(core.belongs(list[1], "other", nil))
	end)

	it("knows which kinds hold text", function()
		local list = api.decode_list(support.json_fixture("artifacts_list.json"))
		assert.is_true(core.is_text(list[1]))
		assert.is_true(core.is_text(list[2]))
		assert.is_false(core.is_text(list[3]))
	end)

	it("asks the gateway once for the content, however many readers wait, then never again", function()
		core.refresh(function() end)
		local artifact = core.find("weekly-report")
		local got = {}
		core.content(artifact, function(body)
			table.insert(got, body)
		end)
		core.content(artifact, function(body)
			table.insert(got, body)
		end)
		assert.are.equal(1, calls)
		ready[1]()
		assert.are.equal(2, #got)
		core.content(artifact, function(body)
			table.insert(got, body)
		end)
		assert.are.equal(3, #got)
		assert.are.equal(1, calls)
		assert.is_truthy(core.cached(artifact))
	end)

	it("opens the chat that saved the artifact in the app, else only the app", function()
		local app = require("kcrew.api.app")
		local opened
		app.open_url = function(url)
			opened = url
			return {}
		end
		core.refresh(function() end)
		local done
		core.open_in_app(core.find("weekly-report"), function(ok)
			done = ok
		end)
		support.wait(function()
			return done ~= nil
		end)
		assert.are.equal("kirocrew://chat?sid=member-mate.memory-member-mate-00000000000000000000000000000065", opened)
		local launched
		app.launch = function(cb)
			launched = true
			cb(true)
		end
		core.open_in_app(core.find("logo"), function() end)
		assert.is_true(launched)
	end)
end)

describe("kcrew.api.app open_session", function()
	it("refuses a key the app would refuse", function()
		helpers.unload({ "kcrew" })
		local app = require("kcrew.api.app")
		app.open_url = function()
			error("must not open")
		end
		for _, key in ipairs({ "", "-x", "a b", "a/b", string.rep("a", 201) }) do
			local got
			app.open_session(key, function(_, err)
				got = err
			end)
			support.wait(function()
				return got ~= nil
			end)
			assert.are.equal("E_PROTOCOL", got.code)
		end
	end)
end)

describe("kcrew.ui.artifacts", function()
	local ui, core, api, notified, restore, gets

	before_each(function()
		helpers.unload({ "kcrew" })
		vim.g.loaded_kcrew = nil
		pcall(vim.api.nvim_del_user_command, "Kcrew")
		vim.cmd("runtime plugin/kcrew.lua")
		require("kcrew.config").reset()
		ui = require("kcrew.ui.artifacts")
		core = require("kcrew.core.artifacts")
		api = require("kcrew.api.artifacts")
		core.reset()
		gets = {}
		require("kcrew.core.connection").ensure = function(cb)
			cb(true)
		end
		api.list = function(cb)
			cb(api.decode_list(support.json_fixture("artifacts_list.json")), nil)
		end
		api.get = function(slug, cb)
			table.insert(gets, slug)
			local body = api.decode_body(support.json_fixture("artifact_markdown.json"))
			if slug == "release-board" then
				body.kind, body.content = "widget", "<div>hi</div>"
			elseif slug == "logo" then
				body.kind, body.content = "image", nil
			end
			cb(body, nil)
		end
		notified, restore = helpers.capture_notifications()
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		restore()
		package.loaded["snacks"] = nil
		vim.cmd("silent! %bwipeout!")
	end)

	it("parses its own buffer names", function()
		assert.are.equal("weekly-report", ui.parse("kcrew://artifact/weekly-report"))
		assert.is_nil(ui.parse("kcrew://artifact/a/b"))
		assert.is_nil(ui.parse("kcrew://bot/mate"))
		assert.are.equal("kcrew://artifact/x", ui.uri("x"))
	end)

	it("opens markdown read-only in kcrew://artifact/<slug>, with the facts above the text", function()
		ui.open("weekly-report")
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "# Weekly report"
		end)
		assert.are.equal("kcrew://artifact/weekly-report", vim.api.nvim_buf_get_name(buf):match("kcrew://artifact/%S+"))
		assert.are.equal("markdown", vim.bo[buf].filetype)
		assert.is_false(vim.bo[buf].modifiable)
		assert.is_false(vim.bo[buf].modified)
		local marks = vim.api.nvim_buf_get_extmarks(buf, ui.NAMESPACE, 0, -1, { details = true })
		local text = vim.inspect(marks[1][4].virt_lines)
		assert.is_truthy(text:find("markdown · v3", 1, true))
		assert.is_truthy(text:find("pinned", 1, true))
	end)

	it("shows html as its source with a note, and says an image has no text", function()
		ui.open("release-board")
		local buf = vim.api.nvim_get_current_buf()
		support.wait(function()
			return vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "<div>hi</div>"
		end)
		assert.are.equal("html", vim.bo[buf].filetype)
		local marks = vim.api.nvim_buf_get_extmarks(buf, ui.NAMESPACE, 0, -1, { details = true })
		assert.is_truthy(vim.inspect(marks[1][4].virt_lines):find("Shown as source", 1, true))
		ui.open("logo")
		local image = vim.api.nvim_get_current_buf()
		support.wait(function()
			return #vim.api.nvim_buf_get_extmarks(image, ui.NAMESPACE, 0, -1, {}) > 0
		end)
		local details = vim.api.nvim_buf_get_extmarks(image, ui.NAMESPACE, 0, -1, { details = true })
		assert.is_truthy(vim.inspect(details[1][4].virt_lines):find("No text to show", 1, true))
	end)

	it("has no key to edit or delete: R, go and q only", function()
		ui.open("weekly-report")
		local buf = vim.api.nvim_get_current_buf()
		local mapped = {}
		for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
			mapped[map.lhs] = true
		end
		assert.is_true(mapped.R and mapped.go and mapped.q)
		assert.is_false(vim.bo[buf].modifiable)
	end)

	it("lists the artifacts of a bot only, newest first as the gateway sends them", function()
		local opts
		package.loaded["snacks"] = {
			picker = function(given)
				opts = given
			end,
		}
		core.refresh(function() end)
		ui.picker("mate")
		local items = opts.finder()
		assert.are.equal(1, #items)
		assert.are.equal("weekly-report", items[1].artifact.slug)
		assert.is_truthy(items[1].text:find("markdown", 1, true))
		ui.picker(nil)
		assert.are.equal(3, #opts.finder())
	end)

	it("draws a row with the pin, the name, the kind and the age", function()
		core.refresh(function() end)
		local item = ui.to_items(core.all())[1]
		ui.now = function()
			return 1796981415 + 3600
		end
		local row = table.concat(vim.tbl_map(function(part)
			return part[1]
		end, ui.format(item)))
		assert.is_truthy(row:find("Weekly report", 1, true))
		assert.is_truthy(row:find("markdown", 1, true))
		assert.is_truthy(row:find("1 h", 1, true))
		ui.now = os.time
	end)

	it("reads the content of the artifact under the cursor once, after a delay, and never per keystroke", function()
		core.refresh(function() end)
		ui.PREVIEW_DELAY_MS = 0
		local item = ui.to_items(core.all())[1]
		local buf = vim.api.nvim_create_buf(false, true)
		local shown = {}
		local ctx = {
			item = item,
			buf = buf,
			picker = {
				current = function()
					return item
				end,
			},
			preview = {
				reset = function() end,
				minimal = function() end,
				wo = function() end,
				set_title = function() end,
				set_lines = function(_, lines)
					shown = lines
				end,
			},
		}
		local preview_fn
		package.loaded["snacks"] = {
			picker = function(opts)
				preview_fn = opts.preview
			end,
		}
		ui.picker(nil)
		preview_fn(ctx)
		assert.is_truthy(vim.tbl_contains(shown, "Reading…"))
		preview_fn(ctx)
		support.wait(function()
			return vim.tbl_contains(shown, "- shipped the example")
		end)
		preview_fn(ctx)
		assert.are.equal(1, #gets)
		ui.PREVIEW_DELAY_MS = 150
	end)

	it("does not read anything for a kind that has no text", function()
		core.refresh(function() end)
		local out, pending = ui.preview(core.find("logo"))
		assert.is_false(pending)
		assert.is_truthy(vim.tbl_contains(out.lines, "No text to show for this kind: open it in the app."))
		assert.are.equal(0, #gets)
	end)

	it("lists through :Kcrew artifacts, for one bot when it is named", function()
		local opened
		ui.open_list = function(slug)
			opened = slug or "all"
		end
		require("kcrew.core.starter").ensure = function(cb)
			cb()
		end
		vim.cmd("Kcrew artifacts mate")
		assert.are.equal("mate", opened)
	end)
end)
