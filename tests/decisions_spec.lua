local helpers = require("tests.helpers")
local support = require("tests.support")

describe("approvals and questions (api)", function()
	local approvals, questions, client, requests, reply

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		approvals = require("kcrew.api.approvals")
		questions = require("kcrew.api.questions")
		client = require("kcrew.gateway.client")
		requests = {}
		reply = { response = { status = 200, headers = {}, json = { ok = true } } }
		client.request = function(opts, cb)
			table.insert(requests, opts)
			cb(reply.response, reply.err)
		end
	end)

	describe("approvals.decode", function()
		it("reads the pending approval of the real slot row", function()
			local row = support.json_fixture("slot_row_pending_approval.json")
			local approval = approvals.decode(row.pending_approval_info)
			assert.are.equal("4", approval.request_id)
			assert.are.equal("touch spike-approval.txt", approval.tool)
			assert.are.equal("native", approval.origin)
			assert.are.equal("touch spike-approval.txt", approvals.subject(approval))
		end)

		it("accepts a numeric request id and refuses a row without one", function()
			assert.are.equal("7", approvals.decode({ request_id = 7 }).request_id)
			assert.is_nil(approvals.decode({ tool = "x" }))
			assert.is_nil(approvals.decode("nope"))
			assert.is_nil(approvals.decode(nil))
		end)
	end)

	describe("approvals.is_destructive", function()
		local patterns = require("kcrew.config").get().approval.confirm

		local function check(command)
			return approvals.is_destructive({ tool = "t", input = vim.json.encode({ command = command }) }, patterns)
		end

		it("flags the commands of the default list", function()
			for _, command in ipairs({
				"rm -rf build",
				"git push origin main",
				"git reset --hard HEAD~1",
				"git clean -fd",
				"sudo reboot",
				"dd if=/dev/zero of=/dev/disk2",
			}) do
				assert.is_true(check(command), command)
			end
		end)

		it("lets ordinary commands through", function()
			for _, command in ipairs({ "ls -la", "touch notes.txt", "git status", "echo format", "cat farm.txt" }) do
				assert.is_false(check(command), command)
			end
		end)

		it("ignores an invalid pattern instead of failing", function()
			assert.is_false(approvals.is_destructive({ tool = "x", input = "" }, { "[" }))
		end)
	end)

	describe("approvals.writes_outside", function()
		local function write(path, extra)
			return {
				tool = "Write",
				input = vim.json.encode(vim.tbl_extend("force", { path = path, content = "x" }, extra or {})),
			}
		end

		it("lets a write inside the roots through, relative or absolute", function()
			assert.is_false(approvals.writes_outside(write("src/a.lua"), { "/work/project" }))
			assert.is_false(approvals.writes_outside(write("/work/project/src/a.lua"), { "/work/project" }))
			assert.is_false(approvals.writes_outside(write("/bot/ws/n.md", { cwd = "/bot/ws" }), { "/work/project" }))
		end)

		it("flags a write outside every root, including a `..` escape", function()
			assert.is_true(approvals.writes_outside(write("/etc/hosts"), { "/work/project" }))
			assert.is_true(approvals.writes_outside(write("../other/a.lua"), { "/work/project" }))
			assert.is_true(approvals.writes_outside(write("/work/project-evil/a"), { "/work/project" }))
		end)

		it("ignores tools that only read, and inputs it cannot read", function()
			assert.is_false(
				approvals.writes_outside({ tool = "Read", input = vim.json.encode({ path = "/etc/hosts" }) }, { "/w" })
			)
			assert.is_false(approvals.writes_outside({ tool = "x", input = "not json" }, { "/w" }))
		end)
	end)

	describe("approvals.decide", function()
		it("posts the minimal body verified against the gateway", function()
			local ok
			approvals.decide("member-mate.x", "4", "approved", function(value)
				ok = value
			end)
			assert.is_true(ok)
			assert.are.equal("/api/chat/slots/member-mate.x/approve", requests[1].path)
			assert.are.same({ action = "approved", request_id = "4" }, requests[1].json)
		end)

		it("reports a refusal without echoing the body", function()
			reply.response = { status = 409, headers = {}, json = { code = "stale", error = "SECRET" } }
			local err
			approvals.decide("k", "1", "rejected", function(_, e)
				err = e
			end)
			assert.is_truthy(err.message:find("409", 1, true))
			assert.is_nil(err.message:find("SECRET", 1, true))
		end)
	end)

	describe("questions", function()
		it("decodes the pending question of the real gateway", function()
			local card = questions.decode(support.json_fixture("question_pending.json").pending[1])
			assert.are.equal("00000000000000000000000000000006", card.ask_id)
			assert.are.equal("COLOR", card.questions[1].header)
			assert.are.same(
				{ "Red", "Blue" },
				vim.tbl_map(function(option)
					return option.label
				end, card.questions[1].options)
			)
			assert.is_false(card.questions[1].multi)
		end)

		it("decodes a question_card frame and rejects junk", function()
			local frame
			for _, line in ipairs(vim.split(support.read_fixture("ws_turn_question.jsonl"), "\n")) do
				local record = vim.json.decode(line)
				if record.msg.type == "question_card" then
					frame = record.msg.data
				end
			end
			assert.are.equal("COLOR", questions.decode(frame).questions[1].header)
			assert.is_nil(questions.decode({ ask_id = "x" }))
			assert.is_nil(questions.decode({ ask_id = "x", questions = { { nope = 1 } } }))
			assert.is_nil(questions.decode(nil))
		end)

		it("reads the first pending question, or none", function()
			reply.response = { status = 200, headers = {}, json = support.json_fixture("question_pending.json") }
			local card
			questions.pending("k", function(value)
				card = value
			end)
			assert.are.equal("COLOR", card.questions[1].header)
			reply.response = { status = 200, headers = {}, json = { pending = {} } }
			questions.pending("k", function(value)
				card = value
			end)
			assert.is_nil(card)
		end)

		it("answers with the shape verified against the gateway", function()
			local ok
			questions.answer("member-mate.x", "ask1", { ["Which color?"] = "Blue" }, function(value)
				ok = value
			end)
			assert.is_true(ok)
			assert.are.equal("/api/chat/slots/member-mate.x/question/answer", requests[1].path)
			assert.are.same({ ask_id = "ask1", answers = { ["Which color?"] = "Blue" } }, requests[1].json)
		end)

		it("dismisses with the documented shape", function()
			questions.dismiss("k", "ask1", function() end)
			assert.are.same({ ask_id = "ask1", dismissed = true }, requests[1].json)
		end)

		it("reports a refused answer", function()
			reply.response = { status = 404, headers = {}, json = {} }
			local err
			questions.answer("k", "a", {}, function(_, e)
				err = e
			end)
			assert.is_truthy(err.message:find("404", 1, true))
		end)
	end)
end)
