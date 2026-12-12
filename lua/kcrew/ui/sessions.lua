local chats = require("kcrew.core.chats")
local icons = require("kcrew.ui.icons")
local notify = require("kcrew.notify").notify
local sessions = require("kcrew.core.sessions")
local sessions_api = require("kcrew.api.sessions")

local M = {}

---@param key string
---@param opts { split: boolean? }?
function M.open(key, opts)
	require("kcrew.ui.chat").open_conversation(key, opts)
end

---@param message string?
---@return boolean True when there was an error (already shown)
local function failed(message)
	if message then
		notify("Chats", message, vim.log.levels.WARN)
		return true
	end
	return false
end

---@param agent KcrewAgent?
---@param title string?
local function create(agent, title)
	sessions.create({
		title = title,
		agent = agent and agent.name or nil,
		agent_kind = agent and agent.kind or nil,
	}, function(session, message)
		if failed(message) or not session then
			return
		end
		M.open(session.key)
	end)
end

---@param agents KcrewAgent[]
---@return table[] honcho items: the default agent first, then the others
function M.agent_items(agents)
	local items = {
		{
			label = "Default agent",
			desc = "what the gateway picks",
			icon = icons.get("agent"),
			action = function()
				M.ask_title(nil)
			end,
		},
	}
	if #agents > 0 then
		table.insert(items, require("kcrew.ui.menus").separator())
	end
	for _, agent in ipairs(agents) do
		table.insert(items, {
			label = agent.display,
			desc = agent.description ~= "" and agent.description or agent.kind,
			icon = icons.get(agent.kind == "member" and "bots" or "agent"),
			action = function()
				M.ask_title(agent)
			end,
		})
	end
	return items
end

---@param agent KcrewAgent?
function M.ask_title(agent)
	vim.ui.input({ prompt = "Title (optional): " }, function(title)
		if title ~= nil then
			create(agent, vim.trim(title))
		end
	end)
end

---A conversation on the default agent, with no title: opened with its message box focused.
function M.quick()
	sessions.create({}, function(session, message)
		if failed(message) or not session then
			return
		end
		M.open(session.key)
		require("kcrew.ui.input").open(session.key)
	end)
end

function M.new()
	sessions_api.agents(function(agents, err)
		if failed(err and err.message) or not agents then
			return
		end
		require("honcho").menu("New chat · agent", M.agent_items(agents))
	end)
end

---@param key string
function M.rename(key)
	vim.ui.input({ prompt = "Rename: ", default = sessions.title(key) or "" }, function(title)
		title = title and vim.trim(title) or ""
		if title == "" then
			return
		end
		sessions.rename(key, title, function(_, message)
			failed(message)
		end)
	end)
end

---@param models KcrewModel[]
---@param current string
---@param pick fun(model: KcrewModel)
---@return table[]
function M.model_items(models, current, pick)
	local items = {}
	for _, model in ipairs(models) do
		table.insert(items, {
			label = model.display,
			desc = model.name == current and "current" or model.description,
			icon = icons.get(model.name == current and "keep" or "model"),
			color = model.name == current and "accent" or nil,
			action = function()
				pick(model)
			end,
		})
	end
	return items
end

---@param key string
function M.choose_model(key)
	sessions_api.models(function(models, err)
		if failed(err and err.message) or not models then
			return
		end
		local current = sessions.get(key) and sessions.get(key).model or ""
		require("honcho").menu(
			"Change the model",
			M.model_items(models, current, function(model)
				sessions.set_model(key, model.name, function(deferred, message)
					if failed(message) then
						return
					end
					notify(
						"Chats",
						deferred and ("Model " .. model.display .. " applies after the running turn")
							or ("Model: " .. model.display),
						vim.log.levels.INFO
					)
				end)
			end)
		)
	end)
end

---@param key string
---@param message_id string? Message to fork at; nil forks the whole conversation
function M.fork(key, message_id)
	sessions.fork(key, message_id, function(fork, message)
		if failed(message) or not fork then
			return
		end
		notify("Chats", string.format("Forked: %s (%d messages)", fork.title, fork.messages), vim.log.levels.INFO)
		M.open(fork.key)
	end)
end

---@param key string
function M.close(key)
	sessions.close_preview(key, function(workers, message)
		if failed(message) or not workers then
			return
		end
		local detail = workers > 0 and string.format("%d running worker(s) will be closed too", workers)
			or "the history is kept"
		require("honcho").menu("Close this conversation?", {
			{ label = "Cancel", desc = "nothing is closed", icon = icons.get("cancel"), action = function() end },
			{
				label = "Close the conversation",
				desc = detail,
				icon = icons.get("close"),
				color = "danger",
				action = function()
					sessions.close(key, function(ok, close_message)
						if failed(close_message) or not ok then
							return
						end
						notify("Chats", "Closed. `:Kcrew resume` reopens it.", vim.log.levels.INFO)
					end)
				end,
			},
		})
	end)
end

function M.resume()
	sessions.resume(function(closed, message)
		if failed(message) or not closed then
			return
		end
		M.open(closed.key)
	end)
end

---@param session KcrewSession
---@return table[] honcho items for one conversation of the picker
function M.menu_items(session)
	local key = session.key
	return {
		{
			label = "Open",
			desc = session.title,
			icon = icons.get("chat"),
			color = "accent",
			action = function()
				M.open(key)
			end,
		},
		require("kcrew.ui.menus").separator(),
		{
			label = "Rename",
			icon = icons.get("rename"),
			action = function()
				M.rename(key)
			end,
		},
		{
			label = "Change the model",
			desc = session.model ~= "" and session.model or nil,
			icon = icons.get("model"),
			action = function()
				M.choose_model(key)
			end,
		},
		{
			label = "Fork the conversation",
			desc = "a copy to explore from",
			icon = icons.get("fork"),
			action = function()
				M.fork(key, nil)
			end,
		},
		require("kcrew.ui.menus").separator(),
		{
			label = "Close",
			desc = "asks for confirmation",
			icon = icons.get("close"),
			color = "danger",
			action = function()
				M.close(key)
			end,
		},
	}
end

---@param hit KcrewSearchHit
---@return table[] segments
function M.format_hit(hit)
	local who = hit.role == "user" and "You" or "Bot"
	local when = hit.ts and os.date("%m-%d %H:%M", hit.ts) or ""
	return {
		{ string.format("%-4s ", who), hit.role == "user" and "KcrewUser" or "KcrewBot" },
		{ when .. "  ", "KcrewBotDim" },
		{ (hit.snippet:gsub("%s+", " ")), "" },
	}
end

---@param slug string Id of the chat that is searched
---@param hits KcrewSearchHit[]
local function show_hits(slug, hits)
	require("snacks").picker({
		title = "Kcrew · Search",
		layout = { preset = "select", layout = { width = 0.7, min_width = 80, max_width = 140 } },
		finder = function()
			local items = {}
			for position, hit in ipairs(hits) do
				table.insert(items, { text = hit.snippet, idx = position, hit = hit })
			end
			return items
		end,
		format = function(item)
			return M.format_hit(item.hit)
		end,
		confirm = function(picker, item)
			picker:close()
			if not item or not item.hit.id then
				return
			end
			vim.schedule(function()
				require("kcrew.ui.chat").reveal(slug, item.hit.id, function(found)
					if not found then
						notify("Chats", "That message could not be located in the chat.", vim.log.levels.INFO)
					end
				end)
			end)
		end,
	})
end

---@param slug string Id of the chat (a bot's slug or a conversation's key)
function M.search(slug)
	local chat = chats.get(slug)
	if not chat.slot_key then
		return notify("Chats", "Open the chat first.", vim.log.levels.INFO)
	end
	vim.ui.input({ prompt = "Search this chat: " }, function(query)
		query = query and vim.trim(query) or ""
		if query == "" then
			return
		end
		sessions_api.search(chat.slot_key, query, nil, function(hits, err)
			if failed(err and err.message) or not hits then
				return
			end
			if #hits == 0 then
				return notify("Chats", "Nothing found for `" .. query .. "`.", vim.log.levels.INFO)
			end
			show_hits(slug, hits)
		end)
	end)
end

return M
