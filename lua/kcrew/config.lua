local notify = require("kcrew.notify").notify

---@class KcrewGatewayConfig
---@field port integer

---@class KcrewHistoryConfig
---@field page integer Messages fetched per page

---@class KcrewChatConfig
---@field fold_tools boolean
---@field show_thinking boolean
---@field follow "auto"|"always"|"never"
---@field poll_ms integer

---@class KcrewNotifyConfig
---@field reply boolean
---@field approval boolean
---@field question boolean
---@field mute boolean

---@class KcrewStyleConfig
---@field section_border_character string
---@field icons "nerd"|"ascii"

---@class KcrewConfig
---@field kirocrew_bin string
---@field gateway KcrewGatewayConfig
---@field default_bot string?
---@field history KcrewHistoryConfig
---@field chat KcrewChatConfig
---@field notify KcrewNotifyConfig
---@field presence boolean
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
		fold_tools = true,
		show_thinking = false,
		follow = "auto",
		poll_ms = 1000,
	},
	notify = { reply = true, approval = true, question = true, mute = false },
	presence = false,
	menu = { border_color = "#A1C7FF" },
	style = { section_border_character = "▌ ", icons = "nerd" },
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

---@type table<string, KcrewRule>
local SCHEMA = {
	kirocrew_bin = text(),
	["gateway.port"] = integer(1, 65535),
	default_bot = text(),
	["history.page"] = integer(1, 500),
	["chat.fold_tools"] = kind("boolean"),
	["chat.show_thinking"] = kind("boolean"),
	["chat.follow"] = one_of({ "auto", "always", "never" }),
	["chat.poll_ms"] = integer(250, 60000),
	["notify.reply"] = kind("boolean"),
	["notify.approval"] = kind("boolean"),
	["notify.question"] = kind("boolean"),
	["notify.mute"] = kind("boolean"),
	presence = kind("boolean"),
	["menu.border_color"] = text(),
	["style.section_border_character"] = text(),
	["style.icons"] = one_of({ "nerd", "ascii" }),
	["log.level"] = one_of({ "error", "warn", "info", "debug" }),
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
