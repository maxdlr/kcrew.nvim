if vim.g.loaded_kcrew then
	return
end
vim.g.loaded_kcrew = true

vim.api.nvim_create_user_command("Kcrew", function(opts)
	local range = opts.range > 0 and { line1 = opts.line1, line2 = opts.line2 } or nil
	require("kcrew").command(opts.args, range, opts.bang)
end, {
	nargs = "*",
	range = true,
	bang = true,
	desc = "Kcrew launcher, or run one of its subcommands",
	complete = function(arglead, cmdline)
		return require("kcrew").complete(arglead, cmdline)
	end,
})

for _, name in ipairs(require("kcrew.actions").NAMES) do
	vim.keymap.set("n", "<Plug>(kcrew-" .. name:gsub("_", "-") .. ")", function()
		require("kcrew.actions")[name]()
	end, { desc = "Kcrew: " .. name:gsub("_", " ") })
end

vim.api.nvim_create_autocmd("BufReadCmd", {
	group = vim.api.nvim_create_augroup("kcrew_scheme", { clear = true }),
	pattern = "kcrew://*",
	callback = function(args)
		vim.bo[args.buf].buftype = "nofile"
		if require("kcrew.ui.ops").parse(args.file) then
			return require("kcrew.ui.ops").attach_uri(args.buf, args.file)
		end
		local artifact = require("kcrew.ui.artifacts").parse(args.file)
		if artifact then
			return require("kcrew.ui.artifacts").attach(args.buf, artifact)
		end
		local slug, kind = require("kcrew.ui.inspect").parse(args.file)
		if slug and kind then
			return require("kcrew.ui.inspect").attach(args.buf, slug, kind)
		end
		require("kcrew.ui.chat").attach_uri(args.buf, args.file)
	end,
})
