.PHONY: check defcompile test regressions visual unicode lines

check: defcompile test regressions visual unicode lines symbols

# Run these Visual-mode mappings under the same conditions as visual_yank.
lines:
	vim -N -u NONE -n -i NONE --not-a-term -S tests/lines.vim -c cquit </dev/null >/dev/null 2>&1
	vim -N -u NONE -n -i NONE --not-a-term -S tests/order.vim -c cquit </dev/null >/dev/null 2>&1
	vim -N -u NONE -n -i NONE --not-a-term -S tests/sort_field.vim -c cquit </dev/null >/dev/null 2>&1
	vim -N -u NONE -n -i NONE --not-a-term -S tests/align.vim -c cquit </dev/null >/dev/null 2>&1

defcompile:
	vim -N -u NONE -n -i NONE -es -S tests/defcompile.vim

test:
	vim -N -u NONE -n -i NONE -es -S tests/vim_smoke.vim

regressions:
	vim -N -u NONE -n -i NONE -es -S tests/regressions.vim

# mode() is always "ce" under -es, so what depends on Visual mode needs a real
# Normal-mode session.  With stdin redirected Vim reads its keys from stderr,
# so that is redirected too: a pipe there would block a stalled run for good.
visual:
	vim -N -u NONE -n -i NONE --not-a-term -S tests/visual_yank.vim </dev/null >/dev/null 2>&1

unicode:
	vim -N -u NONE -n -i NONE -es -S tests/unicode_backspace.vim

.PHONY: symbols
symbols:
	vim -N -u NONE -n -i NONE -es -S tests/symbols.vim

.PHONY: vim-finder
vim-finder:
	SIMPLEEDIT_TEST_FINDER=1 vim -N -u NONE -n -i NONE -es -S tests/symbols.vim

.PHONY: vim-multi
vim-multi:
	vim -N -u NONE -n -i NONE -es -S tests/multi_lines.vim
	vim -N -u NONE -n -i NONE -es -S tests/multi_symbols.vim

.PHONY: vim-multi-finder
vim-multi-finder:
	SIMPLEEDIT_TEST_FINDER=1 vim -N -u NONE -n -i NONE -es -S tests/multi_symbols.vim
