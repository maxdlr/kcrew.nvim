---@param path string
---@return string
local function read(path)
	return table.concat(vim.fn.readfile(path), "\n")
end

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local files = vim.fn.glob(root .. "/fixtures/*/*", false, true)

local FORBIDDEN = {
	"mc_token",
	"mc_refresh",
	"X%-Local%-Secret",
	"maxime",
	"gedeon",
	"Maxdlr",
	"/Users/[^j]",
}

local PLACEHOLDER_PRINCIPAL = string.rep("0", 32)

describe("fixtures", function()
	it("exist for at least one gateway version", function()
		assert.is_true(#files > 0)
	end)

	it("hold no secret and no personal identity", function()
		for _, file in ipairs(files) do
			local text = read(file)
			for _, pattern in ipairs(FORBIDDEN) do
				assert.is_nil(text:find(pattern), file .. " matches forbidden pattern " .. pattern)
			end
			for word in text:gmatch("Bearer (%S+)") do
				assert.are.equal('error=\\"invalid_token\\""', word, file .. " holds a bearer credential")
			end
			for id in text:gmatch("%f[%w]p_(%x+)") do
				if #id == 32 then
					assert.are.equal(PLACEHOLDER_PRINCIPAL, id, file .. " holds a real principal id")
				end
			end
		end
	end)

	it("keep the JSON files parseable", function()
		for _, file in ipairs(files) do
			if file:match("%.json$") then
				assert.is_true(pcall(vim.json.decode, read(file)), file)
			end
		end
	end)

	it("keep every WebSocket capture a list of typed frames", function()
		for _, file in ipairs(files) do
			if file:match("/ws_.*%.jsonl$") then
				for _, line in ipairs(vim.fn.readfile(file)) do
					local ok, record = pcall(vim.json.decode, line)
					assert.is_true(ok, file)
					assert.are.equal("string", type(record.msg.type), file)
				end
			end
		end
	end)
end)
