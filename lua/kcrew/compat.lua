local M = {}

---@alias KcrewCompat "tested"|"newer"|"older"|"unknown"

---@type { kirocrew: string[] }
M.TESTED = { kirocrew = { "0.14" } }

---@param text string?
---@return { major: integer, minor: integer, patch: integer }?
function M.parse(text)
	local major, minor, patch = (text or ""):match("(%d+)%.(%d+)%.?(%d*)")
	if not major then
		return nil
	end
	return { major = tonumber(major), minor = tonumber(minor), patch = tonumber(patch) or 0 }
end

---@param a { major: integer, minor: integer }
---@param b { major: integer, minor: integer }
---@return integer negative when a < b, 0 when equal, positive when a > b
local function compare(a, b)
	if a.major ~= b.major then
		return a.major - b.major
	end
	return a.minor - b.minor
end

---@param text string? Output of `kirocrew --version`
---@return KcrewCompat
function M.classify(text)
	local version = M.parse(text)
	if not version then
		return "unknown"
	end
	local lowest, highest
	for _, tested in ipairs(M.TESTED.kirocrew) do
		local parsed = M.parse(tested .. ".0")
		if parsed then
			if compare(version, parsed) == 0 then
				return "tested"
			end
			if not lowest or compare(parsed, lowest) < 0 then
				lowest = parsed
			end
			if not highest or compare(parsed, highest) > 0 then
				highest = parsed
			end
		end
	end
	if highest and compare(version, highest) > 0 then
		return "newer"
	end
	return "older"
end

return M
