local helpers = require("tests.helpers")

---@param path string
---@return string
local function read(path)
	local lines = vim.fn.filereadable(path) == 1 and vim.fn.readfile(path) or {}
	return table.concat(lines, "\n")
end

describe("kcrew.log", function()
	local log, dir, path

	before_each(function()
		helpers.unload({ "kcrew" })
		log = require("kcrew.log")
		dir = vim.fn.tempname()
		path = dir .. "/kcrew.log"
		log.path = function()
			return path
		end
		log.setup({ level = "warn" })
	end)

	after_each(function()
		vim.fn.delete(dir, "rf")
	end)

	describe("redact", function()
		it("masks a bearer token", function()
			local out = log.redact("Authorization: Bearer abc.DEF-123_x")
			assert.is_nil(out:find("abc.DEF-123_x", 1, true))
			assert.is_truthy(out:find("Bearer <redacted>", 1, true))
		end)

		it("masks the access and refresh cookies", function()
			local out = log.redact("Cookie: mc_token_5476=SECRET1; mc_refresh_5476=SECRET2")
			assert.is_nil(out:find("SECRET", 1, true))
			assert.is_truthy(out:find("mc_token_5476=<redacted>", 1, true))
			assert.is_truthy(out:find("mc_refresh_5476=<redacted>", 1, true))
		end)

		it("masks a token in a query string", function()
			local out = log.redact("GET http://127.0.0.1:5476/?token=SECRET&x=1")
			assert.is_nil(out:find("SECRET", 1, true))
			assert.is_truthy(out:find("x=1", 1, true))
		end)

		it("masks the local secret header", function()
			local out = log.redact("X-Local-Secret: SECRET")
			assert.is_nil(out:find("SECRET", 1, true))
		end)

		it("leaves ordinary text alone", function()
			assert.are.equal("gateway offline (port 5476)", log.redact("gateway offline (port 5476)"))
		end)
	end)

	describe("levels", function()
		it("writes what the level allows and nothing below", function()
			assert.is_true(log.warn("net", "down"))
			assert.is_false(log.info("net", "detail"))
			assert.is_false(log.debug("net", "noise"))
			local content = read(path)
			assert.is_truthy(content:find("WARN", 1, true))
			assert.is_nil(content:find("detail", 1, true))
		end)

		it("follows setup()", function()
			log.setup({ level = "debug" })
			assert.is_true(log.debug("net", "noise"))
		end)

		it("ignores an unknown level", function()
			log.setup({ level = "chatty" })
			assert.is_false(log.info("net", "x"))
		end)
	end)

	describe("content", function()
		it("is never written below the debug level", function()
			log.setup({ level = "info" })
			assert.is_false(log.content("chat", "hello bot"))
			assert.are.equal("", read(path))
		end)

		it("is written, redacted, at the debug level", function()
			log.setup({ level = "debug" })
			assert.is_true(log.content("chat", "Bearer SECRET hello"))
			local content = read(path)
			assert.is_truthy(content:find("hello", 1, true))
			assert.is_nil(content:find("SECRET", 1, true))
		end)
	end)

	describe("registered secrets", function()
		after_each(function()
			log.clear_secrets()
		end)

		it("masks a registered value wherever it appears", function()
			log.add_secret("opaque-token-value-123")
			assert.are.equal("a <redacted> b", log.redact("a opaque-token-value-123 b"))
		end)

		it("handles values with pattern characters", function()
			log.add_secret("a.b+c-d%e[1]")
			assert.are.equal("<redacted>", log.redact("a.b+c-d%e[1]"))
		end)

		it("ignores values too short to be a secret", function()
			log.add_secret("abc")
			assert.are.equal("abc", log.redact("abc"))
		end)

		it("forgets everything on clear_secrets", function()
			log.add_secret("opaque-token-value-123")
			log.clear_secrets()
			assert.are.equal("opaque-token-value-123", log.redact("opaque-token-value-123"))
		end)
	end)

	it("redacts secrets in the file", function()
		log.error("auth", "failed with Bearer SECRET")
		assert.is_nil(read(path):find("SECRET", 1, true))
	end)

	it("rotates a log larger than 1 MiB into a single .1 file", function()
		vim.fn.mkdir(dir, "p")
		vim.fn.writefile({ string.rep("x", 1024 * 1024 + 10) }, path)
		assert.is_true(log.error("net", "after rotation"))
		assert.are.equal(1, vim.fn.filereadable(path .. ".1"))
		assert.is_truthy(read(path):find("after rotation", 1, true))
		assert.is_true(vim.uv.fs_stat(path).size < 1024)
	end)
end)
