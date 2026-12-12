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
	KcrewBot = "DiagnosticOk",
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
}

---@type table<KcrewBotState, string>
local BY_STATE = {
	idle = "KcrewBotIdle",
	busy = "KcrewBotBusy",
	approval = "KcrewBotApproval",
	question = "KcrewBotQuestion",
}

local function define()
	for name, link in pairs(M.LINKS) do
		vim.api.nvim_set_hl(0, name, { link = link, default = true })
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
