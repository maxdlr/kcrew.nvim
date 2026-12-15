local M = {}

---@type table<string, string>
M.LINKS = {
	KcrewBotIdle = "DiagnosticOk",
	KcrewBotBusy = "DiagnosticWarn",
	KcrewBotApproval = "DiagnosticError",
	KcrewBotQuestion = "DiagnosticInfo",
	KcrewBotUnread = "DiagnosticHint",
	KcrewBotDim = "Comment",
	KcrewUser = "DiagnosticInfo",
	KcrewUserBorder = "KcrewUser",
	KcrewBot = "DiagnosticOk",
	KcrewBot1 = "DiagnosticOk",
	KcrewBot2 = "DiagnosticInfo",
	KcrewBot3 = "DiagnosticHint",
	KcrewBot4 = "DiagnosticWarn",
	KcrewBot5 = "Special",
	KcrewHeader = "Title",
	KcrewFileRef = "Directory",
	KcrewTool = "Comment",
	KcrewToolDetail = "Comment",
	KcrewNotice = "Comment",
	KcrewError = "DiagnosticError",
	KcrewCard = "DiagnosticHint",
	KcrewApproval = "DiagnosticWarn",
	KcrewActivity = "DiagnosticInfo",
	KcrewActivityWriting = "DiagnosticOk",
	KcrewActivityTool = "DiagnosticHint",
	KcrewActivityAttention = "DiagnosticWarn",
	KcrewRunning = "DiagnosticHint",
	KcrewQuestion = "DiagnosticInfo",
	KcrewOption = "Special",
	KcrewOptionOld = "Comment",
	KcrewStateDone = "DiagnosticOk",
	KcrewStateRejected = "DiagnosticError",
	KcrewStateDropped = "Comment",
	KcrewStateProgress = "DiagnosticInfo",
	KcrewStateBlocked = "DiagnosticWarn",
}

---Colors of the headers of the bots' messages, one per bot, picked from its slug.
M.BOT_COLORS = 5

---@param slug string?
---@return string group `KcrewBot1` to `KcrewBot5`: always the same for a slug, across restarts
function M.for_bot(slug)
	if not slug or slug == "" then
		return "KcrewBot"
	end
	local hash = 5381
	for index = 1, #slug do
		hash = (hash * 33 + slug:byte(index)) % 2147483647
	end
	return "KcrewBot" .. (hash % M.BOT_COLORS + 1)
end

---@type table<KcrewBotState, string>
local BY_STATE = {
	idle = "KcrewBotIdle",
	busy = "KcrewBotBusy",
	approval = "KcrewBotApproval",
	question = "KcrewBotQuestion",
}

---@type string[] Groups whose default colors are computed from the colorscheme, not linked
M.DERIVED = { "KcrewCodeBlock", "KcrewCodeInline", "KcrewUserMessage", "KcrewTableRule" }

---@param name string
---@return vim.api.keyset.get_hl_info
local function resolved(name)
	return vim.api.nvim_get_hl(0, { name = name, link = false })
end

---@param from integer
---@param to integer
---@param ratio number Share of `to`
---@return integer
local function mix(from, to, ratio)
	local rgb = 0
	for shift = 16, 0, -8 do
		local a, b = bit.band(bit.rshift(from, shift), 0xff), bit.band(bit.rshift(to, shift), 0xff)
		rgb = rgb + bit.lshift(math.floor(a + (b - a) * ratio + 0.5), shift)
	end
	return rgb
end

---Block: the background of the first of these groups that has one. Inline code: the color of strings on a faint
---`Visual` background, so the two never look alike. Foreground of blocks is left to the treesitter language.
---Your messages: 12% of the color of `KcrewUser` over the `Normal` background. Rules under the rows of a table: the
---color of its pipes, never italic (an italic `|` reads as `/`), unlike `Comment` in many colorschemes.
---@return table<string, vim.api.keyset.highlight>
function M.derive()
	local block = { link = "ColorColumn" }
	for _, name in ipairs({ "ColorColumn", "CursorLine", "NormalFloat" }) do
		local bg = resolved(name).bg
		if bg then
			block = { bg = bg }
			break
		end
	end
	local inline = { fg = resolved("String").fg or resolved("Special").fg }
	local visual, normal = resolved("Visual").bg, resolved("Normal").bg
	inline.bg = visual and (normal and mix(normal, visual, 0.5) or visual) or nil
	if not inline.fg and not inline.bg then
		inline = { link = "Special" }
	end
	local tint = resolved("KcrewUser").fg or resolved("DiagnosticInfo").fg
	local user = (tint and normal) and { bg = mix(normal, tint, 0.12) } or { link = "CursorLine" }
	local pipes = resolved("@punctuation.special.markdown").fg
		or resolved("@punctuation.special").fg
		or resolved("Delimiter").fg
	local rule = pipes and { fg = pipes } or { link = "Delimiter" }
	return { KcrewCodeBlock = block, KcrewCodeInline = inline, KcrewUserMessage = user, KcrewTableRule = rule }
end

local function define()
	for name, link in pairs(M.LINKS) do
		vim.api.nvim_set_hl(0, name, { link = link, default = true })
	end
	for name, spec in pairs(M.derive()) do
		spec.default = true
		vim.api.nvim_set_hl(0, name, spec)
	end
end

function M.setup()
	define()
	vim.api.nvim_create_autocmd("ColorScheme", {
		group = vim.api.nvim_create_augroup("kcrew_highlights", { clear = true }),
		callback = define,
	})
end

---@param state KcrewBotState
---@return string
function M.for_state(state)
	return BY_STATE[state] or "KcrewBotDim"
end

return M
