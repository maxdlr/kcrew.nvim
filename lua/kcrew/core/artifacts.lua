local api = require("kcrew.api.artifacts")
local app = require("kcrew.api.app")
local connection = require("kcrew.core.connection")

local M = {}

---Kinds whose content is text a buffer can show (HTML is shown as its source).
M.TEXT_KINDS = {
	markdown = "markdown",
	text = "text",
	json = "json",
	html = "html",
	widget = "html",
	svg = "xml",
	canvas = "json",
	dashboard = "json",
}

---@type KcrewArtifact[]
local list = {}

---@type table<string, KcrewArtifactBody> Content by `slug@version`: fetched once, when the artifact is selected
local bodies = {}

---@type table<string, fun(body: KcrewArtifactBody?, message: string?)[]> Readers waiting for a fetch already running
local waiting = {}

---@return KcrewArtifact[]
function M.all()
	return list
end

---@param slug string
---@return KcrewArtifact?
function M.find(slug)
	for _, artifact in ipairs(list) do
		if artifact.slug == slug then
			return artifact
		end
	end
	return nil
end

---An artifact has no owner of its own: it is tied to the chat that saved it, so a bot's artifacts are those of its chats.
---@param artifact KcrewArtifact
---@param slug string Slug of the bot
---@param slot_key string? Slot of the DM of the bot, when known
---@return boolean
function M.belongs(artifact, slug, slot_key)
	local key = artifact.session_key
	if key == "" then
		return false
	end
	return key == slot_key or vim.startswith(key, "member-" .. slug .. ".")
end

---@param artifact KcrewArtifact
---@return string
local function key_of(artifact)
	return artifact.slug .. "@" .. artifact.version
end

---@param artifact KcrewArtifact
---@return boolean
function M.is_text(artifact)
	return M.TEXT_KINDS[artifact.kind] ~= nil
end

---@param cb fun(list: KcrewArtifact[]?, message: string?)
function M.refresh(cb)
	connection.ensure(function(ok, reason)
		if not ok then
			return cb(nil, reason)
		end
		api.list(function(artifacts, err)
			if err or not artifacts then
				return cb(nil, err and err.message or "the artifact list is unavailable")
			end
			list = artifacts
			cb(list, nil)
		end)
	end)
end

---@param artifact KcrewArtifact
---@return KcrewArtifactBody? The content when it was already fetched: nothing is asked of the gateway
function M.cached(artifact)
	return bodies[key_of(artifact)]
end

---Reads the content of an artifact: from the cache, else one request however many readers ask.
---@param artifact KcrewArtifact
---@param cb fun(body: KcrewArtifactBody?, message: string?)
function M.content(artifact, cb)
	local key = key_of(artifact)
	if bodies[key] then
		return cb(bodies[key], nil)
	end
	if waiting[key] then
		return table.insert(waiting[key], cb)
	end
	waiting[key] = { cb }
	api.get(artifact.slug, function(body, err)
		local readers = waiting[key]
		waiting[key] = nil
		if body then
			bodies[key] = body
		end
		for _, reader in ipairs(readers) do
			reader(body, err and err.message or nil)
		end
	end)
end

---Drops what was read, so the next read asks the gateway again.
---@param artifact KcrewArtifact
function M.forget(artifact)
	bodies[key_of(artifact)] = nil
end

---Opens the chat that saved the artifact in the app: the app has no link of its own for an artifact.
---@param artifact KcrewArtifact?
---@param cb fun(ok: boolean?, message: string?)
function M.open_in_app(artifact, cb)
	local function done(ok, err)
		cb(ok, err and err.message or nil)
	end
	if artifact and artifact.session_key ~= "" then
		return app.open_session(artifact.session_key, done)
	end
	app.launch(done)
end

function M.reset()
	list, bodies, waiting = {}, {}, {}
end

return M
