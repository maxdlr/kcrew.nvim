local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")

---@param text string
---@return string[] lines Code lines only: LuaLS annotations are documentation, not code
local function code_lines(text)
	local lines = {}
	for line in text:gmatch("[^\n]+") do
		if not line:match("^%s*%-%-%-") then
			table.insert(lines, line)
		end
	end
	return lines
end

---@param path string Path relative to lua/kcrew
---@param text string
---@return string[] violations
local function violations(path, text)
	local found = {}
	local layer = path:match("^(%a+)/")
	for _, line in ipairs(code_lines(text)) do
		if layer ~= "api" and (line:find("[\"']/api/") or line:find("[\"']/v1/")) then
			table.insert(found, path .. ": a route outside api/: " .. vim.trim(line))
		end
		if (layer == "ui" or layer == "core") and line:find("require%s*%(?%s*[\"']kcrew%.gateway") then
			table.insert(found, path .. ": " .. layer .. "/ requires the transport layer: " .. vim.trim(line))
		end
		if layer == "core" and line:find("require%s*%(?%s*[\"']kcrew%.ui") then
			table.insert(found, path .. ": core/ requires ui/: " .. vim.trim(line))
		end
	end
	return found
end

describe("architecture", function()
	it("keeps every route in lua/kcrew/api and the layers one-directional", function()
		local all = {}
		for _, file in ipairs(vim.fn.glob(root .. "/lua/kcrew/**/*.lua", false, true)) do
			local relative = file:sub(#root + #"/lua/kcrew/" + 1)
			local text = table.concat(vim.fn.readfile(file), "\n")
			vim.list_extend(all, violations(relative, text))
		end
		assert.are.same({}, all)
	end)

	describe("the detector", function()
		it("flags a route in ui/", function()
			assert.are.equal(1, #violations("ui/chat.lua", 'local url = "/api/members"'))
		end)

		it("flags a /v1 route in core/", function()
			assert.are.equal(1, #violations("core/store.lua", "local url = '/v1/crew/info'"))
		end)

		it("flags a route in gateway/", function()
			assert.are.equal(1, #violations("gateway/http.lua", 'return "/api/health"'))
		end)

		it("flags ui/ and core/ requiring the transport", function()
			assert.are.equal(1, #violations("ui/chat.lua", 'local http = require("kcrew.gateway.http")'))
			assert.are.equal(1, #violations("core/connection.lua", "local a = require 'kcrew.gateway.auth'"))
		end)

		it("flags core/ requiring ui/", function()
			assert.are.equal(1, #violations("core/store.lua", 'local ui = require("kcrew.ui.chat")'))
		end)

		it("accepts routes in api/ and annotations that mention a route", function()
			assert.are.same({}, violations("api/instance.lua", 'path = "/api/health"'))
			assert.are.same({}, violations("gateway/http.lua", "---@field path string Starts with /api/"))
		end)
	end)
end)
