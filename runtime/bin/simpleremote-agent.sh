#!/bin/sh
set -eu

command_output=
encode_output=
tmp=
list_output=
cleanup() {
  [ -z "$command_output" ] || rm -f "$command_output"
  [ -z "$encode_output" ] || rm -f "$encode_output"
  [ -z "$tmp" ] || rm -f "$tmp"
  [ -z "$list_output" ] || rm -f "$list_output"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# SimpleRemote's deliberately boring remote half.  The local Vim owns all UI;
# this process only moves bytes and executes commands in the remote workspace.
# Protocol: id<TAB>operation<TAB>base64(payload), one request per line.

if printf '' | base64 -d >/dev/null 2>&1; then
  decode_flag=-d
elif printf '' | base64 -D >/dev/null 2>&1; then
  decode_flag=-D
else
  printf 'simpleremote: base64 decoder is unavailable\n' >&2
  exit 69
fi

decode() { printf '%s' "$1" | base64 "$decode_flag" 2>/dev/null; }
encode() { base64 | tr -d '\n'; }
reply() {
  printf '%s\t%s\t' "$1" "$2"
  printf '%s' "$3" | encode
  printf '\n'
}
reply_stream() {
  printf '%s\t%s\t' "$1" "$2"
  encode
  printf '\n'
}
run_command() {
  command_id=$1
  command_text=$2
  command_output=$(mktemp "${TMPDIR:-/tmp}/simpleremote-command.XXXXXX") || {
    reply "$command_id" error "cannot create command output file"
    return
  }

  # The RPC stream belongs to the agent.  A user command such as `cat` or
  # `read` must never consume the next protocol request from stdin.
  if sh -c "$command_text" </dev/null >"$command_output" 2>&1; then
    command_reply=ok
  else
    command_reply=error
  fi
  reply_stream "$command_id" "$command_reply" <"$command_output"
  rm -f "$command_output"
  command_output=
}
encode_file() {
  encode_path=$1
  encode_output=$(mktemp "${TMPDIR:-/tmp}/simpleremote-base64.XXXXXX") || return 1
  if ! base64 2>/dev/null <"$encode_path" >"$encode_output"; then
    rm -f "$encode_output"
    return 1
  fi
  tr -d '\n' <"$encode_output"
  encode_status=$?
  rm -f "$encode_output"
  encode_output=
  return "$encode_status"
}
# Hash bytes, not timestamps; read snapshots and staged writes use the same file.
file_token() {
  if command -v sha256sum >/dev/null 2>&1; then
    token_line=$(sha256sum <"$1") || return 1
  elif command -v shasum >/dev/null 2>&1; then
    token_line=$(shasum -a 256 <"$1") || return 1
  else
    return 1
  fi
  printf '%s' "${token_line%% *}"
}
valid_token() {
  [ "${#1}" -eq 64 ] || return 1
  case "$1" in *[!0-9a-f]*) return 1;; esac
}
# Keep the lock on a stable directory inode: rename replaces the destination
# inode. FD 9 is scoped to this function call and closes on every return,
# including a failed check. Never wait indefinitely behind another transport.
commit_snapshot() {
  if [ "$1" = lock ]; then
    # BusyBox may only support -n. If flock exists but cannot acquire the
    # lock, fail closed rather than committing outside the critical section.
    if ! flock -w 5 9 2>/dev/null && ! flock -n 9 2>/dev/null; then
      return 2
    fi
  fi
  if [ -L "$path" ] || [ ! -f "$path" ] || ! current=$(file_token "$path") || [ "$current" != "$expected" ]; then
    return 3
  fi
  mv "$tmp" "$path" || return 1
}

save_snapshot() {
  if command -v flock >/dev/null 2>&1; then
    commit_snapshot lock 9<"$directory"
  else
    # On a host without flock preserve the previous optimistic save.
    commit_snapshot optimistic
  fi
}

list_directory() {
  list_root=$1
  list_meta=${2:-0}
  list_encoded=${3:-0}
  for list_entry in "$list_root"/* "$list_root"/.[!.]* "$list_root"/..?*; do
    if [ ! -e "$list_entry" ] && [ ! -L "$list_entry" ]; then
      continue
    fi
    list_name=${list_entry##*/}
    if [ -L "$list_entry" ]; then
      list_kind=l
    elif [ -d "$list_entry" ]; then
      list_kind=d
    else
      list_kind=f
    fi
    if [ "$list_encoded" -eq 1 ]; then
      # Only the filename needs an inner encoding.  Base64 contains neither a
      # tab nor a newline, so every legal pathname remains exactly one field
      # in exactly one row.  Stream it: command substitution would strip a
      # trailing newline which is a legal final byte of a Unix filename.
      printf '%s' "$list_name" | encode
    else
      printf '%s' "$list_name"
    fi
    if [ "$list_meta" -eq 1 ]; then
      if list_metadata=$(stat -c '%s %Y' "$list_entry" 2>/dev/null); then
        :
      elif list_metadata=$(stat -f '%z %m' "$list_entry" 2>/dev/null); then
        :
      else
        list_metadata='-1 -1'
      fi
      list_size=${list_metadata%% *}
      list_mtime=${list_metadata#* }
      printf '\t%s\t%s\t%s\n' "$list_kind" "$list_size" "$list_mtime"
    else
      printf '\t%s\n' "$list_kind"
    fi
  done 2>/dev/null
}

tab=$(printf '\t')
while IFS="$tab" read -r id op payload; do
  [ -n "${id:-}" ] || continue
  case "$op" in
    ping)
      reply "$id" ok "simpleremote/2"
      ;;
    read)
      if ! path=$(decode "${payload:-}"); then
        reply "$id" error "invalid read payload"
        continue
      fi
      if [ -f "$path" ]; then
        if file_data=$(encode_file "$path" 2>/dev/null); then
          reply "$id" ok "$file_data"
        else
          reply "$id" error "cannot read: $path"
        fi
      else
        reply "$id" error "not a file: $path"
      fi
      ;;
    read-snapshot|read-snapshot-limited)
      limit=0
      if ! path=$(decode "${payload:-}"); then
        reply "$id" error "invalid snapshot payload"
        continue
      fi
      if [ "$op" = read-snapshot-limited ]; then
        case "$path" in
          *"$tab"*) limit=${path%%"$tab"*}; path=${path#*"$tab"} ;;
          *) reply "$id" error "missing snapshot byte limit"; continue ;;
        esac
        case "$limit" in
          ''|*[!0-9]*|0*) reply "$id" error "invalid snapshot byte limit"; continue ;;
        esac
        if [ "${#limit}" -gt 10 ] || [ "$limit" -gt 2147483646 ]; then
          reply "$id" error "snapshot byte limit too large"
          continue
        fi
      fi
      if [ ! -f "$path" ]; then
        reply "$id" error "not a file: ${path:-}"
        continue
      fi
      tmp=$(mktemp "${TMPDIR:-/tmp}/simpleremote-snapshot.XXXXXX") || {
        reply "$id" error "cannot create read snapshot"
        continue
      }
      if [ "$op" = read-snapshot-limited ]; then
        # Read at most limit+1 bytes; never encode a truncated file as success.
        # GNU/BSD/BusyBox head -c is required; unsupported tools fail closed.
        if ! head -c "$((limit + 1))" <"$path" >"$tmp" 2>/dev/null; then
          rm -f "$tmp"; tmp=
          reply "$id" error "cannot read bounded snapshot (head -c required): $path"
          continue
        fi
        size=$(wc -c <"$tmp")
        if [ "$size" -gt "$limit" ]; then
          rm -f "$tmp"; tmp=
          reply "$id" error "snapshot exceeds byte limit; use explicit large-file confirmation: $path"
          continue
        fi
      elif ! cp "$path" "$tmp"; then
        rm -f "$tmp"; tmp=
        reply "$id" error "cannot copy read snapshot: $path"
        continue
      fi
      if token=$(file_token "$tmp") && valid_token "$token" && file_data=$(encode_file "$tmp"); then
        reply "$id" ok "$token$tab$file_data"
      else
        reply "$id" error "cannot snapshot file; sha256sum or shasum required: $path"
      fi
      rm -f "$tmp"
      tmp=
      ;;
    read-config)
      if ! path=$(decode "${payload:-}"); then
        reply "$id" error "invalid read-config payload"
        continue
      fi
      if [ -f "$path" ]; then
        if file_data=$(encode_file "$path" 2>/dev/null); then
          reply "$id" ok "$file_data"
        else
          reply "$id" error "cannot read: $path"
        fi
      else
        reply "$id" error "config not found: $path"
      fi
      ;;
    write|write-checked)
      # The outer payload is decoded by the operation handler.  The resulting
      # value is path<TAB>base64(content).  Keeping content encoded while it is
      # in a shell variable avoids command substitution stripping final LFs.
      if ! decoded=$(decode "${payload:-}"); then
        reply "$id" error "invalid write payload"
        continue
      fi
      case "$decoded" in
        *"$tab"*)
          path=${decoded%%"$tab"*}
          data=${decoded#*"$tab"}
          ;;
        *)
          reply "$id" error "invalid write payload"
          continue
          ;;
      esac
      expected=
      if [ "$op" = write-checked ]; then
        case "$data" in
          *"$tab"*) expected=${data%%"$tab"*}; data=${data#*"$tab"} ;;
          *) reply "$id" error "missing file snapshot; reload before saving"; continue ;;
        esac
        if ! valid_token "$expected"; then
          reply "$id" error "invalid file snapshot; reload before saving"
          continue
        fi
      fi
      if [ -z "$path" ]; then
        reply "$id" error "invalid write path"
        continue
      fi
      if [ -L "$path" ]; then
        reply "$id" error "refusing to replace symbolic link: $path"
        continue
      fi

      # cp on a FIFO/device can wait forever and block every later request on
      # this serial RPC stream. Only ordinary files may be replaced.
      if [ -e "$path" ] && [ ! -f "$path" ]; then
        reply "$id" error "refusing to replace non-regular file: $path"
        continue
      fi

      directory=$(dirname "$path")
      if ! mkdir -p "$directory"; then
        reply "$id" error "cannot create directory: $directory"
        continue
      fi
      if ! tmp=$(mktemp "$directory/.simpleremote.XXXXXX"); then
        reply "$id" error "cannot create temporary file: $path"
        continue
      fi
      # cp -p is specified by POSIX and gives the replacement the existing
      # file's mode before its contents are replaced.  This keeps executable
      # scripts executable without depending on GNU chmod --reference.
      if [ -e "$path" ] && ! cp -p "$path" "$tmp"; then
        rm -f "$tmp"
        reply "$id" error "cannot preserve permissions: $path"
        continue
      fi
      if ! printf '%s' "$data" | base64 "$decode_flag" >"$tmp" 2>/dev/null; then
        rm -f "$tmp"
        reply "$id" error "cannot decode/write: $path"
        continue
      fi
      if [ "$op" = write-checked ]; then
        # Hash the staged bytes first so this work does not widen the
        # remaining check-to-rename window against external writers.
        if ! saved_token=$(file_token "$tmp") || ! valid_token "$saved_token"; then
          rm -f "$tmp"
          tmp=
          reply "$id" error "cannot hash staged file"
          continue
        fi
        if save_snapshot; then
          tmp=
          reply "$id" ok "$saved_token"
        else
          status=$?
          rm -f "$tmp"
          tmp=
          case "$status" in
            2) reply "$id" error "cannot lock remote directory; retry after other saves finish: $path" ;;
            3) reply "$id" error "remote file changed or disappeared; reload and merge before saving: $path" ;;
            *) reply "$id" error "cannot replace: $path" ;;
          esac
        fi
        continue
      fi
      if mv "$tmp" "$path"; then
        tmp=
        reply "$id" ok "$path"
      else
        rm -f "$tmp"
        tmp=
        reply "$id" error "cannot replace: $path"
      fi
      ;;
    list|list-meta|list-encoded|list-meta-encoded)
      if ! path=$(decode "${payload:-}"); then
        reply "$id" error "invalid list payload"
        continue
      fi
      if [ -d "$path" ]; then
        if [ ! -r "$path" ] || [ ! -x "$path" ]; then
          reply "$id" error "cannot list directory: $path"
          continue
        fi
        list_output=$(mktemp "${TMPDIR:-/tmp}/simpleremote-list.XXXXXX") || {
          reply "$id" error "cannot create list output file"
          continue
        }
        list_with_meta=0
        list_names_encoded=0
        case "$op" in
          list-meta|list-meta-encoded) list_with_meta=1 ;;
        esac
        case "$op" in
          list-encoded|list-meta-encoded) list_names_encoded=1 ;;
        esac
        if list_directory "$path" "$list_with_meta" "$list_names_encoded" >"$list_output"; then
          reply_stream "$id" ok <"$list_output"
        else
          reply "$id" error "cannot list directory: $path"
        fi
        rm -f "$list_output"
        list_output=
      else
        reply "$id" error "not a directory: $path"
      fi
      ;;
    grep)
      if ! query=$(decode "${payload:-}"); then
        reply "$id" error "invalid grep payload"
        continue
      fi
      # The query is a shell command supplied by the local trusted config.
      run_command "$id" "$query"
      ;;
    exec)
      if ! command=$(decode "${payload:-}"); then
        reply "$id" error "invalid exec payload"
        continue
      fi
      run_command "$id" "$command"
      ;;
    *)
      reply "$id" error "unknown operation: $op"
      ;;
  esac
done
