local M = {}

---@alias KcrewCompat "tested"|"newer"|"older"|"major"|"unknown"
---@alias KcrewVersionKind "gateway"|"cli"

---@type { gateway: string[], cli: string[] }
M.TESTED = { gateway = { "0.15" }, cli = { "0.14" } }

---Lowest `honcho.api_version` kcrew works with
M.HONCHO_API = 1

---@return string? problem Set when honcho is installed but its API is older than kcrew needs
function M.honcho_problem()
	local ok, honcho = pcall(require, "honcho")
	if not ok or type(honcho) ~= "table" then
		return nil
	end
	local version = honcho.api_version
	if type(version) == "number" and version >= M.HONCHO_API then
		if type(honcho.has) == "function" and honcho.has("focus") and honcho.has("float") then
			return nil
		end
		return "honcho.nvim has no focus and float parts: update maxdlr/honcho.nvim"
	end
	return string.format(
		"honcho.nvim API v%s is older than the v%d kcrew needs: update maxdlr/honcho.nvim",
		tostring(version or "?"),
		M.HONCHO_API
	)
end

---@param text string?
---@return { major: integer, minor: integer, patch: integer }?
function M.parse(text)
	local major, minor, patch = (text or ""):match("(%d+)%.(%d+)%.?(%d*)")
	if not major then
		return nil
	end
	return { major = tonumber(major), minor = tonumber(minor), patch = tonumber(patch) or 0 }
end

---@param text string? Version string, or the output of `--version`
---@param kind KcrewVersionKind? Defaults to the gateway
---@return KcrewCompat tested: a tested series · newer: same major, later minor · older: same major, earlier minor · major: another major version · unknown: unreadable
function M.classify(text, kind)
	local version = M.parse(text)
	if not version then
		return "unknown"
	end
	local lowest, highest
	for _, series in ipairs(M.TESTED[kind or "gateway"]) do
		local parsed = M.parse(series .. ".0")
		if parsed then
			if parsed.major == version.major and parsed.minor == version.minor then
				return "tested"
			end
			if not lowest or parsed.minor < lowest.minor then
				lowest = parsed
			end
			if not highest or parsed.minor > highest.minor then
				highest = parsed
			end
		end
	end
	if not highest or version.major ~= highest.major then
		return "major"
	end
	return version.minor > highest.minor and "newer" or "older"
end

---@param kind KcrewVersionKind?
---@return string
function M.series(kind)
	return table.concat(M.TESTED[kind or "gateway"], ", ")
end

return M
