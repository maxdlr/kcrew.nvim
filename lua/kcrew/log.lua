local M = {}

---@alias KcrewLogLevel "error"|"warn"|"info"|"debug"

local LEVELS = { error = 1, warn = 2, info = 3, debug = 4 }
local MAX_BYTES = 1024 * 1024

local PATTERNS = {
	{ "(Bearer%s+)[%w%-%._~%+/=]+", "%1<redacted>" },
	{ "(mc_token_%d+%s*=%s*)[^%s;,\"']+", "%1<redacted>" },
	{ "(mc_refresh_%d+%s*=%s*)[^%s;,\"']+", "%1<redacted>" },
	{ "([?&]token=)[^&%s\"']+", "%1<redacted>" },
	{ "(X%-Local%-Secret:%s*)[^\r\n]+", "%1<redacted>" },
}

---@type { level: KcrewLogLevel }
local state = { level = "warn" }

---@type string[]
local secrets = {}

---@param value string A live secret (token): masked everywhere from now on
function M.add_secret(value)
	if type(value) == "string" and #value >= 8 and not vim.tbl_contains(secrets, value) then
		table.insert(secrets, value)
	end
end

function M.clear_secrets()
	secrets = {}
end

---@param text string
---@return string
function M.redact(text)
	for _, rule in ipairs(PATTERNS) do
		text = text:gsub(rule[1], rule[2])
	end
	for _, secret in ipairs(secrets) do
		text = text:gsub(vim.pesc(secret), "<redacted>")
	end
	return text
end

---@return string
function M.path()
	return vim.fs.joinpath(vim.fn.stdpath("state"), "kcrew.log")
end

---@param opts { level: KcrewLogLevel }
function M.setup(opts)
	if opts and LEVELS[opts.level] then
		state.level = opts.level
	end
end

---@param path string
local function rotate(path)
	local stat = vim.uv.fs_stat(path)
	if stat and stat.size > MAX_BYTES then
		vim.uv.fs_rename(path, path .. ".1")
	end
end

---@param level KcrewLogLevel
---@param category string
---@param message string
---@return boolean written
function M.write(level, category, message)
	if LEVELS[level] > LEVELS[state.level] then
		return false
	end
	local path = M.path()
	vim.fn.mkdir(vim.fs.dirname(path), "p")
	rotate(path)
	local file = io.open(path, "a")
	if not file then
		return false
	end
	local line =
		string.format("%s %-5s [%s] %s\n", os.date("%Y-%m-%dT%H:%M:%S"), level:upper(), category, M.redact(message))
	file:write(line)
	file:close()
	return true
end

---@param category string
---@param message string
---@return boolean
function M.error(category, message)
	return M.write("error", category, message)
end

---@param category string
---@param message string
---@return boolean
function M.warn(category, message)
	return M.write("warn", category, message)
end

---@param category string
---@param message string Never message content: ids, states, counts
---@return boolean
function M.info(category, message)
	return M.write("info", category, message)
end

---@param category string
---@param message string
---@return boolean
function M.debug(category, message)
	return M.write("debug", category, message)
end

---@param category string
---@param text string Chat or tool content: written only at the `debug` level
---@return boolean
function M.content(category, text)
	if state.level ~= "debug" then
		return false
	end
	return M.write("debug", category, text)
end

return M
