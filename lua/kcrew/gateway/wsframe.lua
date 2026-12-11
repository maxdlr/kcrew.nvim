local bit = require("bit")

local M = {}

M.OP = { CONTINUATION = 0, TEXT = 1, BINARY = 2, CLOSE = 8, PING = 9, PONG = 10 }
M.MAX_PAYLOAD = 8 * 1024 * 1024

---@class KcrewWsFrame
---@field fin boolean
---@field opcode integer
---@field payload string

---@param payload string
---@param key string 4 bytes
---@return string
local function mask(payload, key)
	local k1, k2, k3, k4 = key:byte(1, 4)
	local keys = { k1, k2, k3, k4 }
	local out, chunk = {}, {}
	for index = 1, #payload do
		chunk[#chunk + 1] = string.char(bit.bxor(payload:byte(index), keys[(index - 1) % 4 + 1]))
		if #chunk == 4096 then
			out[#out + 1] = table.concat(chunk)
			chunk = {}
		end
	end
	out[#out + 1] = table.concat(chunk)
	return table.concat(out)
end

M.mask = mask

---@param opcode integer
---@param payload string
---@param key string? 4 random bytes: a client must mask, a server must not
---@param fin boolean? Defaults to true
---@return string
function M.encode(opcode, payload, key, fin)
	local first = (fin == false and 0 or 0x80) + opcode
	local length = #payload
	local mask_bit = key and 0x80 or 0
	local head
	if length < 126 then
		head = string.char(first, mask_bit + length)
	elseif length < 65536 then
		head = string.char(first, mask_bit + 126, bit.rshift(length, 8), bit.band(length, 255))
	else
		head = string.char(
			first,
			mask_bit + 127,
			0,
			0,
			0,
			0,
			bit.band(bit.rshift(length, 24), 255),
			bit.band(bit.rshift(length, 16), 255),
			bit.band(bit.rshift(length, 8), 255),
			bit.band(length, 255)
		)
	end
	if key then
		return head .. key .. mask(payload, key)
	end
	return head .. payload
end

---@class KcrewWsParser
---@field buffer string
---@field require_mask boolean
---@field failed string?

---@param opts { require_mask: boolean? }?
---@return KcrewWsParser
function M.new_parser(opts)
	return { buffer = "", require_mask = opts and opts.require_mask or false }
end

---@param parser KcrewWsParser
---@return KcrewWsFrame? frame
---@return string? err
local function next_frame(parser)
	local buffer = parser.buffer
	if #buffer < 2 then
		return nil, nil
	end
	local b1, b2 = buffer:byte(1, 2)
	if bit.band(b1, 0x70) ~= 0 then
		return nil, "reserved bits set"
	end
	local opcode = bit.band(b1, 0x0F)
	local known = opcode <= 2 or (opcode >= 8 and opcode <= 10)
	if not known then
		return nil, "unknown opcode " .. opcode
	end
	local masked = bit.band(b2, 0x80) ~= 0
	if parser.require_mask and not masked then
		return nil, "unmasked frame from a client"
	end
	if not parser.require_mask and masked then
		return nil, "masked frame from the server"
	end
	local length, position = bit.band(b2, 0x7F), 3
	if length == 126 then
		if #buffer < 4 then
			return nil, nil
		end
		local a, b = buffer:byte(3, 4)
		length, position = a * 256 + b, 5
	elseif length == 127 then
		if #buffer < 10 then
			return nil, nil
		end
		local bytes = { buffer:byte(3, 10) }
		if bytes[1] ~= 0 or bytes[2] ~= 0 or bytes[3] ~= 0 or bytes[4] ~= 0 then
			return nil, "frame too large"
		end
		length, position = ((bytes[5] * 256 + bytes[6]) * 256 + bytes[7]) * 256 + bytes[8], 11
	end
	if length > M.MAX_PAYLOAD then
		return nil, "frame too large"
	end
	if opcode >= 8 and (length > 125 or bit.band(b1, 0x80) == 0) then
		return nil, "invalid control frame"
	end
	local key
	if masked then
		if #buffer < position + 3 then
			return nil, nil
		end
		key = buffer:sub(position, position + 3)
		position = position + 4
	end
	if #buffer < position + length - 1 then
		return nil, nil
	end
	local payload = buffer:sub(position, position + length - 1)
	parser.buffer = buffer:sub(position + length)
	if key then
		payload = mask(payload, key)
	end
	return { fin = bit.band(b1, 0x80) ~= 0, opcode = opcode, payload = payload }, nil
end

---@param parser KcrewWsParser
---@param data string
---@return KcrewWsFrame[] frames Complete frames, in order
---@return string? err Protocol violation: the connection must be closed
function M.feed(parser, data)
	if parser.failed then
		return {}, parser.failed
	end
	parser.buffer = parser.buffer .. data
	local frames = {}
	while true do
		local frame, err = next_frame(parser)
		if err then
			parser.failed = err
			return frames, err
		end
		if not frame then
			return frames, nil
		end
		frames[#frames + 1] = frame
	end
end

return M
