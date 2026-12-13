local bots = require("kcrew.core.bots")
local chats = require("kcrew.core.chats")

local M = {}

---@type table<integer, KcrewView>
M.views = {}

---@type table<string, integer>
M.buffers = {}

---@param name string
---@return string
function M.icon(name)
	return require("kcrew.ui.icons").get(name)
end

---@param buf integer
---@return KcrewView?
function M.view_of(buf)
	return M.views[buf]
end

---@param slug string
---@return string
function M.bot_name(slug)
	if chats.get(slug).conversation then
		return require("kcrew.core.sessions").title(slug) or slug
	end
	for _, bot in ipairs(bots.list()) do
		if bot.slug == slug then
			return bot.display
		end
	end
	return slug
end

---Forgets every view, in place: the other modules hold these tables.
function M.reset()
	for buf in pairs(M.views) do
		M.views[buf] = nil
	end
	for slug in pairs(M.buffers) do
		M.buffers[slug] = nil
	end
end

return M
