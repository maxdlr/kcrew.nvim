local config = require("kcrew.config")

local M = {}

---@param code integer Codepoint of a Nerd Font glyph (built here: literal glyphs get lost by some editors)
---@return string
local function nf(code)
	return vim.fn.nr2char(code)
end

---@type table<string, string>
M.NERD = {
	attention = nf(0xf06a),
	chat = nf(0xf075),
	bots = nf(0xf0c0),
	chats = nf(0xf086),
	reopen = nf(0xf0e2),
	write = nf(0xf040),
	file = nf(0xf15b),
	diagnostics = nf(0xf071),
	usage = nf(0xf080),
	lessons = nf(0xf19d),
	crons = nf(0xf017),
	mute = nf(0xf1f6),
	unmute = nf(0xf0f3),
	status = nf(0xf05a),
	log = nf(0xf15c),
	health = nf(0xf21e),
	next = nf(0xf061),
	prev = nf(0xf060),
	approve = nf(0xf00c),
	refuse = nf(0xf00d),
	always = nf(0xf132),
	answer = nf(0xf128),
	dismiss = nf(0xf05e),
	decline = nf(0xf00d),
	details = nf(0xf06e),
	app = nf(0xf08e),
	ref = nf(0xf0c1),
	refs = nf(0xf0ca),
	copy = nf(0xf0c5),
	scratch = nf(0xf044),
	stop = nf(0xf04d),
	fork = nf(0xf126),
	search = nf(0xf002),
	rename = nf(0xf044),
	model = nf(0xf2db),
	close = nf(0xf057),
	inspect = nf(0xf1e5),
	fresh = nf(0xf021),
	slug = nf(0xf0c5),
	agent = nf(0xf013),
	new = nf(0xf067),
	newchat = nf(0xf27a),
	cancel = nf(0xf00d),
	keep = nf(0xf00c),
	other = nf(0xf040),
	idle = nf(0xf111),
	busy = nf(0xf110),
	approval = nf(0xf023),
	question = nf(0xf059),
	unread = nf(0xf111),
	current = nf(0xf054),
	artifacts = nf(0xf1b2),
	dashboard = nf(0xf0e4),
	pinned = nf(0xf08d),
	goal = nf(0xf140),
	work = nf(0xf0ae),
	link = nf(0xf0c1),
	timeline = nf(0xf1da),
	done = nf(0xf00c),
	failed = nf(0xf00d),
	card = nf(0xf09d),
}

---@type table<string, string> Names missing here show `-`
M.ASCII = {
	attention = "!",
	approve = "+",
	refuse = "x",
	decline = "x",
	stop = "x",
	close = "x",
	cancel = "x",
	new = "+",
	newchat = "+",
	write = ">",
	idle = "o",
	busy = "~",
	approval = "!",
	question = "?",
	unread = "*",
	current = ">",
	artifacts = "#",
	dashboard = "=",
	pinned = "^",
	goal = "*",
	done = "+",
	failed = "x",
}

---@param name string One of the keys of `M.NERD`
---@return string
function M.get(name)
	local style = config.get().style
	local custom = style.glyphs and style.glyphs[name]
	if custom then
		return custom
	end
	if style.icons == "ascii" then
		return M.ASCII[name] or "-"
	end
	return M.NERD[name] or "-"
end

---@alias KcrewIconColor "accent"|"success"|"warning"|"danger"|"muted"|"info"

---Colors are the palette names of honcho.nvim: the menus follow its theme.
---@type table<string, KcrewIconColor>
M.COLORS = {
	attention = "warning",
	chat = "accent",
	write = "accent",
	approve = "success",
	always = "warning",
	refuse = "danger",
	decline = "danger",
	stop = "danger",
	close = "danger",
	cancel = "muted",
	keep = "muted",
	dismiss = "muted",
	fresh = "warning",
}

---@param name string
---@return KcrewIconColor?
function M.color(name)
	return M.COLORS[name]
end

return M
