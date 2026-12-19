.PHONY: check fmt clippy test vim-test vim-config vim-batch vim-parallel vim-lazy vim-order vim-profile vim-workbench vim-core defcompile core-verify

check: core-verify fmt clippy test defcompile vim-core vim-test vim-config vim-batch vim-parallel vim-lazy vim-order vim-profile vim-workbench

vim-parallel:
	cargo build --locked
	python3 tests/parallel_install.py

fmt:
	cargo fmt --all -- --check

clippy:
	cargo clippy --all-targets --locked -- -D warnings

test:
	cargo test --locked

vim-test:
	vim -Nu NONE -n -i NONE -es -S tests/vim_smoke.vim

vim-config:
	vim -Nu NONE -n -i NONE -es -S tests/vim_config.vim

# Install/update batches end to end against a scripted daemon: the completion
# event and its result dictionary, the synchronous bang, and activation of a
# freshly installed plugin in the running session.
vim-batch:
	vim -Nu NONE -n -i NONE -es -S tests/vim_batch.vim
	vim -Nu NONE -n -i NONE -es -S tests/vim_retry.vim
	vim -Nu NONE -n -i NONE -es -S tests/vim_failures.vim

# Lazy loading past `for`/`on`: autocommand events and the re-fire that lets the
# plugin's own handler see the occurrence that woke it, triggers bound to insert
# or cmdline mode only, and declared dependency ordering.
vim-lazy:
	vim -Nu NONE -n -i NONE -es -S tests/vim_lazy.vim

# Eager plugins are sourced by Vim's startup scan of 'runtimepath', but by
# simpleplug#End() itself once VimEnter has passed — the two must agree on the
# order, or re-sourcing a vimrc changes which plugin overrides which.  Only a
# real startup shows it, so this one drives a child Vim whose vimrc re-sources
# itself from a VimEnter autocommand.
vim-order:
	vim -Nu NONE -n -i NONE -es -S tests/vim_order.vim

# :PlugProfile.  An eager plugin is sourced by Vim's own 'runtimepath' scan,
# which runs after the vimrc and before -S, so the case the report exists for
# cannot be reproduced from a test script: this one starts a child Vim with a
# real vimrc and reads the report back out of it.
vim-profile:
	vim -Nu NONE -n -i NONE -es -S tests/vim_profile.vim

# Cached native-host progress, concurrency and stale-response guards.
vim-workbench:
	vim -Nu NONE -n -i NONE -es -S tests/vim_workbench.vim
	vim -Nu NONE -n -i NONE -es -S tests/vim_browse.vim

.PHONY: vim-finder
vim-finder:
	SIMPLEPLUG_TEST_FINDER=1 vim -Nu NONE -n -i NONE -es -S tests/vim_browse.vim

# ---------------------------------------------------------------------------
# simplecore: the vendored daemon supervisor shared by the simple* suite.
#   https://github.com/beamiter/simplecore
# Regenerate with ../.simplecore/vendor.sh; never edit autoload/simpleplug/core.vim.
#
# These lines are vendored too.  They are the tail of this Makefile — nothing
# above the banner belongs to the bundle — and `.simplecore.manifest` records
# them as a `footer` fragment.  Until it did, they were the one bundle member
# copied by hand and hashed by nothing, so core-verify could not see them
# drift; nine plugins carried an installer in the same position.
# ---------------------------------------------------------------------------

# The bundle is copied into each plugin rather than shared by reference, so
# that every plugin stays independently installable.  Copies drift silently
# unless something checks them, and one such copy went unnoticed long enough
# for the whole .simplecore directory to go missing before it had a repository
# of its own: .simplecore.manifest pins the sha256 of every vendored file, and
# this target fails the build when a copy no longer matches.
#
#   git clone https://github.com/beamiter/simplecore ../.simplecore
#   ../.simplecore/vendor.sh --check    # suite-wide drift
#   ../.simplecore/vendor.sh            # re-vendor
#
# Whole files are plain `sha256sum -c` records.  A fragment — a run of lines
# inside a file the plugin itself owns, like this footer — is recorded as
# `footer <lines> <sha256>  <path>` and checked against the tail of <path>.
core-verify:
	@awk ' \
	  /^[[:space:]]*(\#|$$)/ { next } \
	  $$1 == "version" && NF == 2 && $$2 ~ /^[1-9][0-9]*$$/ { versions++; next } \
	  length($$1) == 64 && $$1 !~ /[^0-9a-f]/ && NF == 2 { files++; next } \
	  $$1 == "footer" && NF == 4 && $$2 ~ /^[1-9][0-9]*$$/ \
	    && length($$3) == 64 && $$3 !~ /[^0-9a-f]/ { footers++; next } \
	  { bad = 1 } \
	  END { if (bad || versions != 1 || files == 0 || footers != 1) { \
	    print ".simplecore.manifest: invalid or incomplete bundle records" > "/dev/stderr"; exit 1 } } \
	' .simplecore.manifest
	@records=$$(grep -cE '^[0-9a-f]{64}' .simplecore.manifest); \
	checked=$$(grep -cE '^[0-9a-f]{64}  ' .simplecore.manifest); \
	test "$$records" = "$$checked" || { \
	  echo ".simplecore.manifest: $$((records - checked)) hash record(s) not checked" >&2; \
	  echo "  a record whose separator is not exactly two spaces is dropped by the" >&2; \
	  echo "  reader below and would verify green while its file went unchecked." >&2; \
	  exit 1; }
	@grep -E '^[0-9a-f]{64}  ' .simplecore.manifest | sha256sum -c --quiet
	@awk '$$1 == "footer" { print $$2, $$3, $$4 }' .simplecore.manifest \
	| while read -r lines sum path; do \
		test -f "$$path" && fragment=$$(tail -n "$$lines" "$$path") || exit 1; \
		test "$$(printf '%s\n' "$$fragment" | sha256sum | cut -d' ' -f1)" = "$$sum" \
		|| { echo "$$path: FAILED (simplecore footer)" >&2; exit 1; }; \
	done
	@echo "simplecore: bundle v$$(awk '$$1 == "version" { print $$2 }' .simplecore.manifest) verified"

# core-verify proves this repository is internally consistent: every vendored
# copy still matches the manifest written beside it.  It cannot prove freshness.
# A plugin that misses a re-vendor keeps verifying its own stale copy for ever,
# and stays green doing it, because the bundle is deliberately not required to
# be present for the build to work.  This target is the other half, for when it
# is present; `check` cannot depend on it without making the bundle a build
# dependency, which is the coupling the vendoring exists to avoid.
SIMPLECORE_DIR ?= ../.simplecore
core-fresh:
	@if [ -x "$(SIMPLECORE_DIR)/vendor.sh" ]; then \
	  SIMPLECORE_SUITE="$(patsubst %/,%,$(dir $(CURDIR)))" \
	    "$(SIMPLECORE_DIR)/vendor.sh" --check "$(notdir $(CURDIR))"; \
	else \
	  echo "simplecore: $(SIMPLECORE_DIR) is not checked out; freshness unverified"; \
	fi

# Supervisor regression suite: liveness, generation guards, backoff restarts,
# the crash-loop breaker, request timeouts, and both outcomes of the protocol
# handshake — the reply that lands, and the deadline that expires and fails the
# start.
vim-core:
	vim -Nu NONE -n -i NONE -es -S tests/vim_core.vim

# Vim9 compiles def bodies lazily, so a type error in a cold branch stays
# hidden until a user reaches it.  :defcompile surfaces it here instead.
defcompile:
	vim -Nu NONE -n -i NONE -es -S tests/defcompile.vim

.PHONY: core-verify core-fresh vim-core defcompile
