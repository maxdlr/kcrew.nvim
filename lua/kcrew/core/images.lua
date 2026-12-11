local config = require("kcrew.config")

local M = {}

local PREFIX = "paste-"

---@type table<string, boolean> Images put in a message that went out: deleted when Neovim exits
local sent = {}
local counter = 0

local OSASCRIPT = {
	"on run argv",
	"try",
	"set d to the clipboard as «class PNGf»",
	"on error",
	'return "none"',
	"end try",
	"set f to open for access POSIX file (item 1 of argv) with write permission",
	"try",
	"set eof of f to 0",
	"write d to f",
	"end try",
	"close access f",
	'return "ok"',
	"end run",
}

---@return string Folder of the pasted images: `input.image_dir`, else a `kcrew-images` folder in the OS temp dir
function M.dir()
	return config.get().input.image_dir or vim.fs.joinpath(vim.uv.os_tmpdir() or "/tmp", "kcrew-images")
end

---@param path string
---@return boolean Whether `path` is an image this module wrote, directly inside its folder
local function ours(path)
	local dir = vim.fs.normalize(M.dir())
	return vim.fs.dirname(vim.fs.normalize(path)) == dir and vim.fs.basename(path):find("^" .. PREFIX) ~= nil
end

---Deletes the pasted images older than `input.image_max_age_hours`. Touches nothing else.
function M.cleanup()
	local dir = M.dir()
	local handle = vim.uv.fs_scandir(dir)
	if not handle then
		return
	end
	local limit = os.time() - config.get().input.image_max_age_hours * 3600
	while true do
		local name, kind = vim.uv.fs_scandir_next(handle)
		if not name then
			break
		end
		local path = vim.fs.joinpath(dir, name)
		local stat = kind == "file" and ours(path) and vim.uv.fs_stat(path)
		if stat and stat.mtime.sec < limit then
			vim.uv.fs_unlink(path)
		end
	end
end

---Remembers the images found in a message that was sent, to delete them when Neovim exits.
---@param text string
function M.mark_sent(text)
	for path in text:gmatch("@(%S+)") do
		if ours(path) then
			sent[vim.fs.normalize(path)] = true
		end
	end
end

function M.purge_sent()
	for path in pairs(sent) do
		if ours(path) then
			vim.uv.fs_unlink(path)
		end
	end
	sent = {}
end

local armed = false

local function arm()
	if armed then
		return
	end
	armed = true
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = vim.api.nvim_create_augroup("kcrew_images", { clear = true }),
		callback = M.purge_sent,
	})
end

---@return string
local function new_path()
	counter = counter + 1
	return vim.fs.joinpath(M.dir(), string.format("%s%s-%d.png", PREFIX, os.date("%Y%m%d-%H%M%S"), counter))
end

---Writes the image of the clipboard to a PNG file (macOS only). Nothing blocks: `done` is called later.
---@param done fun(path: string?, size: integer?) Called with nothing when the clipboard holds no image
function M.grab(done)
	if vim.fn.has("mac") == 0 then
		return done(nil)
	end
	arm()
	vim.fn.mkdir(M.dir(), "p", "0700")
	M.cleanup()
	local path = new_path()
	local function finish(ok)
		local stat = ok and vim.uv.fs_stat(path)
		if stat and stat.size > 0 then
			return done(path, stat.size)
		end
		vim.uv.fs_unlink(path)
		done(nil)
	end
	local cmd = { "osascript" }
	for _, line in ipairs(OSASCRIPT) do
		vim.list_extend(cmd, { "-e", line })
	end
	cmd[#cmd + 1] = path
	if vim.fn.executable("pngpaste") == 1 then
		cmd = { "pngpaste", path }
	end
	local ok = pcall(vim.system, cmd, { text = true }, function(result)
		vim.schedule(function()
			finish(result.code == 0 and not vim.trim(result.stdout or ""):find("^none"))
		end)
	end)
	if not ok then
		done(nil)
	end
end

function M.reset()
	sent = {}
	armed = false
	counter = 0
end

return M
