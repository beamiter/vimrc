#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
run_full=0

case "${1:-}" in
  "") ;;
  --full) run_full=1 ;;
  --pinned-preflight)
    shift
    exec python3 "$repo_root/utils/pinned-preflight.py" "$@"
    ;;
  -h|--help)
    printf 'Usage: utils/check.sh [--full]\n'
    printf '       utils/check.sh --pinned-preflight SNAPSHOT PRIVATE_HOME\n'
    printf '  --full  also test the bundled runtime with a built jvide-daemon\n'
    exit 0
    ;;
  *)
    printf 'error: unknown option: %s\n' "$1" >&2
    exit 2
    ;;
esac

command -v vim >/dev/null 2>&1 || {
  printf 'error: Vim is required\n' >&2
  exit 1
}

# 测试保持离线：不让配置的更新检查在 CI 里访问网络。
export VIMRC_SKIP_UPDATE_CHECK=1
unset VIMRC_SKIP_PLUGINS

for script in \
  "$repo_root/utils/deps.sh" \
  "$repo_root/utils/path-utils.sh" \
  "$repo_root/utils/build.sh" \
  "$repo_root/utils/install.sh" \
  "$repo_root/utils/check.sh" \
  "$repo_root/test/install_smoke.sh" \
  "$repo_root/test/simpleremote_agent.sh"; do
  bash -n "$script"
done
sh -n "$repo_root/runtime/bin/simpleremote-agent.sh"
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -s sh \
    "$repo_root/runtime/bin/simpleremote-agent.sh"
  shellcheck -x -P "$repo_root" \
    "$repo_root/utils/deps.sh" \
    "$repo_root/utils/path-utils.sh" \
    "$repo_root/utils/build.sh" \
    "$repo_root/utils/install.sh" \
    "$repo_root/utils/check.sh" \
    "$repo_root/test/install_smoke.sh" \
    "$repo_root/test/simpleremote_agent.sh"
fi

if command -v jq >/dev/null 2>&1; then
  jq empty "$repo_root/simplecc.json"
elif command -v python3 >/dev/null 2>&1; then
  python3 -m json.tool "$repo_root/simplecc.json" >/dev/null
else
  printf 'warning: jq/python3 missing; JSON syntax check skipped\n' >&2
fi

"$repo_root/test/install_smoke.sh"
if command -v python3 >/dev/null 2>&1; then
  VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/launcher.py"
  if ((run_full)); then
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_cursor.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_title.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_host.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_sessions.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_navigation.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_scroll.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_drag.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_preview.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_recent.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_arguments.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_expand.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_tree_preview.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_preview_tabs.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_preview_colors.py"
    VIM9_TEST_VIM="$(command -v vim)" python3 -B "$repo_root/test/terminal_colors.py"
  fi
fi
"$repo_root/test/simpleremote_agent.sh"

tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/state"

mkdir -p "$tmp/invalid-home-cwd"
if (
  cd "$tmp/invalid-home-cwd"
  HOME='' XDG_STATE_HOME='' XDG_CONFIG_HOME='' VIMRC_SKIP_PLUGINS=1 \
    vim -Nu "$repo_root/.vimrc" -n -i NONE -es +qall
); then
  printf 'error: vimrc accepted an empty HOME\n' >&2
  exit 1
fi
printf 'vimrc invalid-HOME smoke: OK\n'

HOME="$tmp/home" \
XDG_STATE_HOME=/ \
XDG_CONFIG_HOME=/ \
VIMRC_SKIP_PLUGINS=1 \
  vim -Nu "$repo_root/.vimrc" -n -i NONE -es \
  -S "$repo_root/test/vimrc_invalid_xdg.vim"
printf 'vimrc invalid-XDG smoke: OK\n'

# Reproduce plugins detecting a filetype before behavior.vim defines its
# whitespace highlight group; this must also work on the first vimrc load.
HOME="$tmp/home" \
XDG_STATE_HOME="$tmp/state" \
VIMRC_SKIP_PLUGINS=1 \
  vim --cmd 'setlocal filetype=toml' -Nu "$repo_root/.vimrc" -n -es \
  -S "$repo_root/test/vimrc_smoke.vim"
printf 'vimrc core smoke: OK\n'

# Keep new regression suites isolated and retain verbose diagnostics only when
# a suite fails; -es alone can otherwise hide a Vim9 compile/runtime error.
for suite in editing colors color_card color_swatches picker_mouse workflow search replace_scan replace_edit replace \
    rename_plan rename_apply rename_preview rename_keys \
    format_request format_plan document_preview fix_request fix_preview fix_keys \
    changes diskdiff compare selected_save git_status git_diff git_review merge_plan merge merge_keys \
    timeline_git timeline_undo timeline timeline_keys hunk_plan restore_git restore restore_keys \
    update reports native_ide workbench \
    workbench_services suite_actions list_history refine_results result_actions palette quick_open problems todos diagnostic_actions \
    call_request call_target call_view calls \
    peek_request peek_target peek_export peek_text peek_view peek peek_flow peek_checked peek_replace \
    tasks task_results test_discovery test_runs \
    inspector inspector_card preview_search file_items test_index debug save save_ack buffers zoom batch_save remote_reopen; do
  mkdir -p "$tmp/$suite-home" "$tmp/$suite-state"
  if HOME="$tmp/$suite-home" \
    XDG_STATE_HOME="$tmp/$suite-state" \
    XDG_CONFIG_HOME="$tmp/$suite-config" \
    VIMRC_SKIP_PLUGINS=1 \
      vim -Nu "$repo_root/.vimrc" -n -es \
      -V1"$tmp/$suite.log" -S "$repo_root/test/vimrc_$suite.vim" \
      >"$tmp/$suite.out" 2>&1; then
    printf 'vimrc %s regression: OK\n' "$suite"
  else
    cat "$tmp/$suite.out" "$tmp/$suite.log" >&2
    printf 'error: vimrc %s regression failed\n' "$suite" >&2
    exit 1
  fi
done

printf 'not a directory\n' >"$tmp/state-blocker"
HOME="$tmp/home" \
XDG_STATE_HOME="$tmp/state-blocker/vim-state" \
VIMRC_RECOVERY_STATE="$tmp/recovered-state" \
VIMRC_SKIP_PLUGINS=1 \
  vim -Nu "$repo_root/.vimrc" -n -es \
  -S "$repo_root/test/vimrc_readonly_state.vim"
printf 'vimrc unavailable-state smoke: OK\n'

mkdir -p "$tmp/config/simplecc"
ln -s "$repo_root/simplecc.json" "$tmp/config/simplecc/simplecc.json"
HOME="$tmp/home" \
XDG_CONFIG_HOME="$tmp/config" \
XDG_STATE_HOME="$tmp/state" \
VIMRC_SKIP_PLUGINS=1 \
  vim -Nu "$repo_root/.vimrc" -n -i NONE -es \
  -S "$repo_root/test/vimrc_xdg_config.vim"
printf 'vimrc XDG config smoke: OK\n'

mkdir -p "$tmp/override-home"
cp "$repo_root/test/fixtures/vimrc.before" "$tmp/override-home/.vimrc.before"
cp "$repo_root/test/fixtures/vimrc.local" "$tmp/override-home/.vimrc.local"
HOME="$tmp/override-home" \
XDG_STATE_HOME="$tmp/state" \
VIMRC_SKIP_PLUGINS=1 \
  vim -Nu "$repo_root/.vimrc" -n -i NONE -es \
  -S "$repo_root/test/vimrc_overrides.vim"
printf 'vimrc local-override smoke: OK\n'

mkdir -p "$tmp/bootstrap-home" "$tmp/bootstrap-state"
HOME="$tmp/bootstrap-home" \
XDG_STATE_HOME="$tmp/bootstrap-state" \
XDG_CONFIG_HOME="$tmp/bootstrap-config" \
  vim -Nu "$repo_root/.vimrc" -n -i NONE -es \
  -S "$repo_root/test/vimrc_bootstrap.vim"
printf 'JVide bundled runtime smoke: OK\n'

if ((run_full)); then
  mkdir -p "$tmp/full-state" "$tmp/full-home"
  export HOME="$tmp/full-home" XDG_CONFIG_HOME="$tmp/full-config" XDG_STATE_HOME="$tmp/full-state"
  vim -Nu "$repo_root/.vimrc" -n -i NONE -es -V1"$tmp/daemon.log" \
    -S "$repo_root/test/jvide_daemon.vim" || { cat "$tmp/daemon.log" >&2; exit 1; }
  printf 'JVide shared daemon: OK\n'
  vim -Nu "$repo_root/.vimrc" -n -i NONE -es \
    -S "$repo_root/test/vimrc_full_smoke.vim"
  printf 'vimrc full smoke: OK\n'

  # 普通模式会话：Visual 模式和 VimEnter 之后的重载只有这里测得到。没有终端时
  # Vim 从 stdin 读按键，读到 EOF 就在 VimEnter 之前退出，所以用一个只睡不写的
  # 进程把 stdin 撑开；它睡完即 EOF，脚本就算卡住也只等到那时为止。
  mkfifo "$tmp/live-stdin"
  sleep 60 >"$tmp/live-stdin" 2>/dev/null &
  live_hold=$!
  live_status=0
  VIMRC_TEST_ERRORS="$tmp/live-errors.log" \
    vim --not-a-term -Nu "$repo_root/.vimrc" -n -i NONE \
    -S "$repo_root/test/vimrc_live_smoke.vim" \
    <"$tmp/live-stdin" >/dev/null 2>&1 || live_status=$?
  kill "$live_hold" 2>/dev/null || true
  wait "$live_hold" 2>/dev/null || true
  if ((live_status)); then
    if [[ -s "$tmp/live-errors.log" ]]; then
      cat "$tmp/live-errors.log" >&2
    else
      printf 'error: vimrc live smoke exited before reporting\n' >&2
    fi
    exit 1
  fi
  printf 'vimrc live smoke: OK\n'
fi

printf 'all requested checks passed\n'
