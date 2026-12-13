local notify = require("kcrew.notify").notify

---@class KcrewGatewayConfig
---@field port integer

---@class KcrewHistoryConfig
---@field page integer Messages fetched per page

---@class KcrewChatConfig
---@field markdown boolean Read the answers of the bots as markdown: aligned tables, highlighted code blocks
---@field layout "bubbles"|"flat" `bubbles`: your messages sit on the right, the bots' on the left; `flat`: everything on the left
---@field bubble_margin number Empty part, as a fraction of the window width, left of your messages in `bubbles` (0.1 to 0.6)
---@field poll_ms integer
---@field number boolean Line numbers in the left gutter of a conversation
---@field relativenumber boolean Relative numbers (with `number`, the current line shows its absolute number)
---@field signs boolean A colored mark in the gutter at the start of each message
---@field keys table<string, string> Chat buffer keys for actions by name (see `kcrew.actions`), e.g. `{ approve = "ga" }`
---@field max_messages integer Messages kept in a chat buffer and in memory (at least 5); older ones load by pages. 0 keeps everything

---@class KcrewUiConfig
---@field info "float"|"split" Where the informational views (dashboard, inspect, usage, artifact, details) open: one centered float, or a split

---@class KcrewInputConfig
---@field layout "float"|"split" The message box floats over the bottom of its chat window, or is a split under it
---@field window_keys boolean Ctrl-h/j/k/l move between windows in the message box (Ctrl-j then no longer makes a new line)
---@field image_dir string? Folder of the images pasted in the message box (default: `kcrew-images` in the OS temp folder)
---@field image_max_age_hours integer Pasted images older than this are deleted
---@field max_height integer The message box grows with the text up to this many lines, and goes back to its normal height after a send

---@class KcrewAppConfig
---@field autostart boolean Start the Kiro Crew app when a command needs the gateway and it is not running
---@field start_timeout_ms integer How long to wait for the gateway after starting the app

---@class KcrewApprovalConfig
---@field confirm string[] Lua patterns: a tool call that matches asks for a second confirmation before it is approved

---@class KcrewSendConfig
---@field deny string[] Globs on file or folder names (`dir/` for a folder) whose content is never sent to a bot
---@field templates { selection: string, file: string, diagnostics: string }

---@class KcrewNotifyConfig
---@field reply boolean
---@field approval boolean
---@field question boolean
---@field mute boolean

---@class KcrewStyleConfig
---@field icons "nerd"|"ascii" Glyph set: Nerd Font symbols or plain ASCII
---@field glyphs table<string, string> Replaces single glyphs of the menus and pickers by name (see `kcrew.ui.icons`)

---@class KcrewConfig
---@field kirocrew_bin string
---@field gateway KcrewGatewayConfig
---@field default_bot string?
---@field history KcrewHistoryConfig
---@field chat KcrewChatConfig
---@field ui KcrewUiConfig
---@field input KcrewInputConfig
---@field app KcrewAppConfig
---@field approval KcrewApprovalConfig
---@field send KcrewSendConfig
---@field notify KcrewNotifyConfig
---@field menu { border_color: string }
---@field style KcrewStyleConfig
---@field log { level: "error"|"warn"|"info"|"debug" }

---@class KcrewRule
---@field check fun(value: any): boolean
---@field expected string

local M = {}

---@type KcrewConfig
local defaults = {
	kirocrew_bin = "kirocrew",
	gateway = { port = 5476 },
	default_bot = nil,
	history = { page = 100 },
	chat = {
		markdown = true,
		layout = "bubbles",
		bubble_margin = 0.35,
		poll_ms = 1000,
		number = true,
		relativenumber = true,
		signs = true,
		keys = {},
		max_messages = 40,
	},
	ui = { info = "float" },
	input = { layout = "float", window_keys = true, image_dir = nil, image_max_age_hours = 24, max_height = 15 },
	app = { autostart = true, start_timeout_ms = 30000 },
	approval = {
		confirm = {
			"%f[%w]rm%s",
			"git%s+push",
			"git%s+reset%s+%-%-hard",
			"git%s+clean",
			"%f[%w]sudo%f[%W]",
			"%f[%w]mkfs",
			"%f[%w]dd%s+if=",
		},
	},
	send = {
		deny = {
			".env",
			".env.*",
			"*.pem",
			"*.key",
			"*.p12",
			"id_rsa*",
			"id_ed25519*",
			"credentials*",
			".netrc",
			".npmrc",
			".ssh/",
			".aws/",
			".gnupg/",
			"secrets/",
		},
		templates = {
			selection = "{file}:{lines}\n```{filetype}\n{selection}\n```\n",
			file = "@{file}\n",
			diagnostics = "Diagnostics for {file} (branch {branch}):\n{diagnostics}\n",
		},
	},
	notify = { reply = true, approval = true, question = true, mute = false },
	menu = { border_color = "#A1C7FF" },
	style = { icons = "nerd", glyphs = {} },
	log = { level = "warn" },
}

---@param name string
---@return KcrewRule
local function kind(name)
	return {
		check = function(value)
			return type(value) == name
		end,
		expected = name,
	}
end

---@return KcrewRule
local function text()
	return {
		check = function(value)
			return type(value) == "string" and value ~= ""
		end,
		expected = "non-empty string",
	}
end

---@param min integer
---@param max integer
---@return KcrewRule
local function integer(min, max)
	return {
		check = function(value)
			return type(value) == "number" and value % 1 == 0 and value >= min and value <= max
		end,
		expected = string.format("integer between %d and %d", min, max),
	}
end

---@param min number
---@param max number
---@return KcrewRule
local function fraction(min, max)
	return {
		check = function(value)
			return type(value) == "number" and value >= min and value <= max
		end,
		expected = string.format("number between %s and %s", min, max),
	}
end

---@param allowed string[]
---@return KcrewRule
local function one_of(allowed)
	return {
		check = function(value)
			return vim.tbl_contains(allowed, value)
		end,
		expected = "one of " .. table.concat(allowed, ", "),
	}
end

---@return KcrewRule
local function text_list()
	return {
		check = function(value)
			if type(value) ~= "table" then
				return false
			end
			for _, item in ipairs(value) do
				if type(item) ~= "string" or item == "" then
					return false
				end
			end
			return true
		end,
		expected = "list of non-empty strings",
	}
end

---@return KcrewRule
local function text_map()
	return {
		check = function(value)
			if type(value) ~= "table" then
				return false
			end
			for name, glyph in pairs(value) do
				if type(name) ~= "string" or type(glyph) ~= "string" then
					return false
				end
			end
			return true
		end,
		expected = "table of glyphs by name",
	}
end

---@return KcrewRule
local function key_map()
	return {
		check = function(value)
			if type(value) ~= "table" then
				return false
			end
			for name, lhs in pairs(value) do
				if type(name) ~= "string" or type(lhs) ~= "string" or lhs == "" then
					return false
				end
			end
			return true
		end,
		expected = "table of keys by action name",
	}
end

---@return KcrewRule
local function message_limit()
	return {
		check = function(value)
			return type(value) == "number" and value % 1 == 0 and (value == 0 or (value >= 5 and value <= 100000))
		end,
		expected = "0 (no limit) or an integer of at least 5",
	}
end

---@type table<string, KcrewRule>
local SCHEMA = {
	["app.autostart"] = kind("boolean"),
	["app.start_timeout_ms"] = integer(1000, 300000),
	["approval.confirm"] = text_list(),
	["send.deny"] = text_list(),
	["send.templates.selection"] = text(),
	["send.templates.file"] = text(),
	["send.templates.diagnostics"] = text(),
	kirocrew_bin = text(),
	["gateway.port"] = integer(1, 65535),
	default_bot = text(),
	["history.page"] = integer(1, 500),
	["chat.markdown"] = kind("boolean"),
	["chat.layout"] = one_of({ "bubbles", "flat" }),
	["chat.bubble_margin"] = fraction(0.1, 0.6),
	["chat.poll_ms"] = integer(250, 60000),
	["chat.number"] = kind("boolean"),
	["chat.relativenumber"] = kind("boolean"),
	["chat.signs"] = kind("boolean"),
	["chat.keys"] = key_map(),
	["chat.max_messages"] = message_limit(),
	["ui.info"] = one_of({ "float", "split" }),
	["input.layout"] = one_of({ "float", "split" }),
	["input.window_keys"] = kind("boolean"),
	["input.image_dir"] = text(),
	["input.image_max_age_hours"] = integer(1, 720),
	["input.max_height"] = integer(1, 100),
	["notify.reply"] = kind("boolean"),
	["notify.approval"] = kind("boolean"),
	["notify.question"] = kind("boolean"),
	["notify.mute"] = kind("boolean"),
	["menu.border_color"] = text(),
	["style.icons"] = one_of({ "nerd", "ascii" }),
	["style.glyphs"] = text_map(),
	["log.level"] = one_of({ "error", "warn", "info", "debug" }),
}

---@type table<string, boolean> Options that once existed: still accepted, with a warning
local REMOVED = {
	["chat.show_thinking"] = true,
	["chat.follow"] = true,
	["chat.fold_tools"] = true,
	["style.section_border_character"] = true,
	presence = true,
}

---@type table<string, boolean>
local GROUPS = {}
for path in pairs(SCHEMA) do
	local group = path:match("^(.*)%.[^.]+$")
	while group do
		GROUPS[group] = true
		group = group:match("^(.*)%.[^.]+$")
	end
end

---@type KcrewConfig
M.options = vim.deepcopy(defaults)

---@param value any
---@return string
local function show(value)
	if type(value) == "string" then
		return string.format("%q", value)
	end
	return tostring(value)
end

---@param input table
---@param prefix string
---@param clean table
---@param errors string[]
local function walk(input, prefix, clean, errors)
	for key, value in pairs(input) do
		local path = prefix .. tostring(key)
		local rule = SCHEMA[path]
		if rule then
			if rule.check(value) then
				clean[key] = value
			else
				table.insert(errors, string.format("`%s` must be %s, got %s", path, rule.expected, show(value)))
			end
		elseif GROUPS[path] then
			if type(value) == "table" then
				clean[key] = {}
				walk(value, path .. ".", clean[key], errors)
			else
				table.insert(errors, string.format("`%s` must be a table, got %s", path, show(value)))
			end
		elseif REMOVED[path] then
			table.insert(errors, string.format("option `%s` was removed and is ignored", path))
		else
			table.insert(errors, string.format("unknown option `%s`", path))
		end
	end
end

---@param opts table?
---@return string[] errors Messages already shown to the user; invalid entries fall back to the defaults
function M.setup(opts)
	local errors = {}
	if opts ~= nil and type(opts) ~= "table" then
		table.insert(errors, "`setup()` expects a table, got " .. show(opts))
		opts = nil
	end
	local merged = vim.tbl_deep_extend("force", vim.g.kcrew or {}, opts or {})
	local clean = {}
	walk(merged, "", clean, errors)
	M.options = vim.tbl_deep_extend("force", vim.deepcopy(defaults), clean)
	for _, message in ipairs(errors) do
		notify("Config", message, vim.log.levels.WARN)
	end
	return errors
end

---@return KcrewConfig
function M.get()
	return M.options
end

function M.reset()
	M.options = vim.deepcopy(defaults)
end

return M
