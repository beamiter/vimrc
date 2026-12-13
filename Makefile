.PHONY: build install check workspace-sync virtual-tree runtime-exec transport-bridge integration-events install-guard suite-check workspace-picker buffer-picker vim-finder

build:
	cargo build --release --locked

install: build
	./install.sh

check:
	cargo fmt --all -- --check
	cargo clippy --all-targets --locked -- -D warnings
	cargo test --locked
	vim -Nu NONE -n -i NONE -es -S tests/defcompile.vim
	$(MAKE) workspace-sync
	$(MAKE) workspace-picker
	$(MAKE) buffer-picker
	$(MAKE) virtual-tree
	python3 tests/tree_confirm.py
	python3 tests/conditional_save.py
	$(MAKE) runtime-exec
	$(MAKE) command-lifecycle
	$(MAKE) transport-bridge
	$(MAKE) integration-events
	$(MAKE) install-guard

workspace-sync:
	PATH="$(CURDIR)/tests/fixtures:$$PATH" \
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	SIMPLEREMOTE_TEST_TARGET="fixture-target" \
	vim -Nu NONE -n -i NONE -es -S tests/workspace_sync.vim

workspace-picker:
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	vim -Nu NONE -n -i NONE -es -V1 -S tests/workspace_picker.vim

vim-finder: export SIMPLEREMOTE_TEST_FINDER = 1
buffer-picker vim-finder:
	PATH="$(CURDIR)/tests/fixtures:$$PATH" \
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	SIMPLEREMOTE_TEST_TARGET="fixture-target" \
	vim -Nu NONE -n -i NONE -es -S tests/buffer_picker.vim

virtual-tree:
	PATH="$(CURDIR)/tests/fixtures:$$PATH" \
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	SIMPLEREMOTE_TEST_TARGET="fixture-target" \
	vim -Nu NONE -n -i NONE -es -S tests/virtual_tree.vim

runtime-exec:
	cargo build --locked
	PATH="$(CURDIR)/tests/fixtures:$$PATH" \
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	SIMPLEREMOTE_TEST_TARGET="fixture-target" \
	vim -Nu NONE -n -i NONE -es -S tests/runtime_exec.vim

transport-bridge:
	cargo build --locked
	PATH="$(CURDIR)/tests/fixtures:$$PATH" \
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	SIMPLEREMOTE_TEST_TARGET="fixture-target" \
	vim -Nu NONE -n -i NONE -es -S tests/transport_bridge.vim

integration-events:
	cargo build --locked
	PATH="$(CURDIR)/tests/fixtures:$$PATH" \
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	SIMPLEREMOTE_TEST_TARGET="fixture-target" \
	vim -Nu NONE -n -i NONE -es -S tests/integration_events.vim

# The installer replaces a daemon Vim is running, so what it refuses to install
# is part of the gate.  The daemon's own --self-test runs first: install.sh
# gates on it, and a daemon that cannot answer it turns the strongest check the
# installer makes into one that always fails.
install-guard:
	cargo build --locked
	target/debug/simpleremote-daemon --self-test
	sh tests/install_guard.sh

# Cross-plugin integration against the real siblings.  Deliberately outside
# `check`: that gate has to pass in a checkout holding this plugin alone,
# which is what CI runs.  Siblings that are not installed are skipped and
# named in the report.
suite-check:
	cargo build --locked
	PATH="$(CURDIR)/tests/fixtures:$$PATH" \
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	SIMPLEREMOTE_TEST_TARGET="fixture-target" \
	vim -Nu NONE -n -i NONE -es -S tests/suite_integration.vim

.PHONY: command-lifecycle
command-lifecycle:
	cargo build --locked
	PATH="$(CURDIR)/tests/fixtures:$$PATH" \
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	SIMPLEREMOTE_TEST_TARGET="fixture-target" \
	vim -Nu NONE -n -i NONE -es -S tests/command_lifecycle.vim

# Real daemon integration with an explicitly selected SimpleTreesitter checkout.
# Keep this separate from check, which must also run without sibling plugins.
.PHONY: treesitter-eol
SIMPLETREESITTER_TEST_ROOT ?= $(abspath ../simpletreesitter)
treesitter-eol:
	cargo build --locked
	cargo build --locked --manifest-path "$(SIMPLETREESITTER_TEST_ROOT)/Cargo.toml"
	PATH="$(CURDIR)/tests/fixtures:$$PATH" \
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	SIMPLEREMOTE_TEST_TARGET="fixture-target" \
	SIMPLETREESITTER_TEST_ROOT="$(SIMPLETREESITTER_TEST_ROOT)" \
	vim -Nu NONE -n -i NONE -es -S tests/treesitter_remote_eol.vim

# Real remote daemon/agent and EditorConfig, with local fixture SSH.
.PHONY: editorconfig-format
SIMPLEEDITORCONFIG_TEST_ROOT ?= $(abspath ../simpleeditorconfig)
editorconfig-format:
	cargo build --locked
	PATH="$(CURDIR)/tests/fixtures:$$PATH" \
	SIMPLEREMOTE_TEST_ROOT="$(CURDIR)" \
	SIMPLEREMOTE_TEST_TARGET="fixture-target" \
	SIMPLEEDITORCONFIG_TEST_ROOT="$(SIMPLEEDITORCONFIG_TEST_ROOT)" \
	vim -Nu NONE -n -i NONE -es -S tests/editorconfig_remote_format.vim
