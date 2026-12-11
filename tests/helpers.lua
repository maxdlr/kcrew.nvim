local M = {}

---@return table[] notified
---@return fun() restore
function M.capture_notifications()
	local notified = {}
	local original = vim.notify
	vim.notify = function(message, level, opts)
		table.insert(notified, { message = message, level = level, title = opts and opts.title })
	end
	return notified, function()
		vim.notify = original
	end
end

---@param items table[] Items given to honcho
---@return table[] The items that can be picked: the separators are left out
function M.pickable(items)
	return vim.tbl_filter(function(item)
		return item.action ~= false
	end, items)
end

---@param modules string[]
function M.unload(modules)
	for name in pairs(package.loaded) do
		for _, prefix in ipairs(modules) do
			if name == prefix or vim.startswith(name, prefix .. ".") then
				package.loaded[name] = nil
			end
		end
	end
end

---@param result { code: integer, stdout: string?, stderr: string? }
---@return vim.SystemObj
function M.fake_system_result(result)
	return {
		wait = function()
			return { code = result.code, stdout = result.stdout or "", stderr = result.stderr or "" }
		end,
	} --[[@as vim.SystemObj]]
end

return M
