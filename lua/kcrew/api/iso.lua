local M = {}

---@param year integer
---@param month integer
---@param day integer
---@return integer Days since 1970-01-01 (proleptic Gregorian calendar)
local function days_from_civil(year, month, day)
	if month <= 2 then
		year = year - 1
	end
	local era = math.floor(year / 400)
	local year_of_era = year - era * 400
	local shifted = month + (month > 2 and -3 or 9)
	local day_of_year = math.floor((153 * shifted + 2) / 5) + day - 1
	local day_of_era = year_of_era * 365 + math.floor(year_of_era / 4) - math.floor(year_of_era / 100) + day_of_year
	return era * 146097 + day_of_era - 719468
end

---@param text any ISO 8601 date-time such as `2026-12-11T12:25:44.985068+00:00`
---@return integer? Epoch seconds (UTC, fraction dropped); nil when unreadable
function M.parse(text)
	if type(text) ~= "string" then
		return nil
	end
	local year, month, day, hour, minute, second, rest =
		text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)(.*)$")
	if not year then
		return nil
	end
	local y, mo, d = tonumber(year) or 0, tonumber(month) or 0, tonumber(day) or 0
	local h, mi, s = tonumber(hour) or 0, tonumber(minute) or 0, tonumber(second) or 0
	if mo < 1 or mo > 12 or d < 1 or d > 31 or h > 23 or mi > 59 or s > 60 then
		return nil
	end
	rest = rest:gsub("^[%.,]%d+", "")
	local offset = 0
	if rest ~= "" and rest ~= "Z" then
		local sign, oh, om = rest:match("^([+-])(%d%d):?(%d%d)$")
		if not sign then
			return nil
		end
		offset = (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "-" and -1 or 1)
	end
	return days_from_civil(y, mo, d) * 86400 + h * 3600 + mi * 60 + s - offset
end

return M
