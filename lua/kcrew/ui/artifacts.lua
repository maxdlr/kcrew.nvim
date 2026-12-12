local artifacts = require("kcrew.core.artifacts")
local format = require("kcrew.ui.format")
local highlights = require("kcrew.ui.highlights")
local icons = require("kcrew.ui.icons")
local notify = require("kcrew.notify").notify
local preview = require("kcrew.ui.preview")

local M = {}

M.now = os.time
M.NAMESPACE = vim.api.nvim_create_namespace("kcrew_artifact")
M.PREVIEW_DELAY_MS = 150
M.PREVIEW_LINES = 120

local NAME_WIDTH = 36
local KIND_WIDTH = 9

---@param name string
---@return string? slug
function M.parse(name)
	return name:match("^kcrew://artifact/([^/]+)$")
end

---@param slug string
---@return string
function M.uri(slug)
	return "kcrew://artifact/" .. slug
end

---@class KcrewArtifactItem
---@field text string Matched by the picker filter
---@field idx integer
---@field artifact KcrewArtifact

---@param list KcrewArtifact[]
---@return KcrewArtifactItem[]
function M.to_items(list)
	local items = {}
	for index, artifact in ipairs(list) do
		table.insert(items, {
			text = table.concat({ artifact.name, artifact.kind, table.concat(artifact.tags, " ") }, " "),
			idx = index,
			artifact = artifact,
		})
	end
	return items
end

---@param item KcrewArtifactItem
---@return table[] segments { text, highlight } pairs
function M.format(item)
	local artifact = item.artifact
	return {
		{ artifact.pinned and (icons.get("pinned") .. " ") or "  ", "KcrewBotUnread" },
		{ format.pad(format.truncate(artifact.name, NAME_WIDTH), NAME_WIDTH) .. "  ", "SnacksPickerLabel" },
		{ format.pad(artifact.kind, KIND_WIDTH) .. "  ", "KcrewBotDim" },
		{ format.ago(M.now(), artifact.updated), "KcrewBotDim" },
	}
end

---@param artifact KcrewArtifact
---@return string[]
local function facts(artifact)
	local parts = { artifact.kind, "v" .. artifact.version }
	if artifact.updated then
		table.insert(parts, "updated " .. os.date("%Y-%m-%d %H:%M", artifact.updated))
	end
	if artifact.pinned then
		table.insert(parts, "pinned")
	end
	local lines = { table.concat(parts, " · ") }
	if #artifact.tags > 0 then
		table.insert(lines, "tags: " .. table.concat(artifact.tags, ", "))
	end
	if artifact.session_title ~= "" then
		table.insert(lines, "from: " .. artifact.session_title)
	end
	return lines
end

---What the preview shows right now: the content when it is text and already read, else what is known.
---@param artifact KcrewArtifact
---@return KcrewPreview
---@return boolean pending The content is not read yet
function M.preview(artifact)
	local out = { title = artifact.name, lines = facts(artifact), marks = { { lnum = 1, group = "KcrewBotDim" } } }
	if not artifacts.is_text(artifact) then
		table.insert(out.lines, "")
		table.insert(out.lines, "No text to show for this kind: open it in the app.")
		return out, false
	end
	local body = artifacts.cached(artifact)
	table.insert(out.lines, "")
	if not body then
		table.insert(out.lines, "Reading…")
		return out, true
	end
	local lines = vim.split(body.content or "", "\n", { plain = true })
	vim.list_extend(out.lines, vim.list_slice(lines, 1, M.PREVIEW_LINES))
	if #lines > M.PREVIEW_LINES then
		table.insert(out.lines, "…")
	end
	return out, false
end

---@param ctx table Preview context of the picker
local function show(ctx)
	local item = ctx.item
	if not item then
		return
	end
	local out, pending = M.preview(item.artifact)
	preview.show(ctx, out)
	if not pending then
		return
	end
	vim.defer_fn(function()
		local ok, current = pcall(function()
			return ctx.picker:current()
		end)
		if not ok or current ~= item then
			return
		end
		artifacts.content(item.artifact, function()
			local still, now = pcall(function()
				return ctx.picker:current()
			end)
			if still and now == item and vim.api.nvim_buf_is_valid(ctx.buf) then
				preview.show(ctx, (M.preview(item.artifact)))
			end
		end)
	end, M.PREVIEW_DELAY_MS)
end

---@param bot_slug string?
---@return KcrewArtifact[]
local function visible(bot_slug)
	if not bot_slug then
		return artifacts.all()
	end
	local slot_key = require("kcrew.core.chats").get(bot_slug).slot_key
	return vim.tbl_filter(function(artifact)
		return artifacts.belongs(artifact, bot_slug, slot_key)
	end, artifacts.all())
end

---@param bot_slug string?
function M.picker(bot_slug)
	require("snacks").picker({
		title = "Kcrew · Artifacts" .. (bot_slug and (" · " .. bot_slug) or ""),
		layout = preview.layout(),
		finder = function()
			return M.to_items(visible(bot_slug))
		end,
		format = M.format,
		preview = show,
		confirm = function(picker, item)
			picker:close()
			if item then
				vim.schedule(function()
					M.open(item.artifact.slug)
				end)
			end
		end,
		actions = {
			kcrew_app = function(picker, item)
				if item then
					picker:close()
					vim.schedule(function()
						M.open_in_app(item.artifact.slug)
					end)
				end
			end,
			kcrew_refresh = function(picker)
				artifacts.refresh(function(_, message)
					if message then
						return notify("Artifacts", message, vim.log.levels.WARN)
					end
					picker:find({ refresh = true })
				end)
			end,
		},
		win = {
			input = {
				keys = {
					["<A-o>"] = { "kcrew_app", mode = { "n", "i" }, desc = "Open in the app" },
					["<C-r>"] = { "kcrew_refresh", mode = { "n", "i" }, desc = "Refresh" },
				},
			},
			list = {
				keys = {
					["<A-o>"] = { "kcrew_app", desc = "Open in the app" },
					["<C-r>"] = { "kcrew_refresh", desc = "Refresh" },
				},
			},
		},
	})
end

---@param bot_slug string?
function M.open_list(bot_slug)
	highlights.setup()
	artifacts.refresh(function(list, message)
		if message then
			return notify("Artifacts", message, vim.log.levels.WARN)
		end
		if not list or #visible(bot_slug) == 0 then
			return notify("Artifacts", "No artifact found.", vim.log.levels.INFO)
		end
		M.picker(bot_slug)
	end)
end

---@param slug string
function M.open_in_app(slug)
	artifacts.open_in_app(artifacts.find(slug), function(_, message)
		if message then
			notify("Artifacts", message, vim.log.levels.WARN)
		end
	end)
end

---@param buf integer
---@param lines string[]
local function write(buf, lines)
	vim.bo[buf].modifiable = true
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modifiable = false
	vim.bo[buf].modified = false
end

---@param buf integer
---@param artifact KcrewArtifact?
---@param extra string[] Notes drawn above the text, not part of it
local function paint_header(buf, artifact, extra)
	vim.api.nvim_buf_clear_namespace(buf, M.NAMESPACE, 0, -1)
	local rows = {}
	for _, line in ipairs(artifact and facts(artifact) or {}) do
		table.insert(rows, { { line, "KcrewBotDim" } })
	end
	for _, line in ipairs(extra) do
		table.insert(rows, { { line, "KcrewNotice" } })
	end
	if #rows > 0 then
		vim.api.nvim_buf_set_extmark(buf, M.NAMESPACE, 0, 0, { virt_lines_above = true, virt_lines = rows })
	end
end

---@param buf integer
---@param slug string
function M.load(buf, slug)
	local artifact = artifacts.find(slug)
	local function show_body(body, message)
		if not vim.api.nvim_buf_is_valid(buf) then
			return
		end
		if not body then
			paint_header(buf, artifact, {})
			return write(buf, { "Unable to read this: " .. (message or "no answer") })
		end
		local kind = body.kind ~= "" and body.kind or artifact and artifact.kind or ""
		local filetype = artifacts.TEXT_KINDS[kind]
		local notes = {}
		if not filetype or not body.content then
			paint_header(buf, artifact, { "No text to show for this kind: open it in the app (go)." })
			return write(buf, { "" })
		end
		if filetype == "html" or filetype == "xml" then
			table.insert(notes, "Shown as source: open it in the app (go) to see it rendered.")
		end
		if body.redacted then
			table.insert(notes, "A secret was replaced by a placeholder.")
		end
		vim.bo[buf].filetype = filetype
		paint_header(buf, artifact, notes)
		write(buf, vim.split(body.content, "\n", { plain = true }))
	end
	local function read()
		if artifact then
			artifacts.forget(artifact)
			return artifacts.content(artifact, show_body)
		end
		require("kcrew.api.artifacts").get(slug, function(body, err)
			show_body(body, err and err.message or nil)
		end)
	end
	if artifact then
		return read()
	end
	artifacts.refresh(function(_, message)
		artifact = artifacts.find(slug)
		if not artifact and message then
			return show_body(nil, message)
		end
		read()
	end)
end

---@param buf integer
---@param slug string
function M.attach(buf, slug)
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "hide"
	vim.bo[buf].swapfile = false
	vim.bo[buf].modifiable = false
	local function map(lhs, fn, desc)
		vim.keymap.set("n", lhs, fn, { buffer = buf, silent = true, desc = "Kcrew: " .. desc })
	end
	map("R", function()
		M.load(buf, slug)
	end, "refresh")
	map("go", function()
		M.open_in_app(slug)
	end, "open in the app")
	map("q", function()
		if #vim.api.nvim_tabpage_list_wins(0) > 1 then
			vim.cmd.close()
		else
			vim.cmd.bdelete()
		end
	end, "close")
	write(buf, { "Loading…" })
	M.load(buf, slug)
end

---@param slug string
function M.open(slug)
	local name = M.uri(slug)
	local existing = vim.fn.bufnr(name)
	if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
		vim.api.nvim_set_current_buf(existing)
		return M.load(existing, slug)
	end
	local buf = vim.api.nvim_create_buf(true, false)
	vim.api.nvim_buf_set_name(buf, name)
	vim.api.nvim_set_current_buf(buf)
	M.attach(buf, slug)
end

return M
