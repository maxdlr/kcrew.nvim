local helpers = require("tests.helpers")

describe("kcrew.compat", function()
	local compat

	before_each(function()
		helpers.unload({ "kcrew" })
		compat = require("kcrew.compat")
	end)

	it("parses a version out of the CLI output", function()
		assert.are.same({ major = 0, minor = 14, patch = 3 }, compat.parse("kirocrew 0.14.3"))
		assert.are.same({ major = 1, minor = 2, patch = 0 }, compat.parse("1.2"))
		assert.is_nil(compat.parse("no version here"))
		assert.is_nil(compat.parse(nil))
	end)

	it("classifies the tested series", function()
		assert.are.equal("tested", compat.classify("kirocrew 0.14.3"))
		assert.are.equal("tested", compat.classify("0.14.0"))
	end)

	it("classifies newer and older versions", function()
		assert.are.equal("newer", compat.classify("0.15.0"))
		assert.are.equal("newer", compat.classify("1.0.0"))
		assert.are.equal("older", compat.classify("0.13.9"))
	end)

	it("classifies garbage as unknown", function()
		assert.are.equal("unknown", compat.classify("???"))
		assert.are.equal("unknown", compat.classify(nil))
	end)
end)
