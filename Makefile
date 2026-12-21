.PHONY: check fmt clippy test vim-check vim-test vim-core defcompile core-verify

check: fmt clippy test vim-check

# The Vim half of `check`, as one target.  CI's Vim job runs exactly this, so a
# new test file is wired up here and nowhere else.
vim-check: core-verify defcompile vim-core vim-test

fmt:
	cargo fmt --all -- --check

clippy:
	cargo clippy --all-targets --locked -- -D warnings

test:
	cargo test --locked

.PHONY: vim-ruff
vim-ruff:
	cargo build --locked --bin simplecc-daemon
	vim -Nu NONE -n -i NONE -es -S test/ruff_diagnostic.vim

.PHONY: vim-pyright workbench
vim-pyright:
	cargo build --locked --bin simplecc-daemon
	vim -Nu NONE -n -i NONE -es -S test/pyright_selections.vim

# Run the installed suite against a temporary project and a real Git index.
workbench:
	SIMPLECC_TEST_WORKBENCH=1 python3 ../simplemulti/tests/with_tty.py test/pyright_selections.vim

.PHONY: vim-finder
vim-finder:
	SIMPLECC_TEST_FINDER=1 vim -Nu NONE -n -i NONE -es -S test/diagnostic_picker.vim

vim-test:
	vim -Nu NONE -n -i NONE -es -S test/file_rename.vim
	vim -Nu NONE -n -i NONE -es -S test/vim9_smoke.vim
	vim -Nu NONE -n -i NONE -es -S test/default_insert_keys.vim
	vim -Nu NONE -n -i NONE -es -S test/buffer_words.vim
	vim -Nu NONE -n -i NONE -es -S test/completion_items.vim
	vim -Nu NONE -n -i NONE -es -S test/diagnostics_store.vim
	vim -Nu NONE -n -i NONE -es -S test/project_diagnostics.vim
	vim -Nu NONE -n -i NONE -es -S test/project_navigation.vim
	vim -Nu NONE -n -i NONE -es -S test/diagnostic_picker.vim
	vim -Nu NONE -n -i NONE -es -S test/workspace_symbols.vim
	vim -Nu NONE -n -i NONE -es -S test/daemon_restart.vim
	vim -Nu NONE -n -i NONE -es -S test/stale_props.vim
	vim -Nu NONE -n -i NONE -es -S test/range_requests.vim
	vim -Nu NONE -n -i NONE -es -S test/code_action_identity.vim
	vim -Nu NONE -n -i NONE -es -S test/save_pipeline.vim
	vim -Nu NONE -n -i NONE -es -S test/save_write_ack.vim
	python3 test/save_insert_pty.py
	vim -Nu NONE -n -i NONE -es -S test/resource_operations.vim
	vim -Nu NONE -n -i NONE -es -S test/viewport_hints.vim
	vim -Nu NONE -n -i NONE -es -S test/native_options.vim
	vim -Nu NONE -n -i NONE -es -S test/native_popups.vim
	vim -Nu NONE -n -i NONE -es -S test/native_popup_cards.vim
	vim -Nu NONE -n -i NONE -es -S test/documentation_viewer.vim
	vim -Nu NONE -n -i NONE -es -S test/popup_request_lifecycle.vim
	vim -Nu NONE -n -i NONE -es -S test/decorations.vim
	vim -Nu NONE -n -i NONE -es -S test/reference_selection.vim
	vim -Nu NONE -n -i NONE -es -S test/health_doctor.vim
	vim -Nu NONE -n -i NONE -es -S test/change_sync.vim
	vim -Nu NONE -n -i NONE -es -S test/remote_paths.vim
	vim -Nu NONE -n -i NONE -es -S test/remote_lifecycle.vim
	vim -Nu NONE -n -i NONE -es -S test/plugin_reload.vim
	vim -Nu NONE -n -i NONE -es -S test/project_trust.vim

# ---------------------------------------------------------------------------
# simplecore: the vendored daemon supervisor shared by the simple* suite.
#   https://github.com/beamiter/simplecore
# Regenerate with ../.simplecore/vendor.sh; never edit autoload/simplecc/core.vim.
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
