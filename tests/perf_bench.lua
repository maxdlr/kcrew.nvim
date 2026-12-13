local fixture = require("tests.perf_fixture")
local support = require("tests.support")
local root = vim.fn.getcwd()

---Run: nvim --headless --noplugin -u tests/minimal_init.lua -l tests/perf_bench.lua
---Only fixtures are used: no gateway, no kirocrew binary.
local results = {}

---@param name string
---@param reps integer
---@param fn fun(rep: integer)
local function time(name, reps, fn)
	io.stderr:write("> " .. name .. "\n")
	local samples = {}
	for rep = 1, reps do
		local started = vim.uv.hrtime()
		fn(rep)
		table.insert(samples, (vim.uv.hrtime() - started) / 1e6)
	end
	table.sort(samples)
	table.insert(results, { name, samples[math.ceil(#samples / 2)], samples[#samples] })
	collectgarbage("collect")
end

---@param buf integer
---@param visible boolean? Only the last screen, as the highlighter does when it redraws
local function parse(buf, visible)
	local ok, parser = pcall(vim.treesitter.get_parser, buf, "markdown")
	if ok and parser then
		local last = vim.api.nvim_buf_line_count(buf)
		parser:parse(visible and { math.max(last - 50, 0), last } or true)
	end
end

local chat = fixture.open(70)
local buf, slug = chat.buf, chat.slug
local lines = vim.api.nvim_buf_line_count(buf)
io.write(string.format("fake chat: %d lines, %d messages\n", lines, #chat.chats.get(slug).messages))

local bus = require("kcrew.core.bus")

local view = require("kcrew.ui.chat.state").views[buf]
local function full_render()
	view.render_key = nil
	chat.ui.render(buf)
end
time("full render (build+write+marks)", 5, full_render)
local parse_samples = {}
for _ = 1, 5 do
	full_render()
	local started = vim.uv.hrtime()
	parse(buf)
	table.insert(parse_samples, (vim.uv.hrtime() - started) / 1e6)
end
table.sort(parse_samples)
table.insert(results, { "treesitter parse after full render", parse_samples[3], parse_samples[5] })

local state = require("kcrew.core.chats").get(slug)
local seq = 0
local function chunk()
	seq = seq + 1
	require("kcrew.core.chats").stream_chunk(state, "g1", seq, "streamed words with `code` and lua/kcrew/ui/chat.lua:1 ")
end
for _ = 1, 10 do
	chunk()
end
chat.ui.render(buf)
parse(buf)
time("streaming tick (render + parse)", 5, function()
	chunk()
	chat.ui.render(buf)
	parse(buf)
end)
time("streaming tick (render only)", 5, function()
	chunk()
	chat.ui.render(buf)
end)

local payload = fixture.payload(fixture.rows(100))
local json = vim.json.encode(payload)
local decoded
time("history json decode (" .. math.floor(#json / 1024) .. " KB)", 5, function()
	decoded = vim.json.decode(json)
end)
local page
time("history decode_history (400 msgs)", 5, function()
	page = require("kcrew.api.chat").decode_history(decoded)
end)
local heavy = fixture.rows(60)
for _, row in ipairs(heavy) do
	if row.role == "tool" then
		row.meta.output = string.rep("output line of a tool\n", 40)
	end
end
local heavy_json = vim.json.encode(fixture.payload(heavy))
time("heavy history decode+decode_history (" .. math.floor(#heavy_json / 1024) .. " KB)", 5, function()
	require("kcrew.api.chat").decode_history(vim.json.decode(heavy_json))
end)
time("history merge (no view)", 5, function()
	local chats = require("kcrew.core.chats")
	local other = chats.get("other")
	other.slot_key = "slot-other"
	require("kcrew.api.chat").history = function(_, _, cb)
		cb(vim.deepcopy(page), nil, false)
	end
	chats.refresh("other", function() end)
	other.loaded = false
	other.messages, other.ids = {}, {}
end)

local sessions = require("kcrew.core.sessions")
local frames = require("kcrew.api.frames")
local members = require("kcrew.api.members")
local rows, frame_text =
	{}, vim.json.encode({ type = "chat_chunk", data = { slot = "s1", gen = "g", seq = 1, content = "hello" } })
for number = 1, 50 do
	table.insert(
		rows,
		{ key = "slot-" .. number, running = true, title = "Session " .. number, run_started_ts = 1797000000 }
	)
end
time("slots decode+apply (50 sessions)", 10, function()
	sessions.apply_slots(members.decode_slots(rows))
end)
time("frame decode+track (1000 chunk frames)", 5, function()
	for _ = 1, 1000 do
		local frame = frames.decode(frame_text)
		local key = frames.slot_of(frame.data)
		sessions.note(key, "writing")
	end
end)

local activity = require("kcrew.ui.activity")
state.running = true
time("running indicator repaint", 10, function()
	activity.paint()
end)

local input = require("kcrew.ui.input")
input.open(slug)
local input_buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_lines(input_buf, 0, -1, false, { "a", "b", "c", "d", "e", "f" })
time("input auto-grow (fit)", 10, function()
	input.fit(input_buf)
end)

package.loaded["kcrew.ui.files"] = nil
local files = require("kcrew.ui.files")
local function stall(name, root, git)
	vim.cmd.cd(vim.fn.fnameescape(root))
	files.reset()
	local last, worst = vim.uv.hrtime(), 0
	local timer = assert(vim.uv.new_timer())
	timer:start(1, 1, function()
		local now = vim.uv.hrtime()
		worst = math.max(worst, (now - last) / 1e6)
		last = now
	end)
	local started = vim.uv.hrtime()
	vim.schedule(function() end)
	local list = files.list()
	if files.ready then
		files.when_ready(function() end)
		vim.wait(5000, function()
			return files.ready()
		end, 1)
	end
	local total = (vim.uv.hrtime() - started) / 1e6
	vim.wait(20)
	timer:stop()
	timer:close()
	table.insert(results, { name .. " (longest stall)", worst, total })
	return list
end
local plain = vim.fn.tempname()
for dir = 1, 60 do
	vim.fn.mkdir(plain .. "/d" .. dir, "p")
	for file = 1, 80 do
		vim.fn.writefile({ "x" }, plain .. "/d" .. dir .. "/f" .. file .. ".txt")
	end
end
stall("@file list, no git, 4800 files", plain, false)
vim.fn.system({ "git", "init", "-q", plain })
stall("@file list, git, 4800 files", plain, true)
vim.fn.delete(plain, "rf")

vim.cmd.cd(vim.fn.fnameescape(root))
local dashboard = require("kcrew.ui.dashboard")
local items = {}
for number = 1, 300 do
	table.insert(items, {
		id = "i" .. number,
		title = "Item " .. number,
		state = number % 3 == 0 and "open" or "closed",
		status = "done",
		summary = "S",
		artifacts = {},
		awaits_person = false,
		alive = "closed",
		terminal = number % 3 ~= 0,
		events = { { ts = 1797000000 - number * 60, kind = "report", status = "done", text = "step " .. number } },
	})
end
time("dashboard build (300 items)", 10, function()
	dashboard.build({
		bot = { slug = slug, name = slug, display = "Mate", slot_key = "s", state = "idle" },
		data = {
			goals = require("kcrew.api.inspect").decode_goals(support.json_fixture("member_goals_krs.json")),
			board = { goal = "Ship", items = items },
			activity = {},
			loaded_at = 1797000000,
		},
		waiting = { cards = {} },
		now = 1797000000,
		width = 80,
	})
end)

io.write(string.format("%-48s %9s %9s\n", "operation", "median ms", "max ms"))
for _, row in ipairs(results) do
	io.write(string.format("%-48s %9.2f %9.2f\n", row[1], row[2], row[3]))
end
vim.cmd("qa!")
