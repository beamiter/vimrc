.PHONY: check defcompile test mappings nomappings perf replace julia-quotes surround vim-multi

check: defcompile test mappings nomappings perf replace julia-quotes surround rewrap

# Ex mode can hide the active Visual mode from <ScriptCmd> mappings.
surround:
	vim -N -u NONE -n -i NONE --not-a-term -S tests/surround.vim -c cquit </dev/null >/dev/null 2>&1

vim-multi:
	SIMPLEPAIRS_TEST_MULTI=1 vim -N -u NONE -n -i NONE --not-a-term -S tests/surround.vim -c cquit </dev/null >/dev/null 2>&1

defcompile:
	vim -N -u NONE -n -i NONE -es -S tests/defcompile.vim

test:
	vim -N -u NONE -n -i NONE -es -S tests/vim_smoke.vim

# Both of these decide what happens at load time, before any mapping is used,
# so each needs a Vim that has not sourced the plugin yet: the plugin file
# returns early on g:loaded_simplepairs, and g:simplepairs_default_mappings is
# read once.  Hence two targets rather than two more blocks in vim_smoke.vim.
mappings:
	vim -N -u NONE -n -i NONE -es -S tests/vim_mappings.vim

nomappings:
	vim -N -u NONE -n -i NONE -es -S tests/vim_nomappings.vim

perf:
	vim -N -u NONE -n -i NONE -es -S tests/perf.vim

# Insert mappings must preserve native Replace/Virtual Replace semantics.
replace:
	vim -N -u NONE -n -i NONE -es -S tests/replace_mode.vim

# Julia adjoint and character-literal behavior through real insert mappings.
julia-quotes:
	vim -N -u NONE -n -i NONE -es -S tests/julia_quotes.vim

.PHONY: rewrap
rewrap:
	vim -N -u NONE -n -i NONE -es -S tests/rewrap.vim
