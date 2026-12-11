local refs = require("kcrew.ui.refs")

describe("kcrew.ui.refs", function()
	describe("extract", function()
		it("finds path:line and path:first-last", function()
			local found = refs.extract("see lua/kcrew/init.lua:12 and src/a.ts:3-9.")
			assert.are.equal(2, #found)
			assert.are.same({ "lua/kcrew/init.lua", 12, 12 }, { found[1].path, found[1].first, found[1].last })
			assert.are.same({ "src/a.ts", 3, 9 }, { found[2].path, found[2].first, found[2].last })
		end)

		it("ignores URLs", function()
			assert.are.same({}, refs.extract("http://127.0.0.1:5476/api"))
		end)

		it("does not treat shell syntax as part of a path", function()
			local found = refs.extract("run `x; rm -rf /:3` and $(evil):4")
			for _, ref in ipairs(found) do
				assert.is_nil(ref.path:find("[;$()` ]"))
			end
		end)

		it("gives the column span of each reference", function()
			local line = "at a.lua:5 now"
			local found = refs.extract(line)
			assert.are.equal("a.lua:5", line:sub(found[1].col, found[1].end_col))
		end)
	end)

	describe("at", function()
		it("returns the reference under the cursor only", function()
			local line = "x a.lua:5 y"
			assert.are.equal("a.lua", refs.at(line, 4).path)
			assert.is_nil(refs.at(line, 1))
			assert.is_nil(refs.at(line, 11))
		end)
	end)

	describe("resolve", function()
		local root

		before_each(function()
			root = vim.fn.resolve(vim.fn.tempname())
			vim.fn.mkdir(root .. "/src", "p")
			vim.fn.writefile({ "x" }, root .. "/src/a.lua")
			vim.fn.writefile({ "secret" }, root .. "/../kcrew-outside.txt")
		end)

		after_each(function()
			vim.fn.delete(root, "rf")
			vim.fn.delete(root .. "/../kcrew-outside.txt")
		end)

		it("resolves a file inside the project", function()
			assert.are.equal(root .. "/src/a.lua", refs.resolve("src/a.lua", root))
		end)

		it("refuses a path that climbs out of the project", function()
			assert.is_nil(refs.resolve("../kcrew-outside.txt", root))
			assert.is_nil(refs.resolve("src/../../kcrew-outside.txt", root))
		end)

		it("refuses control characters and empty paths", function()
			assert.is_nil(refs.resolve("src/a.lua\nrm", root))
			assert.is_nil(refs.resolve("", root))
		end)

		it("refuses a missing file and a directory", function()
			assert.is_nil(refs.resolve("src/missing.lua", root))
			assert.is_nil(refs.resolve("src", root))
		end)

		it("never runs a hostile name: it is only a missing file", function()
			for _, hostile in ipairs({ "; rm -rf x", "$(touch pwned)", "`touch pwned`", "a|b" }) do
				assert.is_nil(refs.resolve(hostile, root))
			end
			assert.is_nil(vim.uv.fs_stat(root .. "/pwned"))
		end)

		it("accepts an absolute path to an existing file", function()
			assert.are.equal(root .. "/src/a.lua", refs.resolve(root .. "/src/a.lua", root))
		end)
	end)
end)
