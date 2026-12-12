local bots = require("kcrew.core.bots")
local members = require("kcrew.api.members")
local workspaces = require("kcrew.api.workspaces")

local M = {}

M.NAME_MAX = 500
M.WORKSPACE_NAME_MAX = 40

---@alias KcrewNewBotField "name"|"goal"|"workspace"

---@class KcrewNewBotValues
---@field name string
---@field goal string
---@field workspace string Empty: a workspace of the bot's own; a configured workspace name; or a directory

---@class KcrewNewBotResult
---@field bot KcrewBot? Nil when the roster could not be read again: the bot exists but cannot be opened from here
---@field goal string? The goal that could not be saved, for the user to send as a message
---@field goal_error string?
---@field warnings string[]

---@type KcrewWorkspace[]?
local known

---@type string?
local request_id

---@return string UUID v4: lets the gateway answer a repeated create with the bot it already made
local function new_request_id()
	local bytes = vim.uv.random(16)
	local hex = {}
	for index = 1, 16 do
		local byte = bytes and bytes:byte(index) or math.random(0, 255)
		if index == 7 then
			byte = byte % 16 + 0x40
		elseif index == 9 then
			byte = byte % 64 + 0x80
		end
		hex[index] = string.format("%02x", byte)
	end
	local all = table.concat(hex)
	return table.concat({ all:sub(1, 8), all:sub(9, 12), all:sub(13, 16), all:sub(17, 20), all:sub(21) }, "-")
end

---The directory a new bot starts in: the git root of the file on screen, else the working directory.
---@param buf integer?
---@return string
function M.default_workspace(buf)
	buf = buf or vim.api.nvim_get_current_buf()
	local file = vim.bo[buf].buftype == "" and vim.api.nvim_buf_get_name(buf) or ""
	if file ~= "" then
		local root = vim.fs.root(file, ".git")
		if root then
			return root
		end
	end
	return vim.fn.getcwd()
end

---@return KcrewWorkspace[] The workspaces the gateway listed when the form opened
function M.workspaces()
	return known or {}
end

---Reads the configured workspaces again and starts a new create: a repeat of the same form is one create.
---@param cb fun(list: KcrewWorkspace[]?, message: string?)?
function M.load(cb)
	request_id = new_request_id()
	workspaces.list(function(list, err)
		known = list
		if cb then
			cb(list, err and err.message or nil)
		end
	end)
end

---@param value string
---@return string? name Trimmed
---@return string? message
function M.check_name(value)
	local name = vim.trim(value)
	if name == "" then
		return nil, "A name is required."
	end
	if #name > M.NAME_MAX then
		return nil, "At most " .. M.NAME_MAX .. " characters."
	end
	if name:find("[%c]") then
		return nil, "No line break, tab or control character."
	end
	return name, nil
end

---@param dir string Absolute directory
---@param taken table<string, boolean>
---@return string name Valid workspace name, not in `taken`
local function workspace_name(dir, taken)
	local base = vim.fs.basename(dir):gsub("[^%w_-]", "-"):gsub("^[^%w]+", "")
	base = base:sub(1, M.WORKSPACE_NAME_MAX):gsub("[^%w]+$", "")
	if base == "" then
		base = "workspace"
	end
	local candidate, number = base, 1
	while taken[candidate] do
		number = number + 1
		candidate = base .. "-" .. number
	end
	return candidate
end

---@class KcrewWorkspaceChoice
---@field kind "own"|"named"|"directory"
---@field name string? Configured workspace to give the bot (`named`, or a `directory` that one already covers)
---@field dir string? Directory to register as a workspace first (`directory` no workspace covers)

---@param value string What the user typed in the Workspace field
---@param list KcrewWorkspace[]?
---@return KcrewWorkspaceChoice? choice
---@return string? message
function M.check_workspace(value, list)
	local text = vim.trim(value)
	if text == "" then
		return { kind = "own" }, nil
	end
	list = list or {}
	if not (text:find("/", 1, true) or text:sub(1, 1) == "~" or text:sub(1, 1) == ".") then
		for _, workspace in ipairs(list) do
			if workspace.name == text then
				return { kind = "named", name = text }, nil
			end
		end
		return nil, string.format("`%s` is not a configured workspace: type a directory, or <C-f> to choose.", text)
	end
	local dir = vim.fn.fnamemodify(vim.fs.normalize(text), ":p"):gsub("(.)/$", "%1")
	local stat = vim.uv.fs_stat(dir)
	if not stat or stat.type ~= "directory" then
		return nil, "This directory does not exist: " .. dir
	end
	dir = vim.uv.fs_realpath(dir) or dir
	for _, workspace in ipairs(list) do
		if workspace.path:sub(1, 1) == "/" and (vim.uv.fs_realpath(workspace.path) or workspace.path) == dir then
			return { kind = "directory", name = workspace.name, dir = dir }, nil
		end
	end
	return { kind = "directory", dir = dir }, nil
end

---@type table<string, KcrewNewBotField> Gateway codes that belong to one field
local FIELD_OF_CODE = {
	invalid_member_name = "name",
	credential_shaped_name = "name",
	agent_exists = "name",
	template_name_in_use = "name",
	invalid_workspace = "workspace",
}

---@param bot KcrewNewBot
---@param goal string
---@param cb fun(result: KcrewNewBotResult)
local function finish(bot, goal, warnings, cb)
	bots.refresh(function(list)
		local found
		for _, candidate in ipairs(list or {}) do
			if candidate.name == bot.name or (not found and candidate.slug == bot.name) then
				found = candidate
			end
		end
		---@type KcrewNewBotResult
		local result = { bot = found, warnings = warnings }
		if goal == "" or not found then
			result.goal = goal ~= "" and goal or nil
			return cb(result)
		end
		members.set_goal(found, goal, function(ok, err)
			if not ok then
				result.goal = goal
				result.goal_error = err and err.message or "the goal was not saved"
			end
			cb(result)
		end)
	end)
end

---Creates the bot, then its goal. A directory no workspace covers is registered as one first, since the gateway
---binds a bot to a workspace by name.
---@param values KcrewNewBotValues
---@param cb fun(result: KcrewNewBotResult?, field: KcrewNewBotField?, message: string?) On failure: the field to blame, when there is one
function M.create(values, cb)
	local name, name_error = M.check_name(values.name)
	if not name then
		return cb(nil, "name", name_error)
	end
	local choice, choice_error = M.check_workspace(values.workspace, known)
	if not choice then
		return cb(nil, "workspace", choice_error)
	end
	local goal = vim.trim(values.goal)

	local function create(workspace)
		members.create({ name = name, workspace = workspace, request_id = request_id }, function(bot, err, code)
			if not bot then
				return cb(nil, code and FIELD_OF_CODE[code] or nil, err and err.message or "the bot was not created")
			end
			finish(bot, goal, bot.warnings, function(result)
				cb(result)
			end)
		end)
	end

	if choice.kind ~= "directory" or choice.name then
		return create(choice.name)
	end
	local taken = {}
	for _, workspace in ipairs(known or {}) do
		taken[workspace.name] = true
	end
	local registered = workspace_name(choice.dir, taken)
	workspaces.create(registered, choice.dir, function(ok, err)
		if not ok then
			return cb(nil, "workspace", err and err.message or "the workspace was not created")
		end
		known = known or {}
		table.insert(known, { name = registered, path = choice.dir, is_default = false })
		create(registered)
	end)
end

function M.reset()
	known = nil
	request_id = nil
end

return M
