local M = {}

---@class KcrewRef
---@field path string As written in the message
---@field first integer
---@field last integer
---@field col integer 1-based start of the reference in the line
---@field end_col integer 1-based end, inclusive

local TOKEN = "[%w%._%-/~]+"

---@param line string
---@return KcrewRef[]
function M.extract(line)
	local refs = {}
	local position = 1
	while true do
		local start, finish, path, first, last = line:find("(" .. TOKEN .. "):(%d+)%-?(%d*)", position)
		if not start then
			break
		end
		position = finish + 1
		local is_url = path:sub(1, 2) == "//"
		if not is_url and path:find("%w") then
			local from = tonumber(first) or 0
			local to = tonumber(last) or from
			table.insert(refs, { path = path, first = from, last = math.max(to, from), col = start, end_col = finish })
		end
	end
	return refs
end

---@class KcrewMention
---@field col integer 0-based start of the `@`
---@field end_col integer 0-based end, excluded

---`@path` and `@path:12-30` written by the user or a bot: the `@` starts the line or follows a space, as for the completion.
---@param line string
---@return KcrewMention[]
function M.mentions(line)
	local found = {}
	local position = 1
	while true do
		local start, finish = line:find("@[^%s]+", position)
		if not start then
			break
		end
		position = finish + 1
		local previous = line:sub(start - 1, start - 1)
		if start == 1 or previous:match("%s") then
			local token = line:sub(start, finish):gsub("[%.,;:!?%)%]}'\"`]+$", "")
			if #token > 1 then
				table.insert(found, { col = start - 1, end_col = start - 1 + #token })
			end
		end
	end
	return found
end

local EXTENSIONS = {}
for ext in
	("lua md txt json jsonc toml yaml yml ts tsx js jsx mjs cjs py go rs sh zsh bash css scss html vim c h cpp hpp java rb sql lock conf ini"):gmatch(
		"%S+"
	)
do
	EXTENSIONS[ext] = true
end

---@param path string
---@return boolean
local function is_url(path)
	return path:find("^%a[%w+.%-]*://") ~= nil or path:sub(1, 2) == "//"
end

---@param path string
---@return boolean
local function path_like(path)
	if is_url(path) then
		return false
	end
	if path:find("/", 1, true) or path:sub(1, 1) == "~" then
		return path:find("%w") ~= nil
	end
	local extension = path:match("^[%w_%-]+.*%.(%a%w*)$")
	return extension ~= nil and EXTENSIONS[extension:lower()] == true
end

---A file path under the cursor in any written form: absolute, `~`, `./`, relative with a `/` or a known extension, with
---an optional `@`, an optional `:line`, `:line-line` or `:line:col`, inside backticks, quotes, parentheses or table pipes.
---@param line string
---@param col integer 1-based cursor column
---@return KcrewRef?
function M.at(line, col)
	local position = 1
	while true do
		local start, finish = line:find("[^%s`'\"()<>|{},;]+", position)
		if not start or start > col then
			return nil
		end
		position = finish + 1
		local token = line:sub(start, finish):gsub("[%.,;:!?%)%]]+$", "")
		local last_col = start + #token - 1
		if col <= last_col then
			local prefix = token:sub(1, 1) == "@" and 1 or 0
			local body = token:sub(prefix + 1)
			local path, first, last = body:match("^(.-):(%d+)%-(%d+)$")
			if not path then
				path, first = body:match("^(.-):(%d+):%d+$")
			end
			if not path then
				path, first = body:match("^(.-):(%d+)$")
			end
			local has_line = path ~= nil
			path = path or body
			local accepted = path_like(path) or (has_line and path:find("%w") ~= nil and not is_url(path))
			if accepted then
				local from = tonumber(first) or 0
				return {
					path = path,
					first = from,
					last = math.max(tonumber(last) or from, from),
					col = start,
					end_col = last_col,
				}
			end
			return nil
		end
	end
end

---@param path string
---@param root string Project root
---@return string? absolute Existing regular file; nil when refused
function M.resolve(path, root)
	if path == "" or path:find("[%c]") then
		return nil
	end
	local candidate
	if path:sub(1, 1) == "/" or path:sub(1, 1) == "~" then
		candidate = vim.fs.normalize(path)
	else
		candidate = vim.fs.normalize(vim.fs.joinpath(root, path))
		local base = vim.fs.normalize(root)
		if candidate ~= base and not vim.startswith(candidate, base .. "/") then
			return nil
		end
	end
	local stat = vim.uv.fs_stat(candidate)
	if not stat or stat.type ~= "file" then
		return nil
	end
	return candidate
end

return M
