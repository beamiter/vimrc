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
  --pinned-full)
    shift
    exec python3 "$repo_root/utils/pinned-preflight.py" --run-full "$@"
    ;;
  -h|--help)
    printf 'Usage: utils/check.sh [--full]\n'
    printf '       utils/check.sh --pinned-preflight SNAPSHOT PRIVATE_HOME\n'
    printf '       utils/check.sh --pinned-full SNAPSHOT PRIVATE_HOME\n'
    printf '  --full  also test the locally installed plugin stack\n'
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

for script in \
  "$repo_root/utils/deps.sh" \
  "$repo_root/utils/path-utils.sh" \
  "$repo_root/utils/bootstrap-simpleplug.sh" \
  "$repo_root/utils/install.sh" \
  "$repo_root/utils/check.sh" \
  "$repo_root/test/install_smoke.sh" \
  "$repo_root/test/bootstrap_smoke.sh" \
  "$repo_root/test/simpleremote_agent.sh"; do
  bash -n "$script"
done
sh -n "$repo_root/utils/simpleremote-agent.sh"
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -s sh \
    "$repo_root/utils/simpleremote-agent.sh"
  shellcheck \
    "$repo_root/utils/deps.sh" \
    "$repo_root/utils/path-utils.sh" \
    "$repo_root/utils/bootstrap-simpleplug.sh" \
    "$repo_root/utils/install.sh" \
    "$repo_root/utils/check.sh" \
    "$repo_root/test/install_smoke.sh" \
    "$repo_root/test/bootstrap_smoke.sh" \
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
"$repo_root/test/bootstrap_smoke.sh"
"$repo_root/test/simpleremote_agent.sh"

# SimpleRemote 的传输与集成测试由 beamiter/simpleremote 仓库自带；本仓库只保留
# agent 字节协议测试（上面的 simpleremote_agent.sh）。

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
for suite in editing workflow search replace_scan replace_edit replace \
    rename_plan rename_apply rename_preview rename_keys \
    format_request format_plan document_preview fix_request fix_preview fix_keys \
    changes diskdiff compare selected_save git_status git_diff git_review merge_plan merge merge_keys \
    timeline_git timeline_undo timeline timeline_keys hunk_plan restore_git restore restore_keys \
    update plughelp reports native_ide workbench \
    workbench_services suite_actions list_history refine_results result_actions palette quick_open problems todos diagnostic_actions peek_request peek_target peek tasks task_results test_discovery test_runs \
    inspector inspector_card test_index save save_ack buffers zoom batch_save remote_reopen; do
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
cp "$repo_root/test/fixtures/vimrc.bootstrap.before" \
  "$tmp/bootstrap-home/.vimrc.before"
HOME="$tmp/bootstrap-home" \
XDG_STATE_HOME="$tmp/bootstrap-state" \
VIMRC_TEST_PLUGIN_HOME="$tmp/bootstrap-plugins" \
VIMRC_TEST_BOOTSTRAP_SCRIPT="$repo_root/test/fixtures/bootstrap-simpleplug-fixture.sh" \
VIMRC_TEST_SIMPLEPLUG_FIXTURE="$repo_root/test/fixtures/simpleplug" \
  vim -Nu "$repo_root/.vimrc" -n -i NONE -es \
  -S "$repo_root/test/vimrc_bootstrap.vim"
printf 'vimrc one-launch bootstrap smoke: OK\n'

if ((run_full)); then
  mkdir -p "$tmp/full-state"
  XDG_STATE_HOME="$tmp/full-state" \
    vim --cmd 'let g:simpleplug_auto_install = 0 | let g:vimrc_simpleplug_auto_bootstrap = 0' \
    -Nu "$repo_root/.vimrc" -n -i NONE -es \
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
  XDG_STATE_HOME="$tmp/full-state" \
    vim --not-a-term --cmd 'let g:simpleplug_auto_install = 0 | let g:vimrc_simpleplug_auto_bootstrap = 0' \
    -Nu "$repo_root/.vimrc" -n -i NONE \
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
