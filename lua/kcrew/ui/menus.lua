local bots = require("kcrew.core.bots")
local notify = require("kcrew.notify").notify

local M = {}

---@param slug string
function M.copy_slug(slug)
	vim.fn.setreg('"', slug)
	pcall(vim.fn.setreg, "+", slug)
	notify("Bots", string.format("Copied `%s`", slug), vim.log.levels.INFO)
end

---@param bot KcrewBot
---@return table[] items honcho menu items
function M.items(bot)
	return {
		{
			label = "Open in the app",
			desc = "kirocrew open",
			disabled = not bot.slot_key and "no chat yet: open it once in the app" or false,
			action = function()
				bots.open_in_app(bot, function(_, message)
					if message then
						notify("Bots", message, vim.log.levels.WARN)
					end
				end)
			end,
		},
		{
			label = "Copy the slug",
			desc = bot.slug,
			action = function()
				M.copy_slug(bot.slug)
			end,
		},
	}
end

---@param bot KcrewBot
function M.open(bot)
	require("honcho").menu(bot.display, M.items(bot))
end

return M
