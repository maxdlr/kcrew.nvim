local M = {}

local system = vim.system

---@type table<string, string>
local found = {}

---@param name string
---@return string Absolute path of the program, searched on `$PATH` once: starting a program by its bare name searches the whole path each time, which takes 10 to 25 ms of the editor on a long `$PATH`. The name itself when it is not found.
function M.path(name)
	if name:find("/", 1, true) then
		return name
	end
	if not found[name] then
		local path = vim.fn.exepath(name)
		if path == "" then
			return name
		end
		found[name] = path
	end
	return found[name]
end

---`vim.system`, with the program given by its absolute path.
---@param cmd string[]
---@param opts vim.SystemOpts?
---@param on_exit fun(result: vim.SystemCompleted)?
---@return vim.SystemObj
function M.spawn(cmd, opts, on_exit)
	local resolved = vim.list_slice(cmd)
	resolved[1] = M.path(cmd[1])
	return system(resolved, opts, on_exit)
end

return M
