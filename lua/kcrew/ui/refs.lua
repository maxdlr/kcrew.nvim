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

---@param line string
---@param col integer 1-based cursor column
---@return KcrewRef?
function M.at(line, col)
	for _, ref in ipairs(M.extract(line)) do
		if col >= ref.col and col <= ref.end_col then
			return ref
		end
	end
	return nil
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
