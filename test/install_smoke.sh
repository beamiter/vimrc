#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
installer="$repo_root/utils/install.sh"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

install_home="$tmp/home with spaces"
config="$tmp/config"
mkdir -p "$install_home"

before="$(find "$tmp" -mindepth 1 -print | sort)"
HOME="$install_home" XDG_CONFIG_HOME="$config" \
  "$installer" --profile full --build --dry-run >/dev/null
after="$(find "$tmp" -mindepth 1 -print | sort)"
[[ "$before" == "$after" ]]

HOME="$install_home" XDG_CONFIG_HOME="$config" \
  "$installer" --profile full >/dev/null
[[ -L "$install_home/.vimrc" ]]
[[ "$install_home/.vimrc" -ef "$repo_root/.vimrc" ]]
[[ -L "$config/simplecc/simplecc.json" ]]
[[ "$config/simplecc/simplecc.json" -ef "$repo_root/simplecc.json" ]]

HOME="$install_home" XDG_CONFIG_HOME="$config" \
  "$installer" --profile full >/dev/null
[[ -z "$(find "$tmp" -name '*.backup.*' -print -quit)" ]]

backup_home="$tmp/backup-home"
mkdir -p "$backup_home"
printf 'preserve-me\n' >"$backup_home/.vimrc"
HOME="$backup_home" "$installer" >/dev/null
backup="$(find "$backup_home" -maxdepth 1 -name '.vimrc.backup.*' -print -quit)"
[[ -n "$backup" ]]
[[ "$(sed -n '1p' "$backup")" == "preserve-me" ]]
[[ "$backup_home/.vimrc" -ef "$repo_root/.vimrc" ]]

if HOME="$install_home" "$installer" --profile unknown >/dev/null 2>&1; then
  printf 'invalid profile unexpectedly succeeded\n' >&2
  exit 1
fi
if HOME=/tmp/.. "$installer" --dry-run >/dev/null 2>&1; then
  printf 'root-resolving HOME unexpectedly succeeded\n' >&2
  exit 1
fi
if HOME="$install_home" XDG_CONFIG_HOME=/ \
    "$installer" --profile full --dry-run >/dev/null 2>&1; then
  printf 'root XDG_CONFIG_HOME unexpectedly succeeded\n' >&2
  exit 1
fi
same_file_plan="$(HOME="$repo_root" "$installer" --dry-run)"
[[ "$same_file_plan" == *"SKIP"*"already points to"* ]]
[[ "$same_file_plan" != *"backup $repo_root/.vimrc"* ]]

# A standalone launcher has no ownership of an existing Vim configuration.
launcher_home="$tmp/launcher home"
mkdir -p "$launcher_home"
printf 'keep personal Vim\n' > "$launcher_home/.vimrc"
HOME="$launcher_home" "$installer" --profile launcher --dry-run >/dev/null
[[ ! -e "$launcher_home/.local" ]]
HOME="$launcher_home" "$installer" --profile launcher >/dev/null
[[ -x "$launcher_home/.local/bin/jvide" && "$launcher_home/.local/bin/jvide" -ef "$repo_root/utils/jvide" ]]
[[ -f "$launcher_home/.vimrc" && ! -L "$launcher_home/.vimrc" ]]
[[ "$(cat "$launcher_home/.vimrc")" == "keep personal Vim" ]]
[[ ! -e "$launcher_home/.config/simplecc/simplecc.json" ]]

# A failure immediately after moving an old target must still restore it.
early_home="$tmp/early-home"
mkdir -p "$early_home"
printf 'restore-early\n' >"$early_home/.vimrc"
if (
  # Exported into the installer; pass through printf's original arguments.
  # shellcheck disable=SC2317,SC2059
  printf() {
    if [[ "${2:-}" == "BACKUP" ]]; then
      return 89
    fi
    builtin printf "$@"
  }
  export -f printf
  HOME="$early_home" "$installer" >/dev/null 2>&1
); then
  printf 'early link failure unexpectedly succeeded\n' >&2
  exit 1
fi
[[ ! -L "$early_home/.vimrc" ]]
[[ "$(sed -n '1p' "$early_home/.vimrc")" == "restore-early" ]]
[[ -z "$(find "$early_home" -name '*.backup.*' -print -quit)" ]]

# A failed build must roll back the links. A successful build invokes Cargo
# exactly once, without touching a user's previous plugin directory.
failure_home="$tmp/failure-home"
fake_bin="$tmp/fake-bin"
mkdir -p "$failure_home" "$fake_bin"
printf 'restore-me\n' >"$failure_home/.vimrc"
cat >"$fake_bin/cargo" <<'EOF'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >>"$HOME/build.log"
exit "${FAKE_STATUS:-0}"
EOF
chmod +x "$fake_bin/cargo"
if PATH="$fake_bin:$PATH" HOME="$failure_home" FAKE_STATUS=42 \
    "$installer" --build >/dev/null 2>&1; then
  printf 'failed build unexpectedly succeeded\n' >&2
  exit 1
fi
[[ ! -L "$failure_home/.vimrc" ]]
[[ "$(cat "$failure_home/.vimrc")" == "restore-me" ]]
[[ -z "$(find "$failure_home" -name '*.backup.*' -print -quit)" ]]
success_home="$tmp/success-home"
previous="$success_home/.vim/plugged/simpleplug"
mkdir -p "$previous"
printf 'preserve-local-change\n' >"$previous/local-change"
PATH="$fake_bin:$PATH" HOME="$success_home" "$installer" --build >/dev/null
[[ "$success_home/.vimrc" -ef "$repo_root/.vimrc" ]]
[[ "$(cat "$previous/local-change")" == "preserve-local-change" ]]
[[ "$(cat "$success_home/build.log")" == "build --release --locked --bin jvide-daemon --target-dir $repo_root/target" ]]

# Expanding a missing tail through .. can reveal a symlink. Re-resolve it
# before validating the final directory, including a symlink to /.
ln -s / "$tmp/root-link"
if HOME="$install_home" XDG_CONFIG_HOME="$tmp/missing/../root-link" \
    "$installer" --profile full --dry-run >/dev/null 2>&1; then
  printf 'root symlink hidden behind a missing tail unexpectedly succeeded\n' >&2
  exit 1
fi
if HOME="$install_home" XDG_CONFIG_HOME=relative/config \
    "$installer" --profile full --dry-run >/dev/null 2>&1; then
  printf 'relative XDG_CONFIG_HOME unexpectedly succeeded\n' >&2
  exit 1
fi

# A symlinked HOME and a normal XDG symlink must still work.
ln -s "$install_home" "$tmp/home-alias"
ln -s "$config" "$tmp/config-alias"
HOME="$tmp/home-alias" XDG_CONFIG_HOME="$tmp/missing/../config-alias" \
  "$installer" --profile full >/dev/null
[[ "$config/simplecc/simplecc.json" -ef "$repo_root/simplecc.json" ]]

# A competing install cannot take over a transaction or remove its lock.
mkdir "$install_home/.vimrc.install.lock"
printf 'existing owner\n' >"$install_home/.vimrc.install.lock/pid"
if HOME="$install_home" "$installer" >/dev/null 2>&1; then
  printf 'concurrent installation unexpectedly succeeded\n' >&2
  exit 1
fi
[[ "$(cat "$install_home/.vimrc.install.lock/pid")" == "existing owner" ]]
rm "$install_home/.vimrc.install.lock/pid"
rmdir "$install_home/.vimrc.install.lock"

# Preserve broken symlinks exactly, not the nonexistent file they pointed at.
broken_home="$tmp/broken-home"
mkdir "$broken_home"
ln -s nonexistent-original "$broken_home/.vimrc"
HOME="$broken_home" "$installer" >/dev/null
broken_backup="$(find "$broken_home" -name '.vimrc.backup.*' -print -quit)"
[[ -L "$broken_backup" ]]
[[ "$(readlink "$broken_backup")" == nonexistent-original ]]

# If another actor writes the target after backup, rollback must preserve both
# the new contents and our saved original rather than clobbering either one.
changed_home="$tmp/changed-home"
mkdir "$changed_home"
printf 'saved original\n' >"$changed_home/.vimrc"
if (
  # Exported into the installer; pass through printf's original arguments.
  # shellcheck disable=SC2317,SC2059
  printf() {
    if [[ "${2:-}" == "BACKUP" ]]; then
      builtin printf 'new external contents\n' >"$VIMRC_CHANGED_TARGET"
      return 89
    fi
    builtin printf "$@"
  }
  export -f printf
  HOME="$changed_home" VIMRC_CHANGED_TARGET="$changed_home/.vimrc" \
    "$installer" >/dev/null 2>&1
); then
  printf 'injected external change unexpectedly succeeded\n' >&2
  exit 1
fi
[[ "$(cat "$changed_home/.vimrc")" == 'new external contents' ]]
changed_backup="$(find "$changed_home" -name '.vimrc.backup.*' -print -quit)"
[[ "$(cat "$changed_backup")" == 'saved original' ]]

[[ -z "$(find "$tmp" -name '.vimrc.install.lock' -print -quit)" ]]

# Diagnostics must not require Rust for core use, but --build must report a
# missing/broken build toolchain. The fake Vim avoids invoking user settings.
deps_bin="$tmp/deps-bin"
mkdir "$deps_bin"
ln -s "$(command -v bash)" "$deps_bin/bash"
cat >"$deps_bin/vim" <<'EOF'
#!/bin/sh
if [ "$1" = --version ]; then
  printf '%s\n' 'VIM - Vi IMproved 9.1' \
    "+vim9script ${VIMRC_TEST_JOB_FEATURE:-+job} +channel +timers +popupwin +textprop +persistent_undo"
fi
EOF
printf '#!/bin/sh\nexit 0\n' >"$deps_bin/git"
chmod +x "$deps_bin/vim" "$deps_bin/git"
PATH="$deps_bin" "$repo_root/utils/deps.sh" >/dev/null
if PATH="$deps_bin" "$repo_root/utils/deps.sh" --build >/dev/null 2>&1; then
  printf 'missing build toolchain unexpectedly passed strict diagnostics\n' >&2
  exit 1
fi
if PATH="$deps_bin" VIMRC_TEST_JOB_FEATURE=-job \
    "$repo_root/utils/deps.sh" >/dev/null 2>&1; then
  printf 'missing Vim job feature unexpectedly passed diagnostics\n' >&2
  exit 1
fi
printf '#!/bin/sh\nexit 42\n' >"$deps_bin/cargo"
printf '#!/bin/sh\nexit 42\n' >"$deps_bin/rustc"
chmod +x "$deps_bin/cargo" "$deps_bin/rustc"
if PATH="$deps_bin" "$repo_root/utils/deps.sh" --build >/dev/null 2>&1; then
  printf 'broken build toolchain unexpectedly passed strict diagnostics\n' >&2
  exit 1
fi

printf 'installer smoke: OK\n'
