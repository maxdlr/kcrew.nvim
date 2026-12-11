if vim.g.loaded_kcrew then
	return
end
vim.g.loaded_kcrew = true

vim.api.nvim_create_user_command("Kcrew", function(opts)
	require("kcrew").command(opts.args)
end, {
	nargs = "?",
	desc = "Kcrew launcher, or run one of its subcommands",
	complete = function()
		return require("kcrew").SUBCOMMANDS
	end,
})

vim.api.nvim_create_autocmd("BufReadCmd", {
	group = vim.api.nvim_create_augroup("kcrew_scheme", { clear = true }),
	pattern = "kcrew://*",
	callback = function(args)
		vim.bo[args.buf].buftype = "nofile"
	end,
})
