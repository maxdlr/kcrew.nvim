local bit = require("bit")

local band, bor, bxor, bnot = bit.band, bit.bor, bit.bxor, bit.bnot
local lshift, rshift, rol = bit.lshift, bit.rshift, bit.rol

local M = {}

---@param text string
---@return string 20 raw bytes
function M.digest(text)
	local h0, h1, h2, h3, h4 = 0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0
	local length = #text
	local padding = "\128" .. string.rep("\0", (55 - length) % 64)
	local bits = length * 8
	local tail = padding
		.. string.char(
			0,
			0,
			0,
			0,
			band(rshift(bits, 24), 255),
			band(rshift(bits, 16), 255),
			band(rshift(bits, 8), 255),
			band(bits, 255)
		)
	local message = text .. tail
	local words = {}
	for offset = 1, #message, 64 do
		for index = 0, 15 do
			local a, b, c, d = message:byte(offset + index * 4, offset + index * 4 + 3)
			words[index] = bor(lshift(a, 24), lshift(b, 16), lshift(c, 8), d)
		end
		for index = 16, 79 do
			words[index] = rol(bxor(words[index - 3], words[index - 8], words[index - 14], words[index - 16]), 1)
		end
		local a, b, c, d, e = h0, h1, h2, h3, h4
		for index = 0, 79 do
			local f, k
			if index < 20 then
				f, k = bor(band(b, c), band(bnot(b), d)), 0x5A827999
			elseif index < 40 then
				f, k = bxor(b, c, d), 0x6ED9EBA1
			elseif index < 60 then
				f, k = bor(band(b, c), band(b, d), band(c, d)), 0x8F1BBCDC
			else
				f, k = bxor(b, c, d), 0xCA62C1D6
			end
			local temp = bit.tobit(rol(a, 5) + f + e + k + words[index])
			e, d, c, b, a = d, c, rol(b, 30), a, temp
		end
		h0, h1, h2, h3, h4 = bit.tobit(h0 + a), bit.tobit(h1 + b), bit.tobit(h2 + c), bit.tobit(h3 + d), bit.tobit(h4 + e)
	end
	local out = {}
	for _, word in ipairs({ h0, h1, h2, h3, h4 }) do
		table.insert(
			out,
			string.char(band(rshift(word, 24), 255), band(rshift(word, 16), 255), band(rshift(word, 8), 255), band(word, 255))
		)
	end
	return table.concat(out)
end

return M
