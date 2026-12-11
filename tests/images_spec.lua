local helpers = require("tests.helpers")

describe("pasting an image in the message box", function()
	local images, input, dir, calls, real_system, restore, clipboard

	before_each(function()
		helpers.unload({ "kcrew" })
		require("kcrew.config").reset()
		dir = vim.fn.resolve(vim.fn.tempname())
		require("kcrew.config").get().input.image_dir = dir
		images = require("kcrew.core.images")
		input = require("kcrew.ui.input")
		require("kcrew.ui.files").load = function() end
		input.reset()
		images.reset()
		calls = {}
		vim.o.clipboard = "unnamedplus"
		clipboard = "image"
		real_system = vim.system
		---@diagnostic disable-next-line: duplicate-set-field
		vim.system = function(cmd, _, on_exit)
			table.insert(calls, cmd)
			local path = cmd[#cmd]
			if clipboard == "image" then
				vim.fn.writefile({ "png" }, path)
			end
			vim.schedule(function()
				on_exit({ code = 0, stdout = clipboard == "image" and "ok\n" or "none\n", stderr = "" })
			end)
			return {}
		end
		_, restore = helpers.capture_notifications()
		require("kcrew.core.chats").send = function() end
		vim.cmd("silent! %bwipeout!")
	end)

	after_each(function()
		vim.system = real_system
		vim.o.clipboard = ""
		restore()
		vim.cmd("silent! %bwipeout!")
		vim.fn.delete(dir, "rf")
	end)

	---@return integer buf
	local function box()
		input.open("mate")
		vim.cmd.stopinsert()
		return vim.api.nvim_get_current_buf()
	end

	local function settle()
		vim.wait(500, function()
			return false
		end)
	end

	it("inserts an @path to a PNG in the temp folder with <C-v> in Insert mode", function()
		local buf = box()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "look: " })
		vim.api.nvim_win_set_cursor(0, { 1, 6 })
		vim.api.nvim_feedkeys("A" .. vim.keycode("<C-v>"), "x", false)
		settle()
		local line = vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1]
		local path = line:match("^look: @(%S+%.png) $")
		assert.is_truthy(path)
		assert.are.equal(dir, vim.fs.dirname(path))
		assert.are.equal(1, vim.fn.filereadable(path))
		assert.is_true(vim.tbl_contains({ "osascript", "pngpaste" }, calls[1][1]))
	end)

	it("pastes after the cursor with p in Normal mode", function()
		local buf = box()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "ab" })
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		vim.api.nvim_feedkeys("p", "x", false)
		settle()
		assert.is_truthy(vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1]:match("^a@%S+%.png b$"))
	end)

	it("falls back to the register when the clipboard holds no image", function()
		clipboard = "none"
		local buf = box()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "ab" })
		vim.fn.setreg("+", "XY")
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		vim.api.nvim_feedkeys("p", "x", false)
		settle()
		assert.are.equal("aXYb", vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1])
		assert.are.same({}, vim.fn.glob(dir .. "/*", false, true))
	end)

	it("does not look at the clipboard for p with another register", function()
		local buf = box()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "ab" })
		vim.fn.setreg("x", "XY")
		vim.api.nvim_win_set_cursor(0, { 1, 0 })
		vim.api.nvim_feedkeys('"xp', "x", false)
		assert.are.equal("aXYb", vim.api.nvim_buf_get_lines(buf, 0, -1, false)[1])
		assert.are.equal(0, #calls)
	end)

	it("deletes the images older than the limit, and only those", function()
		vim.fn.mkdir(dir, "p")
		local old, fresh, other = dir .. "/paste-old.png", dir .. "/paste-new.png", dir .. "/notes.png"
		for _, path in ipairs({ old, fresh, other }) do
			vim.fn.writefile({ "x" }, path)
		end
		local past = os.time() - 48 * 3600
		vim.uv.fs_utime(old, past, past)
		vim.uv.fs_utime(other, past, past)
		images.cleanup()
		assert.are.equal(0, vim.fn.filereadable(old))
		assert.are.equal(1, vim.fn.filereadable(fresh))
		assert.are.equal(1, vim.fn.filereadable(other))
	end)

	it("deletes a sent image on exit, never a file outside the folder", function()
		vim.fn.mkdir(dir, "p")
		local inside = dir .. "/paste-a.png"
		local outside = vim.fn.tempname() .. "-paste-b.png"
		vim.fn.writefile({ "x" }, inside)
		vim.fn.writefile({ "x" }, outside)
		images.mark_sent("see @" .. inside .. " and @" .. outside)
		images.purge_sent()
		assert.are.equal(0, vim.fn.filereadable(inside))
		assert.are.equal(1, vim.fn.filereadable(outside))
		vim.fn.delete(outside)
	end)

	it("marks the images of a sent message", function()
		local chats = require("kcrew.core.chats")
		chats.send = function(_, _, cb)
			cb(true)
		end
		vim.fn.mkdir(dir, "p")
		local path = dir .. "/paste-c.png"
		vim.fn.writefile({ "x" }, path)
		local buf = box()
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "see @" .. path })
		input.send(buf)
		images.purge_sent()
		assert.are.equal(0, vim.fn.filereadable(path))
	end)

	it("keeps its insert keys when another plugin remaps them on InsertEnter", function()
		local buf = box()
		vim.keymap.set("i", "<C-k>", "<Nop>", { buffer = buf, desc = "other" })
		vim.keymap.set("i", "<C-f>", "<Nop>", { buffer = buf, desc = "other" })
		vim.cmd.startinsert()
		vim.cmd("doautocmd InsertEnter")
		settle()
		for _, lhs in ipairs({ "<C-v>", "<CR>", "<C-h>", "<C-j>", "<C-k>", "<C-l>", "<C-f>" }) do
			local map = vim.fn.maparg(lhs, "i", false, true)
			assert.is_truthy((map.desc or ""):find("^Kcrew"), lhs .. " was overwritten")
		end
	end)

	it("rejects bad options", function()
		local errors = require("kcrew.config").setup({ input = { image_max_age_hours = 0, image_dir = "" } })
		assert.are.equal(2, #errors)
	end)
end)
