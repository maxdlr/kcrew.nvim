---Chat actions by name, for mappings of your own: `require("kcrew").actions.approve()`, `<Plug>(kcrew-approve)`
---or the `chat.keys` option. They act on the chat of the current buffer. Every one is also in the `<CR>` menu.
---@class KcrewActions
local M = {}

---@type string[]
M.NAMES = { "approve", "always_allow", "refuse", "answer", "dismiss", "decline_card", "refs_quickfix", "load_more" }

for _, name in ipairs(M.NAMES) do
	M[name] = function()
		require("kcrew.ui.chat.keymaps").run(name)
	end
end

return M
