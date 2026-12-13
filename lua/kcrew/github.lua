local M = {}

---@return table? prs.hover, nil when prs.nvim is not installed
local function hover()
	local ok, mod = pcall(require, "prs.hover")
	return ok and mod or nil
end

---@return boolean
function M.available()
	return hover() ~= nil
end

---@param url string?
---@return string? repo owner/name
---@return integer? number
function M.parse(url)
	local h = hover()
	if h and url then
		return h.parse_url(url)
	end
end

---Opens the pull request in a prs.nvim buffer, in a vertical split right of the current window.
---@param repo string
---@param number integer
function M.open(repo, number)
	require("prs.view").open(repo, number, { win = vim.api.nvim_get_current_win(), split = true })
end

---Shows the prs.nvim preview of the pull request.
---@param repo string
---@param number integer
function M.show(repo, number)
	require("prs.hover").show(repo, number)
end

return M
