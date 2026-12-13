local errors = require("kcrew.gateway.errors")

local M = {}

M.system = require("kcrew.exe").spawn

M.CONNECT_TIMEOUT_S = 2
M.DEFAULT_TIMEOUT_S = 10

---@class KcrewHttpRequest
---@field method string?
---@field url string
---@field headers table<string, string>?
---@field json table|string?
---@field timeout_s integer?
---@field stream boolean? Do not buffer the answer (`curl -N`)

---@class KcrewHttpResponse
---@field status integer
---@field headers table<string, string> Names in lower case
---@field body string
---@field json any?
---@field streaming boolean? True when the body is an event stream that was cut after the headers

---@param value string
---@return string
function M.quote(value)
	local escaped = value:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
	return '"' .. escaped .. '"'
end

---@param opts KcrewHttpRequest
---@return string? stdin curl configuration: headers and body never go through argv
---@return KcrewGatewayError? err
function M.config_text(opts)
	local lines = {}
	local names = vim.tbl_keys(opts.headers or {})
	table.sort(names)
	for _, name in ipairs(names) do
		local value = opts.headers[name]
		if name:find("[\r\n:]") or value:find("[\r\n]") then
			return nil, errors.new("E_PROTOCOL", "HTTP", "refusing a header with a line break or a colon in its name")
		end
		table.insert(lines, "header = " .. M.quote(name .. ": " .. value))
	end
	if opts.json ~= nil then
		local body = opts.json
		if type(body) ~= "string" then
			body = vim.json.encode(body)
		end
		table.insert(lines, "json = " .. M.quote(body))
	end
	return table.concat(lines, "\n") .. "\n"
end

---@param opts KcrewHttpRequest
---@return string[]
function M.argv(opts)
	local argv = { "curl", "-sS", "-i" }
	if opts.stream then
		table.insert(argv, "-N")
	end
	vim.list_extend(argv, {
		"-K",
		"-",
		"--noproxy",
		"127.0.0.1",
		"--connect-timeout",
		tostring(M.CONNECT_TIMEOUT_S),
		"--max-time",
		tostring(opts.timeout_s or M.DEFAULT_TIMEOUT_S),
		"-X",
		opts.method or "GET",
		opts.url,
	})
	return argv
end

---@param raw string Output of `curl -i`, read as bytes: text mode would turn the CRLF of the HTTP framing into LF
---@return KcrewHttpResponse? response
---@return KcrewGatewayError? err
function M.parse(raw)
	local position = 1
	while true do
		local head_end = raw:find("\r\n\r\n", position, true)
		if not head_end then
			return nil, errors.new("E_PROTOCOL", "HTTP", "malformed HTTP response")
		end
		local head = raw:sub(position, head_end - 1)
		local status = tonumber(head:match("^HTTP/[%d%.]+ (%d%d%d)"))
		if not status then
			return nil, errors.new("E_PROTOCOL", "HTTP", "malformed HTTP status line")
		end
		if status < 200 then
			position = head_end + 4
		else
			local headers = {}
			for line in head:gmatch("[^\r\n]+") do
				local name, value = line:match("^([^:]+):%s*(.*)$")
				if name then
					headers[name:lower()] = value
				end
			end
			local body = raw:sub(head_end + 4)
			local response = { status = status, headers = headers, body = body }
			if body ~= "" and (headers["content-type"] or ""):find("json", 1, true) then
				local ok, decoded = pcall(vim.json.decode, body)
				if ok then
					response.json = decoded
				end
			end
			return response, nil
		end
	end
end

---@param code integer curl exit code
---@param stderr string
---@return KcrewGatewayError
function M.curl_error(code, stderr)
	if code == 7 then
		return errors.new("E_OFFLINE", "HTTP", "connection refused")
	end
	if code == 28 then
		return errors.new("E_TIMEOUT", "HTTP", "the gateway did not answer in time")
	end
	local first = vim.trim((stderr or ""):match("[^\r\n]+") or "")
	return errors.new("E_PROTOCOL", "HTTP", string.format("curl failed (code %d): %s", code, first:sub(1, 160)))
end

---@param opts KcrewHttpRequest
---@param cb fun(response: KcrewHttpResponse?, err: KcrewGatewayError?)
function M.request(opts, cb)
	local stdin, config_err = M.config_text(opts)
	if not stdin then
		vim.schedule(function()
			cb(nil, config_err)
		end)
		return
	end
	local started, start_err = pcall(M.system, M.argv(opts), { stdin = stdin }, function(result)
		vim.schedule(function()
			if result.code ~= 0 then
				return cb(nil, M.curl_error(result.code, result.stderr))
			end
			local response, parse_err = M.parse(result.stdout or "")
			if response then
				cb(response, nil)
			else
				cb(nil, parse_err)
			end
		end)
	end)
	if not started then
		vim.schedule(function()
			cb(nil, errors.new("E_CLI", "HTTP", "curl could not be started: " .. tostring(start_err)))
		end)
	end
end

---@param raw string
---@return KcrewHttpResponse? Headers of an event stream once they are complete
local function stream_head(raw)
	local position = 1
	while true do
		local head_end = raw:find("\r\n\r\n", position, true)
		if not head_end then
			return nil
		end
		local head = raw:sub(position, head_end - 1)
		local status = tonumber(head:match("^HTTP/[%d%.]+ (%d%d%d)"))
		if not status then
			return nil
		end
		if status >= 200 then
			local headers = {}
			for line in head:gmatch("[^\r\n]+") do
				local name, value = line:match("^([^:]+):%s*(.*)$")
				if name then
					headers[name:lower()] = value
				end
			end
			if (headers["content-type"] or ""):find("text/event-stream", 1, true) then
				return { status = status, headers = headers, body = "", streaming = true }
			end
			return nil
		end
		position = head_end + 4
	end
end

---Like `request`, but an event-stream answer is cut as soon as its headers arrive: the gateway keeps
---running the turn it started (D-004), and the plugin follows it by reading the history.
---@param opts KcrewHttpRequest
---@param cb fun(response: KcrewHttpResponse?, err: KcrewGatewayError?)
function M.request_detached(opts, cb)
	local stdin, config_err = M.config_text(opts)
	if not stdin then
		vim.schedule(function()
			cb(nil, config_err)
		end)
		return
	end
	local streamed = vim.tbl_extend("force", {}, opts, { stream = true })
	local raw, settled, process = "", false, nil

	local function settle(response, err)
		if settled then
			return
		end
		settled = true
		cb(response, err)
	end

	local started, handle = pcall(M.system, M.argv(streamed), {
		stdin = stdin,
		stdout = function(_, data)
			if not data or settled then
				return
			end
			raw = raw .. data
			local head = stream_head(raw)
			if head then
				vim.schedule(function()
					settle(head, nil)
					if process then
						pcall(process.kill, process, 15)
					end
				end)
			end
		end,
	}, function(result)
		vim.schedule(function()
			if settled then
				return
			end
			if result.code ~= 0 then
				return settle(nil, M.curl_error(result.code, result.stderr))
			end
			local response, parse_err = M.parse(raw)
			settle(response, parse_err)
		end)
	end)
	if not started then
		vim.schedule(function()
			settle(nil, errors.new("E_CLI", "HTTP", "curl could not be started: " .. tostring(handle)))
		end)
		return
	end
	process = handle
end

return M
