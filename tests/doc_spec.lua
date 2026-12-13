local helpers = require("tests.helpers")

describe("doc/kcrew.txt", function()
	local doc

	before_each(function()
		helpers.unload({ "kcrew" })
		local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
		doc = table.concat(vim.fn.readfile(root .. "/doc/kcrew.txt"), "\n")
	end)

	it("documents every subcommand of :Kcrew", function()
		for _, name in ipairs(require("kcrew").SUBCOMMANDS) do
			assert.is_truthy(doc:find(":Kcrew " .. name, 1, true), "the help does not mention :Kcrew " .. name)
		end
	end)

	it("documents every highlight group", function()
		local highlights = require("kcrew.ui.highlights")
		local names = vim.tbl_keys(highlights.LINKS)
		vim.list_extend(names, highlights.DERIVED)
		for _, name in ipairs(names) do
			assert.is_truthy(doc:find("`" .. name .. "`", 1, true), "the help does not mention " .. name)
		end
	end)

	it("documents every option of the setup", function()
		for _, option in ipairs({
			"app.autostart",
			"app.start_timeout_ms",
			"kirocrew_bin",
			"gateway.port",
			"default_bot",
			"history.page",
			"chat.max_messages",
			"ui.info",
			"approval.confirm",
			"send.deny",
			"send.templates",
			"menu.border_color",
			"style.icons",
			"log.level",
		}) do
			assert.is_truthy(doc:find(option, 1, true), "the help does not mention " .. option)
		end
	end)

	it("keeps the lines of the help short enough for :help", function()
		for number, line in ipairs(vim.split(doc, "\n", { plain = true })) do
			assert.is_true(vim.fn.strdisplaywidth(line) <= 80, "line " .. number .. " is wider than 80 columns")
		end
	end)

	it("never mentions an AI tool of the personal installation", function()
		assert.is_nil(doc:lower():find("claude", 1, true))
	end)
end)
