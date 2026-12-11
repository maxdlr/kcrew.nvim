local M = {}

M.MAX_ITEMS = 50
M.SCAN_LIMIT = 5000
M.SCAN_DEPTH = 6

---@type table<string, boolean>
local SKIPPED = { [".git"] = true, node_modules = true }
local GIT = { "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard" }
local CLASSIFIED = 500

---@type { root: string, list: string[] }?
local cache = nil

---@param root string
---@return string[]
local function scan(root)
	local found = {}
	local walk = vim.fs.dir(root, {
		depth = M.SCAN_DEPTH,
		skip = function(dir)
			return not SKIPPED[vim.fs.basename(dir)]
		end,
	})
	for name, kind in walk do
		if kind == "file" then
			table.insert(found, name)
			if #found >= M.SCAN_LIMIT then
				break
			end
		end
	end
	return found
end

---@param root string
---@param result { code: integer, stdout: string? }?
---@return string[]
local function listing(root, result)
	if result and result.code == 0 and result.stdout then
		return vim.split(result.stdout, "\0", { plain = true, trimempty = true })
	end
	return scan(root)
end

---Reads the project files in the background, so that the first `@` finds them ready.
function M.load()
	local root = vim.fn.getcwd()
	local ok = pcall(vim.system, GIT, { cwd = root, text = true }, function(result)
		vim.schedule(function()
			cache = { root = root, list = listing(root, result) }
		end)
	end)
	if not ok then
		vim.schedule(function()
			cache = { root = root, list = scan(root) }
		end)
	end
end

---@return string[] Project files, relative to the working directory
function M.list()
	local root = vim.fn.getcwd()
	if cache and cache.root == root then
		return cache.list
	end
	local ok, result = pcall(function()
		return vim.system(GIT, { cwd = root, text = true }):wait(2000)
	end)
	cache = { root = root, list = listing(root, ok and result or nil) }
	return cache.list
end

function M.reset()
	cache = nil
end

---Files that match the typed text fuzzily, those whose own name matches first, never a denied one.
---@param query string
---@return string[]
function M.match(query)
	local deny = require("kcrew.config").get().send.deny
	local denied = require("kcrew.core.context").denied
	local ranked = M.list()
	if query ~= "" then
		ranked = vim.fn.matchfuzzy(ranked, query)
		local named, others = {}, {}
		for position, path in ipairs(ranked) do
			if position > CLASSIFIED then
				table.insert(others, path)
			elseif #vim.fn.matchfuzzy({ vim.fs.basename(path) }, query) > 0 then
				table.insert(named, path)
			else
				table.insert(others, path)
			end
		end
		ranked = vim.list_extend(named, others)
	end
	local matches = {}
	for _, path in ipairs(ranked) do
		if #matches >= M.MAX_ITEMS then
			break
		end
		if not denied(path, deny) then
			table.insert(matches, path)
		end
	end
	return matches
end

---@param query string
---@return table[] Completion items: `@path ` is inserted, the path alone is shown
function M.items(query)
	return vim.tbl_map(function(path)
		return { word = "@" .. path .. " ", abbr = path, menu = "file" }
	end, M.match(query))
end

return M
