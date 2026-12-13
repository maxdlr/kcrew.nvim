local notify = require("kcrew.notify").notify

local M = {}

---@class KcrewPickerSpec
---@field title string Title of the notifications
---@field open fun(item: table, split: boolean?) Opens the chat of the item
---@field menu fun(item: table) Opens the actions of the item
---@field new fun()
---@field new_desc string
---@field refresh fun(done: fun(list: any, message: string?))

---Closes the picker, then runs `fn` once it is gone.
---@param picker { close: fun(self: table) }
---@param fn fun()
local function after_close(picker, fn)
	picker:close()
	vim.schedule(fn)
end

---The `confirm`, `actions` and `win` of the bots and chats pickers: same keys, same behaviour.
---@param spec KcrewPickerSpec
---@return table
function M.options(spec)
	local function on_item(fn, close_empty)
		return function(picker, item)
			if item then
				after_close(picker, function()
					fn(item)
				end)
			elseif close_empty then
				picker:close()
			end
		end
	end
	local function keys(new_desc, modes)
		local function key(action, desc)
			return { action, mode = modes, desc = desc }
		end
		return {
			["<A-d>"] = key("kcrew_vsplit", "Open in a vertical split"),
			["<C-a>"] = key("kcrew_menu", "Actions"),
			["<C-n>"] = key("kcrew_new", new_desc),
			["<C-r>"] = key("kcrew_refresh", "Refresh"),
		}
	end
	local new_desc = spec.new_desc
	return {
		confirm = on_item(spec.open, true),
		actions = {
			kcrew_vsplit = on_item(function(item)
				spec.open(item, true)
			end),
			kcrew_menu = on_item(spec.menu),
			kcrew_new = function(picker)
				after_close(picker, spec.new)
			end,
			kcrew_refresh = function(picker)
				spec.refresh(function(_, message)
					if message then
						return notify(spec.title, message, vim.log.levels.WARN)
					end
					picker:find({ refresh = true })
				end)
			end,
		},
		win = {
			input = { keys = keys(new_desc, { "n", "i" }) },
			list = { keys = keys(new_desc) },
		},
	}
end

return M
