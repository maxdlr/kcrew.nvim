local format = require("kcrew.ui.format")

describe("kcrew.ui.format", function()
	describe("ago", function()
		local now = 1000000

		it("counts seconds, minutes, hours and days", function()
			assert.are.equal("0 s", format.ago(now, now))
			assert.are.equal("59 s", format.ago(now, now - 59))
			assert.are.equal("1 min", format.ago(now, now - 60))
			assert.are.equal("59 min", format.ago(now, now - 3599))
			assert.are.equal("1 h", format.ago(now, now - 3600))
			assert.are.equal("23 h", format.ago(now, now - 86399))
			assert.are.equal("yesterday", format.ago(now, now - 86400))
			assert.are.equal("yesterday", format.ago(now, now - 172799))
			assert.are.equal("2 d", format.ago(now, now - 172800))
			assert.are.equal("40 d", format.ago(now, now - 40 * 86400))
		end)

		it("is empty without a timestamp and never negative", function()
			assert.are.equal("", format.ago(now, nil))
			assert.are.equal("0 s", format.ago(now, now + 500))
		end)
	end)

	describe("truncate", function()
		it("leaves a short text alone", function()
			assert.are.equal("hello", format.truncate("hello", 10))
		end)

		it("cuts a long text with an ellipsis within the width", function()
			local cut = format.truncate("abcdefghijklmnop", 8)
			assert.are.equal("abcdefg…", cut)
			assert.is_true(vim.fn.strdisplaywidth(cut) <= 8)
		end)

		it("flattens line breaks and repeated spaces", function()
			assert.are.equal("a b c", format.truncate("a\n\n b\t c  ", 20))
		end)

		it("never splits a multi-byte character", function()
			local cut = format.truncate("éléphant à la plage", 6)
			assert.is_true(vim.fn.strdisplaywidth(cut) <= 6)
			assert.is_true(vim.fn.strchars(cut) == vim.fn.strchars(cut, true))
			assert.is_true(vim.fn.strcharpart(cut, vim.fn.strchars(cut) - 1) == "…")
		end)

		it("counts wide characters as two columns", function()
			local cut = format.truncate("😀😀😀😀😀", 5)
			assert.is_true(vim.fn.strdisplaywidth(cut) <= 5)
		end)

		it("returns the flattened text for a non-positive width", function()
			assert.are.equal("abc", format.truncate("abc", 0))
		end)
	end)

	describe("pad", function()
		it("pads to the display width", function()
			assert.are.equal("ab   ", format.pad("ab", 5))
			assert.are.equal("é    ", format.pad("é", 5))
			assert.are.equal("abcdef", format.pad("abcdef", 3))
		end)
	end)

	describe("sort", function()
		---@param display string
		---@param state string
		---@param active integer?
		local function bot(display, state, active)
			return { display = display, state = state, last_active = active }
		end

		it("puts what needs attention first, then recent activity", function()
			local sorted = format.sort({
				bot("idle old", "idle", 10),
				bot("busy", "busy", 5),
				bot("idle new", "idle", 90),
				bot("question", "question", 1),
				bot("approval", "approval", 2),
			})
			local names = vim.tbl_map(function(b)
				return b.display
			end, sorted)
			assert.are.same({ "approval", "question", "busy", "idle new", "idle old" }, names)
		end)

		it("puts bots with no activity last among equals, then by name", function()
			local sorted = format.sort({ bot("b", "idle", nil), bot("a", "idle", nil), bot("c", "idle", 3) })
			local names = vim.tbl_map(function(b)
				return b.display
			end, sorted)
			assert.are.same({ "c", "a", "b" }, names)
		end)

		it("does not modify its input", function()
			local input = { bot("b", "idle", 1), bot("a", "busy", 2) }
			format.sort(input)
			assert.are.equal("b", input[1].display)
		end)
	end)
end)
