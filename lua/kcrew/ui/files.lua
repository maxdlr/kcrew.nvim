local M = {}

M.MAX_ITEMS = 50
M.SCAN_LIMIT = 5000
M.SCAN_DEPTH = 6

---@type table<string, boolean>
local SKIPPED = { [".git"] = true, node_modules = true }
local GIT = { "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard" }
local CLASSIFIED = 500

---Longest time (ms) a step of the listing keeps the editor busy before it hands control back.
local SLICE_MS = 4

---@type { root: string, list: string[] }?
local cache = nil

---@class KcrewFilesLoad
---@field root string
---@field waiters fun()[]

---@type KcrewFilesLoad?
local loading = nil

---Calls `step` again, after the events of the editor were handled, until it answers true.
---@param step fun(): boolean? Does a slice of the work; true when it is over
local function run_sliced(step)
	local function slice()
		if not step() then
			vim.schedule(slice)
		end
	end
	slice()
end

---@param started integer `vim.uv.hrtime()` when the slice began
---@return boolean
local function slice_over(started)
	return (vim.uv.hrtime() - started) / 1e6 >= SLICE_MS
end

---@param root string
---@param done fun(list: string[])
local function scan(root, done)
	local found = {}
	local walk = vim.fs.dir(root, {
		depth = M.SCAN_DEPTH,
		skip = function(dir)
			return not SKIPPED[vim.fs.basename(dir)]
		end,
	})
	run_sliced(function()
		local started = vim.uv.hrtime()
		while not slice_over(started) do
			local name, kind = walk()
			if not name then
				done(found)
				return true
			end
			if kind == "file" then
				table.insert(found, name)
				if #found >= M.SCAN_LIMIT then
					done(found)
					return true
				end
			end
		end
	end)
end

---@param output string NUL separated paths of `git ls-files -z`
---@param done fun(list: string[])
local function split_paths(output, done)
	local list, position = {}, 1
	run_sliced(function()
		local started = vim.uv.hrtime()
		while not slice_over(started) do
			local stop = output:find("\0", position, true)
			if not stop then
				if position <= #output then
					table.insert(list, output:sub(position))
				end
				done(list)
				return true
			end
			if stop > position then
				table.insert(list, output:sub(position, stop - 1))
			end
			position = stop + 1
		end
	end)
end

---@param current KcrewFilesLoad
---@param list string[]
local function finish(current, list)
	if loading ~= current then
		return
	end
	loading = nil
	cache = { root = current.root, list = list }
	for _, waiter in ipairs(current.waiters) do
		pcall(waiter)
	end
end

---@return boolean Whether the files of the working directory are known
function M.ready()
	return cache ~= nil and cache.root == vim.fn.getcwd()
end

---Reads the project files in the background, so that the first `@` finds them ready. Nothing waits for it, and
---the files already known stay usable meanwhile.
function M.load()
	local root = vim.fn.getcwd()
	if loading and loading.root == root then
		return
	end
	local current = { root = root, waiters = {} }
	loading = current
	local function fallback()
		scan(root, function(list)
			finish(current, list)
		end)
	end
	local git = vim.list_slice(GIT)
	git[1] = require("kcrew.exe").path(git[1])
	local ok = pcall(vim.system, git, { cwd = root, text = true }, function(result)
		vim.schedule(function()
			if result.code == 0 and result.stdout then
				split_paths(result.stdout, function(list)
					finish(current, list)
				end)
			else
				fallback()
			end
		end)
	end)
	if not ok then
		vim.schedule(fallback)
	end
end

---Calls `cb` once the files are known: at once when they already are.
---@param cb fun()
function M.when_ready(cb)
	if M.ready() then
		return cb()
	end
	M.load()
	if loading then
		table.insert(loading.waiters, cb)
	end
end

---@return string[] Project files, relative to the working directory; empty until they are read
function M.list()
	if M.ready() then
		return cache and cache.list or {}
	end
	M.load()
	return {}
end

function M.reset()
	cache, loading = nil, nil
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
