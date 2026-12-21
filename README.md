# SimpleCC

SimpleCC is a Vim 9 Language Server Protocol client with a small Rust daemon
and a native Vim9 UI. The daemon owns language-server processes and JSON-RPC
traffic; Vim handles completion, diagnostics, navigation, edits, snippets,
composable Tab expansion, inlay hints, semantic tokens, code lenses, and
hierarchy views.

## Requirements

- Vim 9.0 or newer with Vim9 script, jobs, channels, popups, timers, and text
  properties. A recent Vim 9.1 build is recommended.
- A stable Rust toolchain with Cargo to build the daemon.
- Bash and standard Unix tools for <code>install.sh</code>.
- At least one language server, installed on <code>PATH</code> or through
  <code>:SimpleCCInstall</code>.

The managed language-server installer targets Linux and macOS on x86_64 and
aarch64. Other systems may still use a manually built daemon and servers
already available on <code>PATH</code>, but are not currently covered by CI.

## Installation

With vim-plug:

~~~vim
Plug 'beamiter/simplecc', { 'do': './install.sh' }
~~~

Run <code>:PlugInstall</code>, or rebuild an existing checkout:

~~~sh
cd ~/.vim/plugged/simplecc
./install.sh
~~~

For a manual package installation:

~~~sh
git clone https://github.com/beamiter/simplecc.git \
  ~/.vim/pack/plugins/start/simplecc
~/.vim/pack/plugins/start/simplecc/install.sh
~~~

The installer performs a reproducible <code>cargo build --release --locked</code>,
stages the daemon, verifies it, and atomically replaces
<code>lib/simplecc-daemon</code>. To keep the daemon elsewhere:

~~~vim
let g:simplecc_daemon_path = '/absolute/path/to/simplecc-daemon'
~~~

## Quick start

1. Install SimpleCC and one language server.
2. Open a supported source file. SimpleCC starts automatically by default.
3. Check the state with <code>:SimpleCC</code>.
4. Use <code>gd</code> for definition, <code>K</code> for hover, and
   <code>&lt;leader&gt;rn</code> for rename.

For example:

~~~vim
:SimpleCCInstall rust-analyzer
:SimpleCCRestart
~~~

If a server is already installed system-wide, no managed installation is
needed. SimpleCC resolves managed installations first and then searches
<code>PATH</code>.

### CodeLens and virtual text in a native Vim host

`SimpleCCCodeLens` refreshes bounded, single-line annotations after source text.
`SimpleCCCodeLensRun` executes a lens for the document snapshot that supplied it.
A buffer switch, edit, filetype change, newer lens request, server refresh or daemon
restart invalidates that snapshot. The daemon validates both the reply generation
and document URI before resolving/executing an index; empty results clear old
annotations. Update and rebuild the daemon together with the Vim plugin. A new
plugin can display an old daemon's reply, but refuses index-only execution and
asks you to rebuild the daemon.

Native hosts can subscribe to `User SimpleCCDecorationsChanged` after CodeLens,
inlay hints or virtual diagnostics are added, replaced or cleared. Anvil, Forge,
Ember and Frost can use their native surface for single-line after-text CodeLens
and virtual diagnostics, and supported inline hints in `nowrap` views. The host
advertises inline support through the authenticated
`g:jterm_vim9_virtual_text_inline` flag; complex layouts retain Vim's compatibility
view. Existing `g:simplecc_inlay_hints` and `g:simplecc_virtual_diag` preferences
remain in control; no host is required for ordinary Vim.

`SimpleCCInlayHints` toggles the effective option even when a configuration starts
it at zero. Switching it off clears hints in all loaded buffers and invalidates
pending replies. Per-buffer caches retain their source revision, so switching
buffers cannot restore another file's hints or an edited file's old hints. The
restore cache keeps only nonempty hints that Vim successfully placed: a malformed
leading item cannot prevent valid later hints from being restored. UTF-16 server
positions are converted to UTF-8 byte columns, including CJK and non-BMP
characters, and explicit left/right padding is retained. An empty or superseded
viewport response cannot revive an old hint set.

## Configuration

Set an explicit configuration before the plugin loads:

~~~vim
let g:simplecc_config_path = expand('~/.config/simplecc/simplecc.json')
~~~

Without an explicit path, SimpleCC searches in this order:

1. <code>simplecc.json</code> in the detected project root.
2. <code>.simplecc.json</code> in the detected project root.
3. <code>~/.config/simplecc/simplecc.json</code>.
4. Built-in defaults when no file exists.

Discovered local and fetched remote project configurations are **blocked by
default** because they can launch arbitrary server commands. Run
`:SimpleCCTrustProject`, review the displayed source and complete configuration,
and choose Allow to approve those exact bytes for this Vim session. Changing
the file requires approval again. `:SimpleCCUntrustProject` clears approval and
stops the servers. Explicit user configuration and the global config stay
trusted; never set `g:simplecc_config_path` from an untrusted project vimrc.
This is not a sandbox for language servers or the tools they invoke. Rebuild
the daemon when upgrading: project configuration requires the trust protocol.

Open or create the active project configuration with
<code>:SimpleCCConfig</code>. <code>:SimpleCCReloadConfig</code> validates the
replacement file and hot-pushes <code>settings</code> to servers that are
already running. Changes to <code>command</code>, <code>args</code>,
<code>filetypes</code>, <code>rootPatterns</code>, <code>priority</code>, or
<code>initializationOptions</code> require <code>:SimpleCCRestart</code>.
Invalid JSON is reported and does not silently replace the running
configuration.

Minimal configuration:

~~~json
{
  "languageServers": {
    "rust-analyzer": {
      "command": "rust-analyzer",
      "args": [],
      "filetypes": ["rust"],
      "rootPatterns": ["Cargo.toml"],
      "priority": 100,
      "initializationOptions": {},
      "settings": {}
    }
  }
}
~~~

Each language-server entry supports:

- <code>command</code>: executable name or absolute path.
- <code>args</code>: command-line arguments.
- <code>filetypes</code>: Vim filetypes handled by the server.
- <code>rootPatterns</code>: non-empty project marker names. An empty list uses
  the workspace root.
- <code>priority</code>: optional integer used when multiple servers handle the
  same filetype. Higher values win; ties are ordered by server name so
  selection is stable.
- <code>initializationOptions</code>: value sent during LSP initialization.
- <code>settings</code>: values used for configuration notifications and
  server-initiated <code>workspace/configuration</code> requests.

See [simplecc.json.example](simplecc.json.example) for all built-in server
examples, including Julia settings.

## Supported languages

| Language | Default server | Managed install | External prerequisite |
| --- | --- | --- | --- |
| Rust | rust-analyzer | yes | none |
| C and C++ | clangd | yes | none |
| Python | pyright-langserver | yes | Node.js and npm |
| Go | gopls | yes | Go |
| Lua | lua-language-server | yes | none |
| Julia | LanguageServer.jl | yes | Julia |
| TypeScript and JavaScript | typescript-language-server | yes | Node.js and npm |

Install TypeScript support through SimpleCC:

~~~vim
:SimpleCCInstall typescript-language-server
~~~

List managed servers with <code>:SimpleCCServers</code>. Install one with
<code>:SimpleCCInstall {name}</code>. Managed installs may contact GitHub,
npm, the Go module proxy, or Julia package registries.

## SimpleRemote workspaces

SimpleCC follows the active
[SimpleRemote](https://github.com/beamiter/simpleremote) workspace and owns the
whole language-server lifecycle inside it. SimpleRemote only publishes
`g:simpleremote_workspace` and fires its `User SimpleRemote*` events; SimpleCC
decides what they mean. Everything below is feature-detected, so none of it
happens when SimpleRemote is not installed.

- **Lifecycle.** `SimpleRemoteConnected` re-initializes the daemon for the
  workspace, so the servers are launched over the connection.
  `SimpleRemoteDisconnected` brings them back locally — except for the
  `reconnect` half of a workspace switch, which is skipped so a switch does
  not restart every server twice, and a connect to the workspace already being
  served, which does nothing at all. A projection being mounted
  (`SimpleRemoteWorkspaceChanged`) changes how paths are spelled, not where the
  servers run, so it is deliberately not a restart.
- **Attaching.** Remote buffers are filled asynchronously by SimpleRemote's
  `BufReadCmd`, so `BufReadPost` never fires for them. SimpleCC opens them on
  the server when `SimpleRemoteBufferRead` says the contents arrived.
- **Paths.** A server always sees the remote absolute path as a `file://` URI.
  Coming back, a URI inside the workspace root becomes the projected local file
  (sshfs, docker-bind, local-map) or a `remote://` buffer in virtual mode; a URI
  outside the root — the standard library, site-packages,
  `~/.cargo/registry` — opens as a `remote://` buffer in every mode, because
  nothing is mounted there. A file this Vim is holding itself is the exception:
  an ordinary local buffer is outside the root too, and its own URI comes back
  in diagnostics, locations and workspace edits, so a buffer open for exactly
  that path keeps the path local instead of sending a jump inside it to a
  `remote://` buffer for a file the host does not have. Jumps into a buffer
  that is still being read wait for the text and then place the cursor on the
  right UTF-16 column.
- **Workspace edits.** Rename symbol and code actions apply to remote files:
  edits for a file with no buffer wait for its contents, create/rename/delete
  run on the host through SimpleRemote's agent connection, and the server is
  answered once at the end.
- **Configuration.** The daemon receives the text of the *remote*
  `simplecc.json` rather than a local path. `:SimpleCCConfig` opens that file
  (creating it on the host if needed). Saving attempts a reload through
  `SimpleRemoteConfigChanged`; changed bytes require fresh project approval.
- **Watched files.** Files created, renamed or deleted outside a buffer write —
  the remote tree, uploads — arrive as `SimpleRemoteFilesChanged` and are
  forwarded to every server as `workspace/didChangeWatchedFiles`. The daemon
  runs no filesystem watcher for a remote workspace, so this is how the servers
  learn that a module appeared or went away.
- **What is sent.** While a workspace is connected every server runs on the
  host, so only the host's files reach them: a `remote://` buffer of *that*
  connection, or a local file under the mount in a projected mode. A buffer
  that exists only on this machine is left alone until the connection ends —
  a server could not resolve it, and the URIs it answered with would be read
  back as paths on the host. A buffer left over from a previous host is never
  replayed to a new one, and nothing from the old host reaches the local
  servers after a disconnect.

When SimpleRemote's Rust runtime is installed, SimpleCC launches the language
server through `simpleremote-daemon exec`. Filesystem RPC and LSP processes
then reuse the same OpenSSH ControlMaster connection. Direct SSH/Docker remains
the compatibility fallback.

Remote LSP initialization sends a null `processId`, as required when the
editor daemon and language server run on different hosts. This prevents
Pyright from monitoring an unrelated remote PID and exiting after startup.

For the built-in Python configuration, `pyright-langserver` must be available
in the remote project `.venv/bin` or on the remote `PATH`; without a
`:SimpleCCPython` selection SimpleCC uses what SimpleRemote's runtime probe
found on the host. Put `simplecc.json` in the remote project root when a
different command or pyright settings are needed. Set
`g:simplecc_remote_auto_restart = 0` to disable lifecycle synchronization.

`:SimpleCCHealth` grows a REMOTE section — workspace, generation, projection
mode, runtime and protocol, probe results, effective Python selection, and
whether the remote configuration parses — and `:SimpleCC` appends SimpleRemote's
status line. A probe that has been started but has not answered yet is reported
as "not run yet" rather than as a host without Python, and the CONTEXT section
says when the buffer you are in is a local file the connected servers cannot
see.

Run `:SimpleCCPython` to discover project virtual environments, the active
venv or conda environment, every environment reported by conda, and system
Python. The picker shows the matching `pyright-langserver` or
`basedpyright-langserver` and marks the current selection. Choices are stored
per local project or per remote transport/target/root and immediately restart
SimpleCC. Use `:SimpleCCPython auto` to restore automatic project/PATH
behavior, or pass explicit interpreter and LSP paths for a custom setup.

## Commands

### Lifecycle and configuration

| Command | Action |
| --- | --- |
| <code>:SimpleCC</code> | Show daemon, project, and server status |
| <code>:SimpleCCStart</code> | Start and initialize SimpleCC |
| <code>:SimpleCCStop</code> | Shut down SimpleCC and its servers |
| <code>:SimpleCCRestart</code> | Restart the daemon |
| <code>:SimpleCCConfig</code> | Open or create the active configuration; the remote <code>simplecc.json</code> in a SimpleRemote workspace |
| <code>:SimpleCCReloadConfig</code> | Validate configuration and hot-reload server settings |
| <code>:SimpleCCPython [python] [lsp]</code> | Select and persist the project Python interpreter and LSP executable |
| <code>:SimpleCCLog</code> | Open the in-memory SimpleCC log |
| <code>:SimpleCCHealth</code> | Full report in a scratch buffer: environment, daemon age vs. plugin sources, the SimpleRemote workspace, config and server-command resolution, runtime, and why this buffer is or is not served |
| <code>:SimpleCCInstall [server]</code> | Install a managed language server |
| <code>:SimpleCCServers</code> | List managed server installation state |

### Navigation and inspection

| Command | Action |
| --- | --- |
| <code>:SimpleCCHover</code> | Show hover documentation |
| <code>:SimpleCCDefinition</code> | Go to definition |
| <code>:SimpleCCReferences</code> | List references |
| <code>:SimpleCCImplementation</code> | Go to implementation |
| <code>:SimpleCCTypeDef</code> | Go to type definition |
| <code>:SimpleCCOutline</code> | Show document symbols |
| <code>:SimpleCCWorkspaceSymbol [query]</code> | Search workspace symbols |
| <code>:SimpleCCWorkspaceSymbolLive [query]</code> | Search indexed project symbols as you type |
| <code>:SimpleCCHighlight</code> | Highlight references under the cursor |
| <code>:SimpleCCLinkedEdit</code> | Select linked spellings such as paired HTML tag names with SimpleMulti when the server supports linked editing |
| <code>:SimpleCCSelectReferences [all/read/write]</code> | Select this symbol's in-buffer references with SimpleMulti |
| <code>:SimpleCCHighlightClear</code> | Clear document highlights |
| <code>:SimpleCCIncomingCalls</code> | Show incoming calls |
| <code>:SimpleCCOutgoingCalls</code> | Show outgoing calls |
| <code>:SimpleCCSupertypes</code> | Show supertypes |
| <code>:SimpleCCSubtypes</code> | Show subtypes |

Start with `:SimpleCCWorkspaceSymbolLive render` or open the picker without
a query. The optional query runs immediately. Subsequent edits are debounced
for 200 ms and invalidate the previous selection immediately. Backspace
removes a full character, including combining marks.

To narrow matches by symbol kind, try `:SimpleCCWorkspaceSymbolLive :method render`
or `#:method render` in the Vimrc v14 native picker. The language server receives
only `render`. SimpleCC filters the returned matches by their LSP kind before
display, navigation and export. Use any displayed kind such as `:Class`,
`:function` or `:struct`, ignoring case. A kind alone waits for a name.
Names like `std::vector` and unknown prefixes go to the server unchanged.
Local paths are shown relative to the working directory when possible so
equally named files in different packages are easier to distinguish.

| Key | Action |
| --- | --- |
| Up / Down or Ctrl-P / Ctrl-N | Select a symbol |
| Page Up / Page Down | Browse all pages returned by the server |
| Ctrl-U / Ctrl-R | Clear the query / retry it after indexing |
| Enter | Jump to the symbol. Ctrl-O returns to the origin |
| Ctrl-Q / Ctrl-L | Send all results to quickfix / the source window's location list, keeping the selected index |
| Esc | Cancel the search and discard pending replies |

The picker, `:SimpleCCWorkspaceSymbol` and `:SimpleCCOutline` preserve list
history. Switching splits or editing the source cancels pending results.
For automatic routing, `simplecc#WorkbenchSupports('workspace_symbol')`
reads the running server's advertised capability. Rebuild the daemon to
enable this check. Explicit searches remain available with an older daemon.

### Editing and language features

| Command | Action |
| --- | --- |
| <code>:SimpleCCRename</code> | Rename the symbol under the cursor |
| <code>:SimpleCCFormat</code> | Format the current buffer, or a <code>:'&lt;,'&gt;</code> range |
| <code>:SimpleCCAction</code> | Select a code action at the cursor, or over a <code>:'&lt;,'&gt;</code> range |
| <code>:SimpleCCSignatureHelp</code> | Show signature help |
| <code>:SimpleCCInlayHints</code> | Toggle inlay hints |
| <code>:SimpleCCSelExpand</code> | Expand the current selection |
| <code>:SimpleCCSelShrink</code> | Shrink the current selection |
| <code>:SimpleCCSemanticTokens</code> | Refresh semantic tokens |
| <code>:SimpleCCCodeLens</code> | Display code lenses |
| <code>:SimpleCCCodeLensRun</code> | Execute a code lens |
| <code>:SimpleCCFold</code> | Apply server-provided folding ranges |

Code-action menus stay bound to the requesting file, window, cursor, selection,
and document revision. Late replies are discarded, and selecting an action
executes the exact action set shown in that menu. This requires a matching
`simplecc-daemon` advertising `code_action_identity`; update the daemon if Vim
reports that safe code actions are unavailable. Other language features remain
available with older daemons.

### Diagnostics and Julia

| Command | Action |
| --- | --- |
| <code>:SimpleCCDiagnostics[!] [severity]</code> | List current-buffer diagnostics; use `!` for the workspace and optionally filter one severity |
| <code>:SimpleCCProjectDiagnostics [severity]</code> | Collect fresh diagnostics from loaded files in the current local project into quickfix |
| <code>:SimpleCCNextProjectDiag[!]</code> | Jump to the next project diagnostic. Add `!` for errors only |
| <code>:SimpleCCPrevProjectDiag[!]</code> | Jump to the previous project diagnostic, wrapping across files |
| <code>:SimpleCCPickDiagnostics [query]</code> | Search those diagnostics by severity, source, code, path or message with SimpleFinder |
| <code>:SimpleCCDiag</code> | Show all visible diagnostics on the current line, including source and code |
| <code>:SimpleCCNextDiag [severity]</code> | Jump to the next diagnostic, optionally filtering one severity |
| <code>:SimpleCCPrevDiag [severity]</code> | Jump to the previous diagnostic, optionally filtering one severity |
| <code>:SimpleCCPullDiag</code> | Request pull diagnostics |
| <code>:SimpleCCJuliaActivate [dir]</code> | Activate a Julia environment |
| <code>:SimpleCCJuliaRefresh</code> | Refresh LanguageServer.jl caches |

With SimpleMotion installed, `:SimpleMotionDiagnostics error` labels visible
errors across the tab. `simplecc#DiagnosticLocations()` filters by visible
lines before converting UTF-16 positions, including matches beyond the first
256 diagnostics in a report. Use `:SimpleMotionLoclist error` to collect
all visible error messages in the invoking split.

`:SimpleCCProjectDiagnostics error` gathers errors from listed, loaded files
sharing the current file's nearest project marker, such as `.git`,
`Cargo.toml`, `pyproject.toml` or `tsconfig.json`. It checks each server's
publication against the current buffer and its edit counter, skips nested
projects and symlinks that leave the project, and requests no new diagnostics.
If the file has no project marker, a remote workspace is active or there
are no matching messages, the previous quickfix list stays selected.

Use `:SimpleCCNextProjectDiag` and `:SimpleCCPrevProjectDiag` to walk the
same local cache in path, line and byte-column order. The commands wrap
at either end, visit each cursor position once and leave quickfix and
location lists alone. Add `!` to visit only errors, even when the current
file has none. Neither command needs SimpleFinder. For example:

```vim
nmap ]D <Plug>(simplecc-next-project-diagnostic)
nmap [D <Plug>(simplecc-prev-project-diagnostic)
```

Unsaved files participate once they have fresh diagnostics. A jump keeps
the current buffer loaded. Use Vim's Ctrl-O to return to the source.

`:SimpleCCPickDiagnostics Ruff F401` searches the same cache using
SimpleFinder. Press Enter to jump, Ctrl-Q to export the
selection to quickfix or Ctrl-L to export it to the location list. Searching
and jumping leave both lists alone. If a file changes or its server withdraws
diagnostics, open a fresh picker. This also applies after `:SimpleFinderResume`.
The picker requires SimpleFinder with row validation and has no default key.

`:SimpleCCAction` passes fresh diagnostics covering the cursor. To request
a fix for one specific problem, a picker can keep the original row from
`simplecc#DiagnosticSnapshot(bufnr(), v:true).items` and pass it unchanged to
`simplecc#CodeActionForDiagnostic(row)` in that buffer. Even identical entries
on one line retain their own identity. The menu and edit callbacks reject
withdrawn diagnostics and changed text. Rebuild the daemon to pass private
fix data back to the publishing server and filter the menu to quickfixes.
With Ruff on PATH, `make vim-ruff` exercises two unused imports on one line.

`:SimpleCCDiagnostics` opens a location list owned by the current split.
`:SimpleCCDiagnostics!` gathers every diagnostic snapshot currently known to
SimpleCC into the global quickfix list. The optional severity is one of
`all`, `error`, `warning`, `info`, or `hint` and is an exact filter, for
example `:SimpleCCDiagnostics! error`. Both lists are sorted deterministically
by path and position. Both commands append to history, even if the filter
finds no matches. Use `:lolder` or `:colder` to revisit earlier results.
`[d` and `]d` follow
`g:simplecc_diag_min_severity`, including same-line diagnostics, and wrap in
position order. A diagnostic jump opens its destination fold and records the
previous position for `Ctrl-O` / `Ctrl-I`, without changing the tag stack.
An empty result or a diagnostic at the current position does not add a jump.

The optional navigation severity is `all`, `error`, `warning`, `info`, or
`hint`. With no argument, navigation keeps obeying
`g:simplecc_diag_min_severity`; an explicit severity (or `all`) is a temporary
one-command filter and does not change signs, virtual text, or configuration.

`:SimpleCCDiag` is the explicit counterpart to `g:simplecc_diag_float`: it
works even when automatic diagnostic popups are disabled. Multiple diagnostics
are ordered by severity and position, multiline messages are preserved, and
the popup uses the same `g:simplecc_diag_min_severity` boundary as signs,
virtual text, and navigation. Map `<Plug>(simplecc-show-diagnostic)` if you
want a dedicated key.

## Default mappings

Set <code>let g:simplecc_no_default_maps = 1</code> before loading the plugin to
disable all default mappings.

| Mapping | Action |
| --- | --- |
| <code>gd</code> | Definition |
| <code>gr</code> | References |
| <code>K</code> | Hover |
| <code>gi</code> | Implementation |
| <code>gy</code> | Type definition |
| <code>&lt;leader&gt;rn</code> | Rename |
| <code>&lt;leader&gt;ca</code> | Code action (Normal and Visual; a selection unlocks the extract refactorings) |
| <code>&lt;leader&gt;fm</code> | Format (Normal and Visual; a selection uses range formatting) |
| <code>&lt;leader&gt;o</code> | Document outline |
| <code>&lt;leader&gt;ih</code> | Toggle inlay hints |
| <code>[d</code> / <code>]d</code> | Previous / next diagnostic |
| Insert-mode Tab, Shift-Tab, arrows, Enter | Navigate and accept completion |

Every command worth a key also has a <code>&lt;Plug&gt;</code> target, so
<code>g:simplecc_no_default_maps = 1</code> does not mean typing command names
in full -- see <code>:help simplecc-mappings</code> for the list.

### Vim's own extension points

In every buffer the daemon serves, SimpleCC also points three Vim options at the
language server, so the keys that work everywhere else in Vim keep working here:

| Option | Key | What it does |
| --- | --- | --- |
| <code>omnifunc</code> | <code>&lt;C-x&gt;&lt;C-o&gt;</code> | Completion from the server |
| <code>tagfunc</code> | <code>&lt;C-]&gt;</code>, <code>:tag</code>, <code>&lt;C-w&gt;}</code> | Jump to the definition and push the tag stack, so <code>&lt;C-t&gt;</code> comes back |
| <code>formatexpr</code> | <code>gq</code>, <code>gw</code> | Format the range through the server |

Each one falls back to what Vim would have done on its own -- keyword
completion, the tags file, internal formatting -- whenever it cannot do better:
no daemon, no server for the buffer, no such capability advertised, or a tag
request that is not the identifier under the cursor. Auto-formatting while
typing is always Vim's. Set <code>g:simplecc_native_options</code> to 0 to
leave the three options alone, or 2 to override a filetype plugin's choice.

## Options

Set options before <code>plugin/simplecc.vim</code> is loaded.

| Option | Default | Purpose |
| --- | ---: | --- |
| <code>g:simplecc_auto_start</code> | 1 | Start on VimEnter |
| <code>g:simplecc_remote_auto_restart</code> | 1 | Re-initialize the workspace on SimpleRemote connect/disconnect |
| <code>g:simplecc_python_path</code> | empty | Default Python interpreter without a saved project selection |
| <code>g:simplecc_python_lsp_path</code> | empty | Default Python LSP executable without a saved project selection |
| <code>g:simplecc_python_state_file</code> | automatic | Per-project Python environment selection store |
| <code>g:simplecc_no_default_maps</code> | 0 | Disable built-in mappings |
| <code>g:simplecc_config_path</code> | empty | Explicit configuration path |
| <code>g:simplecc_daemon_path</code> | empty | Explicit daemon executable |
| <code>g:simplecc_auto_restart</code> | 1 | Restart a daemon that died unexpectedly, with backoff |
| <code>g:simplecc_max_restarts</code> | 5 | Crashes per minute before the crash-loop breaker trips |
| <code>g:simplecc_request_timeout</code> | 30000 | Reply timeout in ms for requests with a callback |
| <code>g:simplecc_resource_operations</code> | 1 | Apply the create/rename/delete steps of a workspace edit, not only its text edits |
| <code>g:simplecc_native_options</code> | 1 | Point <code>omnifunc</code>/<code>tagfunc</code>/<code>formatexpr</code> at the server: 0 never, 1 where unset, 2 always |
| <code>g:simplecc_tagfunc_timeout</code> | 1000 | Milliseconds <code>tagfunc</code> waits before falling back to the tags file |
| <code>g:simplecc_auto_complete</code> | 1 | Enable automatic completion |
| <code>g:simplecc_change_delay</code> | 120 | Document-change debounce in ms |
| <code>g:simplecc_complete_delay</code> | 80 | Completion debounce in ms |
| <code>g:simplecc_complete_min_chars</code> | 1 | Minimum typed characters |
| <code>g:simplecc_complete_max_items</code> | 100 | Maximum completion items |
| <code>g:simplecc_complete_resolve_delay</code> | 120 | Resolve debounce in ms |
| <code>g:simplecc_complete_sort</code> | 1 | Honour the server's <code>sortText</code>/<code>filterText</code>/<code>preselect</code> ranking hints |
| <code>g:simplecc_complete_buffer_words</code> | 1 | Supplement LSP with keyword matches from open buffers |
| <code>g:simplecc_complete_buffer_max_items</code> | 20 | Max buffer-word candidates per menu |
| <code>g:simplecc_sign_error</code> | E&gt; | Error sign text |
| <code>g:simplecc_sign_warn</code> | W&gt; | Warning sign text |
| <code>g:simplecc_sign_info</code> | I&gt; | Information sign text |
| <code>g:simplecc_sign_hint</code> | H&gt; | Hint sign text |
| <code>g:simplecc_auto_install</code> | 0 | Install missing managed servers without prompting |
| <code>g:simplecc_inlay_hints</code> | 1 | Enable inlay hints |
| <code>g:simplecc_inlay_margin</code> | 100 | Lines around the viewport that inlay hints are requested for |
| <code>g:simplecc_virtual_diag</code> | 1 | Enable virtual diagnostic text |
| <code>g:simplecc_diag_max_per_line</code> | 3 | Virtual diagnostics per line |
| <code>g:simplecc_diag_float</code> | 0 | Show diagnostics near the cursor |
| <code>g:simplecc_diag_min_severity</code> | 4 | Include severities up to this value in signs, virtual text, and diagnostic navigation: 1 error, 4 hint |
| <code>g:simplecc_diag_sources</code> | `[]` | Language servers whose diagnostics are shown; empty means all |
| <code>g:simplecc_semantic_tokens</code> | 0 | Enable automatic semantic tokens |
| <code>g:simplecc_semtok_priority</code> | 100 | Semantic-token property priority |
| <code>g:simplecc_semtok_range_threshold</code> | 5000 | Use range requests above this line count |
| <code>g:simplecc_pull_diagnostics</code> | 0 | Enable pull diagnostics |
| <code>g:simplecc_signature_help</code> | 1 | Auto-show signature help while typing call arguments |
| <code>g:simplecc_status</code> | empty | Current statusline-friendly state |

For statuslines, <code>simplecc#DiagCounts()</code> returns the current
buffer's diagnostic counts as <code>{error, warning, info, hint}</code>, and
the same dictionary is cached in <code>b:simplecc_diag_counts</code> whenever
diagnostics are displayed.

Set the <code>SIMPLECC_DEBUG</code> environment variable to make the daemon
log per-request details to stderr.

## Troubleshooting

### Daemon not found

Run <code>./install.sh</code>, confirm
<code>lib/simplecc-daemon</code> is executable, or set
<code>g:simplecc_daemon_path</code> to an absolute executable path.

### Language server not found

Check the executable directly, for example
<code>rust-analyzer --version</code>. Use <code>:SimpleCCInstall</code> for a
managed server, then <code>:SimpleCCRestart</code>. Inspect
<code>:SimpleCCLog</code> for startup errors.

### Language server crashed

A crashed server restarts automatically with bounded backoff (up to three
attempts per minute) while a matching buffer is loaded. If it keeps
stopping, inspect <code>:SimpleCCLog</code> and use
<code>:SimpleCCRestart</code> after fixing the cause.

### Configuration does not apply

Validate the JSON and save it. Use <code>:SimpleCCReloadConfig</code> for
<code>settings</code>-only changes; use <code>:SimpleCCRestart</code> for
server command, arguments, initialization, routing, root-pattern, or priority
changes. Check <code>:SimpleCCLog</code> if loading fails. An explicit
<code>g:simplecc_config_path</code> takes precedence over discovered files.

### No completion or navigation result

Confirm <code>:SimpleCC</code> reports a ready daemon, the current
<code>&filetype</code> appears in the server configuration, and the server
starts successfully. Use <code>:SimpleCCRestart</code> after changing server
executables.

### Julia server does not start

Julia itself must be on <code>PATH</code>. Run
<code>:SimpleCCInstall julia-lsp</code>, open a Julia buffer, and use
<code>:SimpleCCJuliaActivate</code> in the desired environment.

## Development

<code>Cargo.lock</code> is tracked because SimpleCC ships a binary. Use locked
commands so local and CI dependency resolution agree:

~~~sh
cargo fmt --all -- --check
cargo check --locked --all-targets
cargo test --locked --all-targets
cargo clippy --locked --all-targets -- -D warnings
cargo build --release --locked
~~~

Compile the Vim9 script without starting the daemon:

~~~sh
vim -Nu NONE -n -i NONE -es \
  -c 'let g:simplecc_auto_start=0' \
  -c 'set rtp^=.' \
  -c 'runtime plugin/simplecc.vim' \
  -c 'source autoload/simplecc.vim' \
  -c 'defcompile' \
  -c 'helptags doc' \
  -c 'qa!'
~~~

Run the Vim-side regression suite (UTF-16 positions, file URIs, edits,
mappings, and daemon restart lifecycle):

~~~sh
vim -Nu NONE -n -i NONE -es -S test/vim9_smoke.vim
~~~

Run <code>:help simplecc</code> inside Vim for the concise reference.

### Native documentation cards

Authenticated jterm hosts using render protocol 7 can display hover, signature,
current-line diagnostics and completion documentation as native cards. Vim owns
all text, wrapping, scrolling and popup lifetime. The card uses your `Pmenu`
colors through `SimpleCCPopupCard`; override that highlight to customize it.
Set `g:simplecc_popup_cards = 0` before loading the plugin to retain classic
popup styling. Ordinary Vim and older hosts retain the existing popup options.
Markdown text is preserved, including fences and emphasis markers. Tabs in native
cards expand to spaces using the source buffer’s tab stops before wrapping.

`:SimpleCCPopupScroll 3` and `:SimpleCCPopupScroll -3` scroll visible SimpleCC
text popups; input is an integer and each step is limited to 100 lines.
`:SimpleCCPopupClose` closes those text popups. Neither command changes the
source buffer, focus or workspace-symbol picker. No default mappings are added.
Pending hover and signature replies are tied to their source window, cursor and
text snapshot. Moving, editing, leaving the window or insert mode, or closing a
card cancels stale replies instead of reopening documentation at a new location.

Signature help displays the server-selected overload. Parameter labels supplied
as offsets use UTF-16 units, including CJK, emoji and combining text, as required
by the [LSP signature-help contract](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#signatureHelp).
Malformed offsets that split a surrogate pair do not produce a partial label.
For conditional mappings, `simplecc#PopupVisible()` is read-only, and
`simplecc#PopupScrollKey(1, "\<C-f>")` returns a three-line scroll command when
one is visible, or the supplied fallback key otherwise; use `-1` for backwards.

Documentation can be pinned with `:SimpleCCDocPin` into a real read-only Vim
split. It keeps the original unwrapped text, fenced code syntax and active
parameter highlight; `/` searches and normal yank commands copy text. The
source buffer and undo history stay intact; `:close` wipes the scratch viewer.
Signature help shows the selected overload number and highlights its active
parameter through `SimpleCCActiveParameter` (default: `IncSearch`). Known fenced
languages use installed Vim syntax files; unsupported languages remain literal.
### Explicit asynchronous save pipeline

`call simplecc#save#Start({'format': v:true, 'imports': v:true, 'timeout_ms': 3000})`
formats, requests `source.organizeImports`, then uses ordinary `:write` (including
remote `BufWriteCmd`). This is an explicit normal-mode entry point, never a
`BufWritePre` hook. Vimrc's `VimrcSave` supplies project/filetype opt-in policy.
Each callback owns its buffer, window, name and changedtick; a newer save,
new input, a focus change, a timeout or an LSP error stops the pipeline without
writing. Already applied edits remain modified for inspection. Readonly,
nonmodifiable, unnamed, special and protected large-file buffers are refused.
Undo/view state is preserved; normal `:write` remains unchanged.

Automatic imports accept a single edit-only action for the current document.
The daemon sends `context.only = ['source.organizeImports']`; command-only,
command-bearing, ambiguous, cross-file and resource operations fail visibly.
Commands are never automatically run or retried. Deferred actions may resolve
only into edits. The negotiated `save_pipeline` capability prevents older
daemons from ignoring the restricted request. Remote transport reports actual
write completion; the controller does not announce premature success.

`make vim-check` also runs `python3 test/save_insert_pty.py`: a standard-library PTY regression for Insert Ctrl-S, completion preservation, deferred-save cleanup and typing races (Linux/macOS, Python 3 and Vim required).

### Workspace watcher limits and event loss

The watcher input queue admits up to 16,384 events and 16 MiB of path bytes.
Individual events are limited to 256 paths and 64 KiB of path bytes. These are
input-queue limits, not a whole-daemon memory bound. Ordinary access noise is
ignored; queued changes retain the existing 1,024-event/500 ms batch limits.

If an input limit is exceeded, or the platform watcher reports lost events or
an error, SimpleCC disables further watcher forwarding and emits one persistent
error message. A write already in progress may complete; it is not canceled
mid-JSON. Reporting runs independently so a slow language server cannot hide
the failure. It does not silently discard events and continue claiming health.

Automatic rescan/reconciliation is not implemented. Run `:SimpleCCRestart` to
reinitialize language servers and watching, then inspect diagnostics before
relying on them. This explicit restart creates a fresh input queue; ordinary
subsequent events and Julia environment switches cannot silently re-enable a
failed watcher. No synthetic deletions are inferred from a partial scan.

### Symlink bases in watched-file registrations

For local language servers, an existing `RelativePattern.baseUri` also matches
notifications under its canonical filesystem path. The original lexical URI
matching remains available. Resolution runs once at registration, outside async
workers, not for every event; deletions still match after files or directories
have disappeared. A retargeted symlink needs re-registration to refresh the
canonical base. Unresolvable bases retain lexical matching only. Resolution has
a 500 ms deadline and at most four outstanding workers; timeout or saturation
also keeps lexical matching, and late results cannot change the registration.
Remote server registrations never resolve paths using the local filesystem.
Notification URIs are not rewritten.

### Edit local references as a group

With SimpleMulti loaded, run `:SimpleCCSelectReferences` on a symbol.
The server must support document highlights. The optional argument
`read` or `write` selects only references the server tagged that way.
Review with `:SimpleMultiFocusNext`, drop an occurrence with
`:SimpleMultiRemove` and preview a change with `:SimpleMultiReplace`.
A single undo reverts the edit. The command keeps quickfix and other files
untouched. Use `:SimpleCCRename` for project-wide rename.

The request is tied to the source window, cursor position, buffer version
and server session. Only single-line ranges spelling the highlighted token
are accepted. There is no text-search fallback. Map
`<Plug>(simplecc-select-references)` if desired.

Run `make vim-pyright` for an end-to-end test with a sibling SimpleMulti
checkout and `pyright-langserver` on PATH.

With SimpleCC, SimpleGit and SimpleTreeSitter daemons installed, `make workbench`
also checks the Chinese action picker, status line, replacement, unsaved Git
diff, symbol jump and undo in one temporary Python project. It needs Git,
Pyright, Python 3 and sibling SimpleMulti, SimpleWhichKey, SimpleLine and
SimpleFinder checkouts alongside those three plugins.
