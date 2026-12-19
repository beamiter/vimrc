.PHONY: check defcompile test test-folds test-lifecycle

check: defcompile test test-folds test-lifecycle diagnostics bookmarks

defcompile:
	vim -N -u NONE -n -i NONE -es -S tests/defcompile.vim

test:
	vim -N -u NONE -n -i NONE -es -S tests/vim_smoke.vim

# Needs a 20000-line buffer folded down to a handful of rows, which the smoke
# test's four-line fixture cannot provide: on a buffer that never folds, every
# assertion about staying inside the viewport passes without testing anything.
test-folds:
	vim -N -u NONE -n -i NONE -es -S tests/vim_folds.vim

# A real terminal keeps getcharstr() alive while timers change the target.
test-lifecycle:
	python3 tests/jump_lifecycle.py

# Explicit checkout dependency: local runs never clone or silently skip tests.
.PHONY: check-integration test-whichkey vim-multi
check-integration: check test-whichkey vim-multi

vim-multi:
	vim -N -u NONE -n -i NONE -es -S tests/vim_selections.vim
	SIMPLEMOTION_TEST_MULTI=1 python3 tests/jump_lifecycle.py JumpLifecycle.test_selection_replaced_during_hint

test-whichkey:
	python3 tests/whichkey_interaction.py

.PHONY: diagnostics
diagnostics:
	vim -N -u NONE -n -i NONE -es -S tests/diagnostics.vim
	vim -N -u NONE -n -i NONE -es -S tests/results.vim

.PHONY: vim-cc
vim-cc:
	vim -N -u NONE -n -i NONE -es -S tests/vim_cc.vim

.PHONY: bookmarks
bookmarks:
	vim -N -u NONE -n -i NONE -es -S tests/bookmarks.vim
