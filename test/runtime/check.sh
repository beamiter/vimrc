#!/usr/bin/env bash
# Run standalone feature tests using only JVide's runtime and daemon.
# Pass service names to select a subset, e.g. check.sh simpletree simplegit.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd -P)
export JVIDE_TEST_DAEMON="$root/target/release/jvide-daemon"
if [[ ! -x $JVIDE_TEST_DAEMON ]]; then
  JVIDE_TEST_DAEMON="$root/target/debug/jvide-daemon"
fi
if [[ ! -x $JVIDE_TEST_DAEMON ]]; then
  echo 'Build jvide-daemon first with ./utils/build.sh or cargo build --locked' >&2
  exit 1
fi

umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
unset DISPLAY WAYLAND_DISPLAY SSH_CONNECTION SSH_CLIENT SSH_TTY SSH_AUTH_SOCK
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_CONFIG_GLOBAL
export GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 TERM=xterm SHELL=/bin/sh
export SIMPLEREMOTE_TEST_TARGET=fixture-target VIMRC_SKIP_UPDATE_CHECK=1
shopt -s nullglob

# Tests can source plugin files directly or inspect their own script path.
# Stage a complete runtime and its fixtures away from the checkout. This
# also confines scratch repositories, mock executables, logs and state files.
run_suite() (
  local suite=$1 dir="$scratch/$1" test mode failed=0 total=0
  cp -R "$root/runtime" "$dir" || exit 1
  cp -R "$root/test/runtime/$suite" "$dir/tests" || exit 1
  if [[ -e "$root/crates/$suite/Cargo.toml" ]]; then
    cp "$root/crates/$suite/Cargo.toml" "$dir/" || exit 1
  fi
  cd "$dir" || exit 1
  if [[ $suite == simplecc ]]; then
    cp "$root/test/fixtures/simplecc_daemon.sh" tests/fake_daemon.sh || exit 1
  elif [[ $suite == simpleremote ]]; then
    # Never let fixture traffic fall through to a system SSH or SCP client.
    if [[ ! -x tests/fixtures/ssh || ! -x tests/fixtures/scp ]]; then
      echo 'SimpleRemote requires executable local ssh and scp fixtures' >&2
      exit 1
    fi
    export PATH="$dir/tests/fixtures:$PATH" SIMPLEREMOTE_TEST_ROOT="$dir"
  fi
  for test in tests/*.vim tests/vim/*.vim; do
    [[ $test != tests/fixture.vim ]] || continue
    total=$((total + 1))
    HOME="$scratch/$suite-$total"
    export HOME TMPDIR="$HOME/tmp" XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache" XDG_STATE_HOME="$HOME/.local/state"
    export XDG_DATA_HOME="$HOME/.local/share" XDG_RUNTIME_DIR="$HOME/run"
    mkdir -p "$TMPDIR" "$XDG_RUNTIME_DIR" || exit 1
    mode=-es
    case "$suite/${test##*/}" in
      simpleedit/visual_yank.vim|simpleedit/order.vim|simpleedit/sort_field.vim|simpleedit/lines.vim|simpleedit/align.vim)
        mode=--not-a-term ;;
      simpletree/vim_terminal_ui.vim|simplefinder/vim_terminal_ui.vim|simplemarkdown/vim_sections.vim|simplemulti/selections.vim|simplepairs/surround.vim|simplegit/vim_selected_lines_preview.vim)
        mode=--not-a-term ;;
    esac
    if [[ $test == tests/vim_smoke.vim && $suite == simpleplug ]]; then
      # Snapshot tests need a repository with a real HEAD.
      git init -q || exit 1
      git -c user.name=JVide -c user.email=test@example.invalid commit --allow-empty -qm fixture || exit 1
    fi
    # The environment variable is read by Vim, so paths need no Ex escaping.
    # shellcheck disable=SC2016
    if ! timeout 60s vim -Nu NONE -i NONE -n "$mode" \
        --cmd 'let g:jvide_daemon_path = $JVIDE_TEST_DAEMON' \
        -S "$test" -c 'cquit!' </dev/null >"$HOME/output" 2>&1; then
      echo "FAIL $suite/$test" >&2
      tail -c 2500 "$HOME/output" >&2
      for log in tests/*errors*.log "$TMPDIR"/*errors*; do tail -n 15 "$log" >&2; done
      failed=1
    fi
  done
  printf '%s — %d tests\n' "$suite" "$total"
  [[ $failed == 0 && $total -gt 0 ]]
)

if [[ $# == 0 ]]; then
  set -- jvide
  for suite in "$root"/test/runtime/simple*/; do set -- "$@" "$(basename "$suite")"; done
fi
failed=0
for suite in "$@"; do
  [[ $suite =~ ^(jvide|simple[a-z]+)$ && -d $root/test/runtime/$suite ]] || exit 2
  run_suite "$suite" || failed=1
done
exit "$failed"
