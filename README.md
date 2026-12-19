# SimpleTerminal

Popup terminal manager for Vim9 with multiple persistent sessions. A single UI
handles local shells and SimpleRemote SSH/Docker workspaces.

When `g:SimpleRemoteTerminalSpec()` reports a ready workspace, new terminals
start there (`ssh:host:project`). With no active or connecting workspace they
use the local project root (`local:project`). Pending workspaces and provider
errors refuse to start rather than executing a remote-intended command locally. `:SimpleTerminalNew!` always opens a local shell. Existing
sessions stay attached to the workspace in which they were created: when
SimpleRemote disconnects, that workspace's shells keep running and are labelled
`(detached)` (or are stopped with `g:simpleterminal_remote_on_disconnect =
'kill'`); reconnecting to the same workspace adopts them back, switching to
another one labels the old shells.

Commands: `:SimpleTerminalNew[!] [cmd]`, `:SimpleTerminalToggle`,
`:SimpleTerminalNext`, `:SimpleTerminalPrev`, `:SimpleTerminalSelect {name|buffer|@alias}`,
`:SimpleTerminalAlias [@alias]`,
`:SimpleTerminalKill`, `:[range]SimpleTerminalSend [text]`,
`:SimpleTerminalList`, `:SimpleTerminalPick [query]`, `:SimpleTerminalHealth`.

When two projects both have a build running, use `:SimpleTerminalProject`
in a source buffer to return to the last terminal you viewed for that project.
Run `:SimpleTerminalProject @tests` for an exact alias, or
`:SimpleTerminalProject! tests` to search just that project's terminals with
SimpleFinder. Tab completes matching aliases. No session is started and no
text is sent. Use `:SimpleTerminalNew` to start the first session.

Local sessions match their startup directory against Vimrc’s local project
root or the current directory without Vimrc. Remote buffers need Vimrc to verify
the full workspace and connection generation. Detached terminals are excluded.
The global `:SimpleTerminalPick` and `:SimpleTerminalSelect` still reach other
projects and detached sessions.

Run `:SimpleTerminalQuickfix` to parse a local terminal's retained output
with Vim's `errorformat`. Paths are relative to the launch directory.
Use `:cnext` to visit the reported locations. No matches leave quickfix intact.
Use `:SimpleTerminalQuickfix!` and `:lnext` for a window-local list while
keeping project search results in quickfix.
Repeated diagnostics from watch builds appear once in first-seen order.
Distinct messages or ranges at the same file and line are kept.
Repeating an unchanged import preserves the current list and its history.
The list context records the terminal buffer number and launch directory.

With SimpleFinder installed, `:SimpleTerminalPick @tests` searches existing
shells by alias, name, buffer number, target or directory. The preview shows
session metadata only. Enter shows the selected shell. Escape leaves the
popup hidden. No shell is created. Bind `<Plug>(simpleterminal-pick)` for a
shortcut. With sibling checkouts, run `make vim-finder` for the integration test.

For siblings: `simpleterminal#Run(cmd)` opens a terminal in the workspace and
returns its buffer number; `simpleterminal#Select(name)`,
`simpleterminal#SendRange(...)`, `simpleterminal#State()`; terminal buffers
carry `b:simpleterminal_remote` and `b:simpleterminal_workspace`.

Configuration is normalized at load and rechecked where it is consumed.
Malformed or throwing terminal providers are reported and terminal creation is
refused (`simpleterminal#Run()` returns `-1`); existing sessions stay unchanged.
Use `:SimpleTerminalNew!` to explicitly run locally. `:SimpleTerminalHealth`
continues to report provider errors without aborting.

See `:help simpleterminal`.

Use `:SimpleTerminalAlias @tests` on a running shell to distinguish it from
other shells in the same project. Select it with `:SimpleTerminalSelect @tests`;
`:SimpleTerminalList` shows aliases, working directories or remote roots, and
buffer numbers. A shared name is refused rather than selecting the first shell.
