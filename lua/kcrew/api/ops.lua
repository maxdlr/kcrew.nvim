local config = require("kcrew.config")
local errors = require("kcrew.gateway.errors")

local M = {}

M.system = vim.system
M.TIMEOUT_MS = 15000

M.USAGE_GROUPS = { "day", "model", "agent", "channel", "session" }

---@class KcrewUsageRow
---@field key string
---@field credits number
---@field turns integer

---@class KcrewUsage
---@field by string `day`, `model`, `agent`, `channel` or `session`
---@field from string
---@field to string
---@field rows KcrewUsageRow[]
---@field credits number
---@field turns integer
---@field truncated boolean

---@param payload any Output of `kirocrew usage --json`
---@return KcrewUsage?
---@return KcrewGatewayError?
function M.decode_usage(payload)
	if type(payload) ~= "table" or type(payload.rows) ~= "table" or type(payload.totals) ~= "table" then
		return nil, errors.new("E_PROTOCOL", "Ops", "unexpected output of `kirocrew usage --json`")
	end
	local rows = {}
	for _, row in ipairs(payload.rows) do
		if type(row) == "table" and type(row.key) == "string" then
			table.insert(rows, {
				key = row.key,
				credits = type(row.credits) == "number" and row.credits or 0,
				turns = type(row.turns) == "number" and row.turns or 0,
			})
		end
	end
	return {
		by = type(payload.by) == "string" and payload.by or "day",
		from = type(payload.from) == "string" and payload.from or "",
		to = type(payload.to) == "string" and payload.to or "",
		rows = rows,
		credits = type(payload.totals.credits) == "number" and payload.totals.credits or 0,
		turns = type(payload.totals.turns) == "number" and payload.totals.turns or 0,
		truncated = payload.truncated == true,
	},
		nil
end

---Runs `kirocrew <args>` and hands back its standard output. Only the three reads below call it.
---@param args string[]
---@param cb fun(stdout: string?, err: KcrewGatewayError?)
local function run(args, cb)
	local command = { config.get().kirocrew_bin }
	vim.list_extend(command, args)
	local started, err = pcall(M.system, command, { text = true, timeout = M.TIMEOUT_MS }, function(result)
		vim.schedule(function()
			if result.code ~= 0 then
				local detail = vim.trim(result.stderr or "")
				return cb(
					nil,
					errors.new(
						"E_CLI",
						"Ops",
						"`kirocrew " .. args[1] .. "` failed" .. (detail ~= "" and (": " .. detail:sub(1, 200)) or "")
					)
				)
			end
			cb(result.stdout or "", nil)
		end)
	end)
	if not started then
		vim.schedule(function()
			cb(nil, errors.new("E_CLI", "Ops", "`" .. command[1] .. "` could not be started: " .. tostring(err)))
		end)
	end
end

---@param opts { days: integer?, by: string? }
---@param cb fun(usage: KcrewUsage?, err: KcrewGatewayError?)
function M.usage(opts, cb)
	local args = { "usage", "--json", "--days", tostring(opts.days or 7) }
	if opts.by and opts.by ~= "day" then
		vim.list_extend(args, { "--by", opts.by })
	end
	run(args, function(stdout, err)
		if err or not stdout then
			return cb(nil, err)
		end
		local ok, payload = pcall(vim.json.decode, stdout)
		if not ok then
			return cb(nil, errors.new("E_PROTOCOL", "Ops", "`kirocrew usage --json` did not print JSON"))
		end
		cb(M.decode_usage(payload))
	end)
end

---@param cb fun(text: string?, err: KcrewGatewayError?)
function M.lessons(cb)
	run({ "learn", "list" }, cb)
end

---@param cb fun(text: string?, err: KcrewGatewayError?)
function M.crons(cb)
	run({ "cron", "list" }, cb)
end

return M
