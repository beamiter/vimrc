# SimpleRemote

SimpleRemote provides native-feeling SSH and Docker workspaces for Vim 9.1.
The Vim9 layer owns the target picker, virtual filesystem buffers, SimpleTree
integration, projections, commands, and public APIs. A small Rust runtime owns
local transport processes and is built by `install.sh`.

```vim
Plug 'beamiter/simpleremote', { 'do': './install.sh' }
```

Open `:SimpleRemoteConnect` in local Vim to choose a saved workspace, select an
SSH alias, or enter a target manually. Running Docker containers appear in the
background, so a slow or stopped Docker engine doesn't delay SSH access.

Use `:SimpleRemoteBuffers [query]` with SimpleFinder to switch among loaded
virtual files on this connection. Try `:SimpleRemoteBuffers modified` or
`:SimpleRemoteBuffers pending`. The preview shows the target, path, buffer
number and state. Enter switches buffers, Ctrl-V / Ctrl-X split vertically /
horizontally, and Ctrl-T opens a tab. Switching preserves unsaved text and
leaves deferred files unread. The picker rejects a closed buffer, a renamed
path or a previous connection. For projected files use `:SimpleFinderBuffers`.
The optional mapping target is `<Plug>(simpleremote-buffers)`.

## Rust runtime

`simpleremote-daemon agent --protocol json` supervises the persistent remote
shell agent as a **JSON bridge**: Vim exchanges one JSON object per line and
the runtime performs every base64 step of the agent's line protocol
in-process. Before this, Vim spawned `base64` twice per request; a directory
listing, a file read, a save or a SimpleFinder preview no longer costs a
process. Payloads that are not valid UTF-8 travel base64-encoded so latin-1
and binary files round-trip byte for byte. Without the runtime, Vim still
drives ssh/docker and base64 itself; an older runtime is detected through
`simpleremote-daemon capabilities` and used the way it always was.

The **remote agent installs itself**. Every connection ships the bundled
`bin/simpleremote-agent.sh` inside the launch command, compares it with the
installed copy and atomically replaces the copy only when it differs — a fresh
host or a plugin update never needs `:SimpleRemoteInstallAgent`.

For SSH targets the runtime uses a private deterministic OpenSSH ControlPath
and ControlPersist, so the agent, probes, transfers, language servers,
searches and terminals share one authenticated connection.

`simpleremote-daemon exec` is the shared stdio process boundary. SimpleCC uses
it to run pyright, basedpyright, or another language server in the active
remote workspace; SimpleFinder runs its searches through it; SimpleGit runs
`git` through it. The runtime replaces itself with the transport for exec
jobs, so stopping a Vim job stops the remote process too, and it prepends the
project `.venv/bin`, `~/.local/bin` and friends. `exec --tty` allocates a
terminal, which `:SimpleRemoteTerminal` and SimpleTerminal use so remote
shells share the connection and the same PATH prelude.

`simpleremote-daemon download` and `upload` stream a file — or, with
`--recursive`, a directory through `tar` — across the boundary, staged beside
the destination. File replacement uses rename without deleting the old file
first; no-force file activation uses a no-clobber hard link. Directory overwrite
with `--force` preserves the old destination inside a uniquely reserved sibling
backup (`.simpleremote-backup.*` remotely, `.*.backup` locally) before activation.
The backup remains after success; its path is written to stderr. On an activation
error the runtime attempts rollback, and reports retained backup paths if recovery
fails. Directory replacement has a visibility gap, is **not atomic**, and can need
manual recovery after a killed process. Inspect backups before removing them.
Use an exclusively owned destination: concurrent writers and power-loss durability
are not covered. Remote runtime activation requires `mv -T` / `ln -T` (GNU or
compatible coreutils). Unsupported tools fail rather than deleting the old target.
Without the runtime, `scp`/`docker cp` retain their separate, weaker guarantees.

Set `g:simpleremote_use_daemon = 0` to disable the runtime, or set
`g:simpleremote_daemon_path` to a custom build.

## Integration API for simple\* plugins

`make suite-check` loads the installed siblings alongside SimpleRemote,
connects a fixture-backed workspace and asserts that each one reacts — the
one test that exercises the contract instead of a stub of it. It is separate
from `make check` because that gate must pass in a checkout containing this
plugin alone.

Run `make vim-finder` to exercise the remote buffer picker with a sibling
SimpleFinder checkout, a local SSH fixture and the bundled agent.

Run `make treesitter-eol SIMPLETREESITTER_TEST_ROOT=/path/to/simpletreesitter`
for the focused byte-exact save/reopen and parser ACK checks. Select a
SimpleTreeSitter checkout that supports end-of-line-aware incremental sync.
It uses both real daemons and a local SSH fixture, not a remote host.

For virtual `remote://` buffers, a checked `:write` honors SimpleEditorConfig's
explicit UTF-8 BOM on/off and LF/CRLF settings for supported UTF-8 text. Those
settings affect the saved bytes, not the plugin's raw read representation.
Without an applied format rule, the byte path is unchanged. Binary mode, NUL
or invalid UTF-8 content, and snapshots with mixed line endings keep their
raw bytes; other encodings are not transcoded. This does not change the raw
file API or transfers.

Run `make editorconfig-format SIMPLEEDITORCONFIG_TEST_ROOT=/path/to/simpleeditorconfig`
to compare the bytes written by the real remote agent across first save and
reopen, using a local SSH fixture.

Everything a sibling needs is a global function or a `User` event, all
feature-detected, none required. `:help simpleremote-suite` maps who uses
what; the short list:

- `g:SimpleRemoteShellCommand(script)` / `g:SimpleRemoteExecArgv()` — run a
  shell script or an argv in the workspace root through the runtime.
- `g:SimpleRemoteExecute(cmd, Cb [, timeout_ms])`, `g:SimpleRemoteCancel(id)`,
  `g:SimpleRemoteReadFile(path, Cb)`,
  `g:SimpleRemoteWriteFile(path, content, Cb)`,
  `g:SimpleRemoteListDirectory(path, Cb)` — asynchronous remote filesystem
  operations over the persistent connection.
- `g:SimpleRemoteDownload(remote, local, opts, Cb)` /
  `g:SimpleRemoteUpload(local, remote, opts, Cb)` — file or directory
  transfers.
- `g:SimpleRemoteTerminalSpec([cmd])`, `g:SimpleRemoteStatusline()`,
  `g:SimpleRemoteRecentWorkspaces()`, `g:SimpleRemoteProfiles()`,
  `g:SimpleRemoteOpenWorkspace(ws)`, `g:SimpleRemoteSessionLines()`.
- Events: `SimpleRemoteConnecting/Connected/WorkspaceChanged/RuntimeReady/
  Disconnected` for the connection, `SimpleRemoteBufferRead` for buffers,
  `SimpleRemoteFilesChanged` for tree/upload/API mutations,
  `SimpleRemoteConfigChanged` for a reloaded remote `simplecc.json`,
  `SimpleRemoteFileCopied/FileUploaded` for transfers.

See `:help simpleremote` for commands, profiles, workspace projection, and the
integration API.

## Reload a virtual file

Use `:SimpleRemoteReload` to fetch a new snapshot on the active connection.
`:SimpleRemoteReload!` discards unsaved edits only when the replacement
arrives successfully. Wait for any pending write first. A failed or oversized
read leaves your text intact. Editing the buffer or changing its save format
while waiting also invalidates the reply.
Use `:SimpleRemoteCancelReload` to keep the current buffer and ignore the
pending reply. You can immediately start another reload.

Restoring a session on the current workspace refreshes clean virtual buffers
after the session event finishes. A canceled or failed session connection
cannot trigger a refresh on your next connection.

## Large files

A remote read arrives as one reply holding the whole file, so a large one
costs the transport, the buffer and the request timeout at once — and because
the agent answers in order, everything queued behind it waits too. Opening a
file over `g:simpleremote_large_file_bytes` (10 MiB by default) therefore
transfers nothing: the buffer holds a hint naming the file and its size, is
not modifiable, and refuses `:write`. `<CR>` or `:SimpleRemoteLoad` reads it
into that same buffer, with a timeout scaled to the size so a deliberate load
is not cut off. Set the option to 0 to open everything on sight.

## SimpleFinder integration

SimpleFinder detects the active remote workspace automatically.  In a virtual
workspace its file, grep, interactive grep, word/visual grep, symbol, and Git
file sources execute through SimpleRemote's shared SSH/Docker transport;
results open as `remote://` buffers and previews are read asynchronously over
the persistent agent.  A mounted or explicitly mapped workspace keeps using
SimpleFinder's native local daemon against the projected local root.
Workspace changes refresh a live finder panel, while `:SimpleFinderRoot`
switches the real SimpleRemote workspace in the other direction. Set
`g:simplefinder_remote = 0` to opt out.

## SimpleTerminal integration

`g:SimpleRemoteTerminalSpec([command])` exposes an argv-based SSH/Docker
terminal specification for the active workspace. SimpleTerminal consumes it
so local and remote shells share one popup/session UI. When SimpleTerminal is
installed, `:SimpleRemoteTerminal` delegates to that UI automatically.

## Runtime probe and remote environment

`simpleremote-daemon probe` reuses the SSH ControlMaster connection to report
the remote host, project root, Git, Python, Node, Python LSP, and round-trip
latency. SimpleRemote runs it asynchronously after connection, publishes it as
the `probe` member of `g:simpleremote_workspace`, and shows it through
`:SimpleRemoteStatus`. Use `:SimpleRemoteProbe` to refresh the snapshot.

Remote commands automatically prepend project `.venv`, `.conda`, `venv`, and
`env` tool directories plus `$HOME/.local/bin` and `$HOME/bin`. This makes uv,
project Python environments, and user-installed language servers available to
non-login SSH sessions without sourcing interactive shell files into LSP stdio.

SSH ControlMaster sockets live in a private `0700` directory below
`$XDG_RUNTIME_DIR` (or the per-user temporary fallback). Existing secure
directories are reused without a permission rewrite. The fallback is keyed by
the effective uid (not `$USER`), and symlinked, wrongly owned, or replaceable
runtime path components are rejected before a socket is created.

## SimpleTree-compatible virtual tree

The virtual remote tree now follows almost the complete SimpleTree key
vocabulary. Filesystem actions execute on the remote target:

- `c` / `x` collect the current node or marked nodes for remote copy/cut;
  `p` pastes them into the selected directory. Directories are recursive and
  every destination is collision-checked before the batch starts.
- `a` / `n` create a file, `A` / `N` create a directory, `r` renames, and `D`
  deletes after confirmation. Delete refuses the tree root and any subtree
  containing an unsaved remote buffer.
- `<Space>` marks a node or a Visual range, `gm` marks its visible siblings,
  and `gM` clears all marks. Copy, cut, and delete consume the marked set.
- `m` toggles a persistent target-scoped bookmark, `'` lists bookmarks, and
  `]b` / `[b` cycle through visible bookmarks.

`gd` is the cross-boundary download: it streams the selected remote file — or
directory — through the Rust runtime into `simpletree#ExternalDropDirectory()`
(or prompts when no local tree exists), staged beside the destination and
activated (directory overwrite uses the recoverable backup protocol above); SimpleTree then reveals the new file. `gu` is the
upload in the other direction: SimpleTree's selected node (or a prompted
local path) lands in the selected remote directory. `y` copies the file name,
`Y` copies the absolute remote path, and `gy` copies remote text file
contents subject to `g:simpleremote_clipboard_max_bytes` (1 MiB by default).

All copied text and resulting local paths use `simpleclipboard#CopyText()` when
available. Successful downloads emit `User SimpleRemoteFileCopied` with
`g:simpleremote_event.remote` and `.local`, then refresh SimpleTree. Set
`g:simpleremote_copy_destination` for a fixed local drop directory or
`g:simpleremote_copy_prompt = 1` to confirm every download destination.

The remote tree also shares SimpleTree's root-navigation vocabulary: `e` uses
the selected directory, `U` moves to its parent up to `/`, and `C` accepts any
absolute remote directory. These explicit root changes now switch the real
SimpleRemote workspace, so projection discovery, the working directory,
remote config, and SimpleCC all follow the tree. The same synchronization runs
when a projected SimpleTree emits `SimpleTreeRootChanged`; SimpleRemote tags
its own `simpletree#ExternalSetRoot()` echo to avoid a reconnect loop. Set
`g:simpleremote_sync_tree_root = 0` to retain detached browsing. `.` restores a
view-only reveal to the current workspace root.
Press `?` in the virtual remote tree for a complete key reference; the
statusline keeps a visible `[? keys]` hint.

The virtual tree also mirrors SimpleTree navigation and view state: `o` and
arrow keys, `S/V/t`, Ctrl split keys, `P` preview, `R` refresh, `H` hidden
files, `I` gitignore filtering, `s` sort mode, `gs` reverse sort, `F` loaded
node filtering, `z` collapse all, `f` reveal active file, `/` find, and
`]f`/`[f` match cycling. `L` locks root-changing actions. The statusline shows
all active modes. Size and modification-time sorting use the bundled agent's
`list-meta` capability; update an older installed agent with
`:SimpleRemoteInstallAgent`. The only SimpleTree key in the documented panel
without a virtual equivalent is `gx`, because a remote path has no reliable
local system-default application.

Remote tree deletion rechecks the active connection and modified/pending-write
buffers after confirmation. If either changed while the dialog was open, the
operation is canceled; review the file and invoke delete again. This protects
local asynchronous changes during confirmation, not concurrent edits by other
remote processes after the delete command has been sent.

## Conflict-aware virtual saves

Virtual `remote://` buffers carry a SHA-256 token of the exact bytes read. A save
checks that token immediately before replacing the remote file. External edits
(including same-size, same-mtime edits) or deletion cause a visible error and
retain local edits; `:write!` does not bypass this protection. A second save is
refused until the first acknowledgement arrives. If you keep typing during a
save, the acknowledged snapshot becomes the new baseline while newer local
edits remain modified.

When the remote host provides `flock`, updated agents lock the parent directory
for the final snapshot check and rename. If two terminals make different edits
to the same revision, the later save detects the change and keeps your edits
in Vim. Use `:SimpleRemoteCompare` to review both versions. A busy or unsupported
lock reports an error before replacing the file. Retry after other saves finish.
Reconnect each client after upgrading to load the current agent.

Hosts without `flock` retain optimistic checks. External writers, older agents
and explicit API writes can still change the file between check and replacement.
Timeout/disconnect after a successful write can lose its acknowledgement; keep
your local text, re-read remote contents separately, and merge before retrying.
No automatic conflict resolution or forced overwrite is provided.

:SimpleRemoteCompare opens a new tab containing two read-only scratch copies:
local text captured when invoked and a separately fetched remote snapshot.
The original buffer, modified flag, undo history, and save token are untouched.
This is a two-way comparison, not a three-way merge: the original base bytes
are not retained. The snapshot names identify each side; &endofline records
whether each has a final newline (Vim's visual diff need not highlight this).
The comparison does not invoke remote filetype detection or execute remote
modelines.

Close the comparison tab when finished. Edits made in the original while the
request runs are preserved but do not update the frozen local copy. Remote
changes after the read likewise need a fresh comparison. Missing/deleted files,
read failure, timeout, or disconnect show an error rather than an empty
file that could be mistaken for a valid replacement. Closing the tab discards
late replies; an already running remote read may still finish.

The normal large-file limit applies before reading. From the original buffer,
:SimpleRemoteCompare! explicitly permits a larger comparison; the bang never
permits an overwrite. With a positive g:simpleremote_large_file_bytes limit,
the agent now reads at most limit+1 bytes into a temporary snapshot and rejects
oversize contents before hashing or base64 transmission. This also protects
ordinary virtual-buffer reads if a file grows after its initial size probe.
A rejected snapshot is never displayed as a truncated success or used as a
save baseline. The limit counts file bytes, not protocol/base64 overhead or
total process memory. Snapshots and diff still require full-file memory.

The bounded operation requires remote `head -c` support and a byte limit from
1 through 2147483646; unsupported tools/agents or invalid limits fail closed.
Update the plugin, daemon, and agent together. :SimpleRemoteLoad (after a large
file is deferred), :SimpleRemoteCompare!, or setting the configured limit to
zero explicitly permit an unbounded snapshot, subject to existing transport
limits/timeouts. An over-limit read now offers :SimpleRemoteLoad directly,
even when the file grew after probing or metadata tools are unavailable. A deferred
hint is retained until a replacement read succeeds: failed loads can be retried
with :SimpleRemoteLoad, repeated requests are refused while a read is pending,
and reopening after the file shrinks safely restores an editable buffer.
Successful hidden loads remove their temporary Enter mapping on activation.
The size probe uses only GNU/BSD stat metadata, never a whole-file wc scan.
When metadata cannot be obtained, the snapshot operation still enforces the
configured byte limit and reports read errors. Pending probe/read replies
cannot replace text edited in the meantime, even if its modified flag was
subsequently cleared. When the size is unknown, explicit loading uses the
configured request timeout rather than a size-adjusted timeout. This does not
eliminate file-type-check/read races, blocking filesystem operations, or changes
during/after the snapshot, and is not a bound on all remote I/O or elapsed time. Explicit read APIs and projected files are outside
this limit. No source
save baseline is adopted by viewing or closing a comparison. To resolve a
conflict, first preserve your local edits separately, deliberately reload the
original, then reapply the desired edits and save against that fresh baseline.
There is no automatic merge, forced save, or recovery of a deleted remote file.

The bundled agent requires `sha256sum` or `shasum` for virtual reads/saves; old
agents or hash failures fail closed instead of silently overwriting. Update the
plugin, daemon and installed agent together. JSON bridge protocol 3 supports
conditional writes and bounded snapshots; an older daemon falls back to the legacy transport. Both
paths perform full-file snapshots/hashing with O(n) memory/work, not incremental
sync. Projected local/mounted files and explicit `SimpleRemoteWriteFile` calls
retain their existing semantics and are outside this protection. Existing
file-check/read races and filesystem blocking are not eliminated by hashing.
