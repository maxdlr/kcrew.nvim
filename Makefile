NVIM ?= nvim
MASON_BIN ?= $(HOME)/.local/share/nvim/mason/bin
STYLUA ?= $(shell command -v stylua 2>/dev/null || echo $(MASON_BIN)/stylua)
LUALS ?= $(shell command -v lua-language-server 2>/dev/null || echo $(MASON_BIN)/lua-language-server)

.PHONY: test fmt fmt-check check health live live-send

test:
	$(NVIM) --headless --noplugin -u tests/minimal_init.lua \
		-c "PlenaryBustedDirectory tests/ { minimal_init = 'tests/minimal_init.lua', sequential = true }"

fmt:
	$(STYLUA) lua plugin tests

fmt-check:
	$(STYLUA) --check lua plugin tests

check:
	VIMRUNTIME="$$($(NVIM) --headless --noplugin -u NONE -c 'echo $$VIMRUNTIME' -c 'qa!' 2>&1)" \
		$(LUALS) --check lua plugin --configpath "$(CURDIR)/.luarc.json" --checklevel Warning

health:
	$(NVIM) --headless --noplugin -u tests/minimal_init.lua -c "runtime plugin/kcrew.lua" \
		-c "checkhealth kcrew" -c "%print" -c "qa!"

live:
	$(NVIM) --headless --noplugin -u tests/minimal_init.lua -l tests/live.lua

live-send:
	$(NVIM) --headless --noplugin -u tests/minimal_init.lua -l tests/live_send.lua
