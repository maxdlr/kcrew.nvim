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

	it("targets the gateway series by default", function()
		assert.are.equal("0.15", compat.series())
		assert.are.equal("0.15", compat.series("gateway"))
		assert.are.equal("0.14", compat.series("cli"))
	end)

	it("classifies the tested gateway series", function()
		assert.are.equal("tested", compat.classify("0.15.0"))
		assert.are.equal("tested", compat.classify("0.15.9", "gateway"))
	end)

	it("keeps the CLI series apart from the gateway series", function()
		assert.are.equal("tested", compat.classify("kirocrew 0.14.3", "cli"))
		assert.are.equal("older", compat.classify("kirocrew 0.14.3", "gateway"))
	end)

	it("classifies a later minor as newer and an earlier minor as older", function()
		assert.are.equal("newer", compat.classify("0.16.0"))
		assert.are.equal("newer", compat.classify("0.40.1"))
		assert.are.equal("older", compat.classify("0.14.9"))
		assert.are.equal("older", compat.classify("0.9.0"))
	end)

	it("classifies another major version as major", function()
		assert.are.equal("major", compat.classify("1.0.0"))
		assert.are.equal("major", compat.classify("2.3.4"))
	end)

	it("classifies garbage as unknown", function()
		assert.are.equal("unknown", compat.classify("???"))
		assert.are.equal("unknown", compat.classify(nil))
	end)

	it("accepts the honcho API it needs and warns on an older one", function()
		local honcho = require("honcho")
		local saved = honcho.api_version
		assert.is_nil(compat.honcho_problem())
		honcho.api_version = compat.HONCHO_API - 1
		assert.is_truthy(compat.honcho_problem():find("older", 1, true))
		honcho.api_version = saved
	end)
end)
