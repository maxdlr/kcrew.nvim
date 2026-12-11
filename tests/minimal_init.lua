local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local data = vim.fn.stdpath("data")

---@param env string?
---@param name string
---@param url string
---@return string
local function find(env, name, url)
	local candidates = {
		env or "",
		data .. "/site/pack/core/opt/" .. name,
		data .. "/lazy/" .. name,
		root .. "/.tests/" .. name,
	}
	for _, path in ipairs(candidates) do
		if path ~= "" and vim.uv.fs_stat(path) then
			return path
		end
	end
	local dest = root .. "/.tests/" .. name
	vim.fn.system({ "git", "clone", "--depth=1", url, dest })
	return dest
end

local plenary = find(vim.env.PLENARY_DIR, "plenary.nvim", "https://github.com/nvim-lua/plenary.nvim")
local snacks = find(vim.env.SNACKS_DIR, "snacks.nvim", "https://github.com/folke/snacks.nvim")
local honcho = find(
	vim.env.HONCHO_DIR or vim.fs.joinpath(root, "..", "honcho.nvim"),
	"honcho.nvim",
	"https://github.com/maxdlr/honcho.nvim"
)

local nvim_prefix = vim.fn.fnamemodify(vim.env.VIMRUNTIME, ":h:h:h")
local rtp = { root, plenary, snacks, honcho }
for _, path in ipairs(vim.opt.rtp:get()) do
	if vim.startswith(path, nvim_prefix) and not path:match("/site") then
		table.insert(rtp, path)
	end
end
vim.o.packpath = ""
vim.opt.rtp = rtp

vim.env.KIROCREW_PORT = "1"

local real_system = vim.system
---@param cmd string[]
---@return string?
local function forbidden(cmd)
	local bin = vim.fs.basename(cmd[1] or "")
	if bin == "kirocrew" or bin == "open" or bin == "xdg-open" or bin == "osascript" or bin == "pngpaste" then
		return "spawn of the real `" .. bin .. "`"
	end
	for _, arg in ipairs(cmd) do
		if type(arg) == "string" and (arg:find("127.0.0.1:5476/", 1, true) or arg:find("127.0.0.1:1/", 1, true)) then
			return "request to the gateway port (5476 or the closed test port 1)"
		end
	end
end

---Tests must never reach the user's real Kiro Crew gateway or CLI.
---@diagnostic disable-next-line: duplicate-set-field
vim.system = function(cmd, ...)
	local reason = type(cmd) == "table" and forbidden(cmd)
	if reason then
		error("tests are not hermetic: " .. reason .. ": " .. table.concat(cmd, " "), 2)
	end
	return real_system(cmd, ...)
end

---Tests must never read or write the user's real clipboard.
local clipboard = { ["+"] = { { "" }, "v" }, ["*"] = { { "" }, "v" } }
vim.g.clipboard = {
	name = "kcrew-tests",
	copy = {
		["+"] = function(lines, regtype)
			clipboard["+"] = { lines, regtype }
		end,
		["*"] = function(lines, regtype)
			clipboard["*"] = { lines, regtype }
		end,
	},
	paste = {
		["+"] = function()
			return clipboard["+"]
		end,
		["*"] = function()
			return clipboard["*"]
		end,
	},
}

vim.cmd("runtime plugin/plenary.vim")
vim.o.swapfile = false
vim.o.shadafile = "NONE"
