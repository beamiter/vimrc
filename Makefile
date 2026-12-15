.PHONY: check defcompile test regressions mappings prompt-changes selections loclist transform

check: defcompile test regressions mappings selections prompt-changes filter loclist transform

defcompile:
	vim -N -u NONE -n -i NONE -es -S tests/defcompile.vim

# Some Vim builds make input() return immediately for non-tty stdin,
# even with the whole answer already queued with feedkeys().
test:
	python3 tests/with_tty.py tests/vim_smoke.vim

# Needs a 351 KB single line and a 20000-line buffer to put a wall-clock budget
# on <C-n>; the smoke test's two-line fixture is far too small for either
# quadratic scan to show up in.
regressions:
	vim -N -u NONE -n -i NONE -es -S tests/regressions.vim

mappings:
	vim -N -u NONE -n -i NONE -es -S tests/mappings.vim

prompt-changes:
	python3 tests/prompt_changes.py

# Ex mode can hide the active Visual mode from <ScriptCmd> mappings.
selections:
	vim -N -u NONE -n -i NONE --not-a-term -S tests/selections.vim -c cquit </dev/null >/dev/null 2>&1
	vim -N -u NONE -n -i NONE -es -S tests/search.vim

.PHONY: workbench
workbench:
	vim -N -u NONE -n -i NONE -es -S tests/workbench.vim

.PHONY: filter
filter:
	vim -N -u NONE -n -i NONE -es -S tests/filter.vim
	vim -N -u NONE -n -i NONE -es -S tests/refine.vim

loclist:
	vim -N -u NONE -n -i NONE -es -S tests/loclist.vim

transform:
	vim -N -u NONE -n -i NONE -es -S tests/transform.vim
