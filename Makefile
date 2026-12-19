.PHONY: check defcompile test lifecycle remote config doc-tags

check: doc-tags defcompile test lifecycle remote config

# Vim help uses *word* as a global tag definition, not Markdown emphasis.
# Generate tags in a scratch directory so the gate catches accidental prose
# tags.  doc/tags is installation output in this repository and is ignored.
doc-tags:
	@set -eu; tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' 0; \
	cp doc/*.txt "$$tmp/"; \
	DOC_TAGS_TMP="$$tmp" vim -Nu NONE -n -i NONE -es \
	  -c 'execute "helptags " .. fnameescape($$DOC_TAGS_TMP)' -c 'qa!' </dev/null; \
	status=0; \
	foreign=$$(awk -F'\t' '$$1 !~ /^(simpleterminal|g:simpleterminal|g:SimpleTerminal|:SimpleTerminal|<Plug>\(simpleterminal)/ { print $$1 }' "$$tmp/tags"); \
	if [ -n "$$foreign" ]; then \
	  echo "doc: *word* in prose defined a global help tag: $$foreign" >&2; status=1; fi; \
	[ $$status -eq 0 ] && echo "doc: help tags are valid and plugin-scoped"

defcompile:
	vim -N -u NONE -n -i NONE -es -S tests/defcompile.vim

test:
	vim -N -u NONE -n -i NONE -es -S tests/vim_smoke.vim
	vim -N -u NONE -n -i NONE -es -S tests/picker.vim
	vim -N -u NONE -n -i NONE -es -S tests/project.vim

.PHONY: vim-finder
vim-finder:
	SIMPLETERMINAL_TEST_FINDER=1 vim -N -u NONE -n -i NONE -es -S tests/picker.vim
	SIMPLETERMINAL_TEST_FINDER=1 vim -N -u NONE -n -i NONE -es -S tests/project.vim
	vim -N -u NONE -n -i NONE -es -S tests/session_selection.vim

lifecycle:
	vim -N -u NONE -n -i NONE -es -S tests/lifecycle.vim

remote:
	vim -N -u NONE -n -i NONE -es -S tests/remote.vim

config:
	vim -N -u NONE -n -i NONE -es -S tests/config.vim
