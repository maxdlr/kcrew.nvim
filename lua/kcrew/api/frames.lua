local M = {}

---Frames the plugin understands or deliberately ignores. Anything else is counted, never an error.
---@type table<string, boolean>
M.KNOWN = {
	slots = true,
	chat_message = true,
	chat_chunk = true,
	chat_status = true,
	chat_done = true,
	chat_segment = true,
	chat_message_update = true,
	tool_call = true,
	tool_result = true,
	refresh = true,
	notification = true,
	slot_read = true,
	member_projection = true,
	members_subscribed = true,
	["slot_projection/subscribed"] = true,
	slot_projection = true,
	session_projection = true,
	activity_event = true,
	context_usage = true,
	["shared_crew.send_state"] = true,
	["shared_crew.decision"] = true,
	approval_resolved = true,
	question_card = true,
	dashboard = true,
}

---@class KcrewFrame
---@field type string
---@field data any

---@param text string
---@return KcrewFrame? frame
function M.decode(text)
	local ok, decoded = pcall(vim.json.decode, text)
	if not ok or type(decoded) ~= "table" or type(decoded.type) ~= "string" then
		return nil
	end
	return { type = decoded.type, data = decoded.data }
end

---@param data any
---@return string? slot_key
function M.slot_of(data)
	if type(data) == "table" and type(data.slot) == "string" and data.slot ~= "" then
		return data.slot
	end
	return nil
end

return M
