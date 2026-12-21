.PHONY: check defcompile test regressions mappings prompt-changes selections loclist transform number history

check: defcompile test regressions mappings selections prompt-changes filter loclist transform number history

# Capture otherwise silent Vim9 errors without changing 'verbose', which
# can turn an empty expand('<cword>') into E348. Each suite ends with qa!
# or cquit. Falling through the script without either is also a failure.
define run_ex
	@echo "Running $(1)"
	@vim -N -u NONE -n -i NONE -es -c "try | source $(1) | catch | call writefile([v:throwpoint, v:exception], '/dev/stderr') | cquit | endtry" -c cquit
endef

defcompile:
	$(call run_ex,tests/defcompile.vim)

# Some Vim builds make input() return immediately for non-tty stdin,
# even with the whole answer already queued with feedkeys().
test:
	python3 tests/with_tty.py tests/vim_smoke.vim

# Needs a 351 KB single line and a 20000-line buffer to put a wall-clock budget
# on <C-n>; the smoke test's two-line fixture is far too small for either
# quadratic scan to show up in.
regressions:
	$(call run_ex,tests/regressions.vim)

mappings:
	$(call run_ex,tests/mappings.vim)

prompt-changes:
	python3 tests/prompt_changes.py

# Ex mode can hide the active Visual mode from <ScriptCmd> mappings.
selections:
	vim -N -u NONE -n -i NONE --not-a-term -S tests/selections.vim -c cquit </dev/null >/dev/null 2>&1
	$(call run_ex,tests/search.vim)

.PHONY: workbench
workbench:
	$(call run_ex,tests/workbench.vim)

.PHONY: filter
filter:
	$(call run_ex,tests/filter.vim)
	$(call run_ex,tests/refine.vim)

loclist:
	$(call run_ex,tests/loclist.vim)
	$(call run_ex,tests/quickfix.vim)

transform:
	$(call run_ex,tests/transform.vim)

number:
	$(call run_ex,tests/number.vim)
	$(call run_ex,tests/adjust.vim)

history:
	$(call run_ex,tests/history.vim)
