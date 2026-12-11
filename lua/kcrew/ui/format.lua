local M = {}

---@param now integer Epoch seconds
---@param timestamp integer? Epoch seconds
---@return string
function M.ago(now, timestamp)
	if not timestamp then
		return ""
	end
	local seconds = math.max(0, now - timestamp)
	if seconds < 60 then
		return string.format("%d s", seconds)
	end
	if seconds < 3600 then
		return string.format("%d min", math.floor(seconds / 60))
	end
	if seconds < 86400 then
		return string.format("%d h", math.floor(seconds / 3600))
	end
	if seconds < 172800 then
		return "yesterday"
	end
	return string.format("%d d", math.floor(seconds / 86400))
end

---@param seconds integer
---@return string
function M.elapsed(seconds)
	if seconds < 60 then
		return string.format("%ds", seconds)
	end
	return string.format("%dm %02ds", math.floor(seconds / 60), seconds % 60)
end

---@param value string
---@param width integer Display columns
---@return string
function M.truncate(value, width)
	local flat = vim.trim((value:gsub("%s+", " ")))
	if width < 1 or vim.fn.strdisplaywidth(flat) <= width then
		return flat
	end
	local chars = vim.fn.strchars(flat)
	while chars > 0 and vim.fn.strdisplaywidth(vim.fn.strcharpart(flat, 0, chars)) > width - 1 do
		chars = chars - 1
	end
	return vim.fn.strcharpart(flat, 0, chars) .. "…"
end

---@param value string
---@param width integer Display columns
---@return string
function M.pad(value, width)
	local missing = width - vim.fn.strdisplaywidth(value)
	return missing > 0 and (value .. string.rep(" ", missing)) or value
end

local RANK = { approval = 1, question = 2, busy = 3, idle = 4 }

---@param bots KcrewBot[]
---@return KcrewBot[] Sorted copy: attention first, then the most recently active
function M.sort(bots)
	local sorted = vim.list_slice(bots)
	table.sort(sorted, function(a, b)
		local rank_a, rank_b = RANK[a.state] or 5, RANK[b.state] or 5
		if rank_a ~= rank_b then
			return rank_a < rank_b
		end
		local active_a, active_b = a.last_active or 0, b.last_active or 0
		if active_a ~= active_b then
			return active_a > active_b
		end
		return a.display:lower() < b.display:lower()
	end)
	return sorted
end

return M
