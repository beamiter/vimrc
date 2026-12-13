# Changelog

All notable changes to SimpleStartify are documented here.

## Unreleased

- Browse saved sessions in SimpleFinder with `:SimpleStartifySessions`.
- Browse recent Git projects with `:SimpleStartifyProjects [query]`.
  Nearest-root detection now respects nested worktrees and submodules.

- Persist dashboard-only Forget decisions across Vim restarts and resolve
  competing visits by action time rather than save order. Concurrent updated
  instances serialize cache saves so unrelated visits are not dropped.

- 启动后把 `g:simplestartify_lists` 写成文档里的字符串形式（`['files', 'special']`）不再被当成空配置退回默认牌组；书签和命令的字符串写法同样在运行时生效。
- 绘制仪表盘时不再用 `expand()` 去解析会话目录、最近文件缓存路径和书签路径，带反引号的名字不会再进 shell。
- `v:oldfiles` 里一长串 `remote://` 不再被 `:p` 展开后占满拒绝预算，把真正的本地文件挤出最近列表。
- `g:simpleremote_workspace` 里的数字 kind/target 不再让 `IsConnected()` 在每次绘制时抛 `E1030`。
- `g:simplestartify_reopen_on_empty` 对连续 `BufDelete` 只保留一个定时器，而不是每个被删缓冲区各挂一个。
- `:SimpleStartifyHealth` 把数字形式的 `g:simpleremote_status` 按原样报出，而不再谎称 `disconnected`。

- A dashboard now closes automatically when another command or plugin displays
  a buffer beside it, instead of lingering as one half of the split. The
  dashboard's own `s`, `v` and `t` actions still keep it open intentionally.
- Six new dashboard layouts join the random deck: `blocks` draws the banner
  in a pixel-block font, `shadow` gives that banner a drop shadow, `neon`
  frames it in double rules and `heavy` in heavy ones, `retro` rounds the
  frame off with unicode corners, and `sparkle` trades frames for star
  ornaments. Each has its own header highlight group and a minimum width for
  the random candidate pool, and all six honour
  `g:simplestartify_custom_header` in their own house style.
- Retired `boxed` and `centered`; their seats are taken by `retro` and
  `blocks`. Configurations still naming them are not errors: the retired
  names map to their successors, in `g:simplestartify_style` at draw time and
  in `g:simplestartify_styles` during startup normalization.
- The `remote` section now lists SimpleRemote's configured profiles as well as
  its recent workspaces, and marks the one that is connected. A profile is
  configuration rather than history, so `g:simplestartify_remote_count` caps
  the recent entries only; a profile with no root of its own is kept and
  SimpleRemote prompts for one when it is opened. Selecting the connected
  workspace re-roots its tree instead of tearing the connection down to build
  the same one again, and the split and tab verbs finally apply to remote
  entries, so `t` starts a workspace in its own tab.
- A dashboard that is on screen is redrawn on
  `User SimpleRemoteConnected`/`Disconnected`/`WorkspaceChanged`, so the
  `(connected)` marker keeps up with the connection. A dashboard nobody has
  open is never opened by one.
- `g:simplestartify_bookmarks` accepts `remote://` paths: the target is kept
  as written instead of being expanded into a local path under the working
  directory, and an explicit `{'path': ..., 'key': ..., 'workspace': ...}`
  entry names the workspace it belongs to. Opening one edits the file when its
  workspace is connected -- through the local projection when the workspace is
  mounted -- and otherwise connects that workspace first and opens the file
  once SimpleRemote reports it ready. A dictionary carrying any member besides
  those three is still vim-startify's key-to-path form.
- A remote bookmark whose deferred edit outlived its window no longer takes
  over an unrelated one. The split or tab verb is spent when the bookmark is
  activated, and the file goes into that window when the connection is ready;
  if the user closed it and moved on meanwhile, the file now arrives in a
  window of its own, with a message saying so, instead of replacing whatever
  they opened in the interval.
- Fixed the buffer clear behind every draw and every `:SimpleStartifyHealth`
  report: `:execute 'keepjumps %delete _'` needs its colon before the range
  under Vim9 rules, so the clear had been throwing `E1050` behind a `:silent!`
  and never running. The drawn dashboard was correct anyway -- the trailing
  delete cleans up what the clear should have -- but every draw set
  `v:errmsg` and logged the error to any `'verbosefile'`.
- Added `g:simplestartify_session_line_providers`: global functions asked for
  extra session lines at every save, written after
  `g:simplestartify_session_savevars` and before
  `g:simplestartify_session_savecmds`. SimpleRemote's
  `g:SimpleRemoteSessionLines` is the default, so `:SSave` records the
  connected workspace and `:SLoad` reconnects it and re-reads the session's
  `remote://` buffers with no configuration at all. A provider that is not
  defined is skipped silently; one that throws or returns something other than
  a list of strings is reported and the save continues.
- `User SimpleStartifySessionLoaded` and `SimpleStartifySessionLoadPost` now
  fire after the load is final, outside the rollback `try`. A hook that threw
  used to roll back a session that had been sourced whole; it is now reported
  and the session stays loaded. A load that was rolled back fires neither
  event.
- `:SimpleStartifyHealth` gained a REMOTE WORKSPACES block -- whether
  SimpleRemote is installed, its `g:simpleremote_status`, and why the remote
  section is empty when it is -- and no longer warns that the remote section is
  "configured but empty", which was the normal state on any machine without
  SimpleRemote.
- `:SimpleStartify` and `:Startify` now honour window-placement command
  modifiers, so `:vertical SimpleStartify`, `:botright SimpleStartify` and
  `:tab SimpleStartify` open the dashboard in their own window instead of
  every invocation taking over the current one. Modifiers that are not about
  placement are dropped rather than passed to `:new`, because `noautocmd`
  would suppress the `FileType` event the dashboard is set up by.
- The `quit` entry no longer runs a bare `:quit`. A dashboard sharing the
  screen closes its own window, and one that is alone leaves Vim -- but never
  with unsaved work: modified listed buffers are named instead of raising
  `E37` out of the mapping. `g:simplestartify_quit_action` pins it to `quit`,
  `close` or `qall` for anyone who wants one fixed meaning.
- Added `g:simplestartify_reopen_on_empty`: deleting the last named buffer
  brings the dashboard back instead of leaving Vim on an empty `[No Name]`.
  The check is deferred through a zero-delay timer, because `BufDelete` fires
  while the buffer is still being taken apart.
- The dashboard is now built from configurable sections. `g:simplestartify_lists`
  chooses which of `files`, `dir`, `project`, `sessions`, `bookmarks`,
  `commands` and `special` are drawn and in what order, with an optional
  per-section `header` and `limit`. `dir` and `project` are the recent-file
  list narrowed to the working directory and to its Git root, deduplicated
  against the sections before them.
- Added `g:simplestartify_bookmarks` and `g:simplestartify_commands` for
  pinning paths and Ex commands to the dashboard, accepting vim-startify's
  shapes including an explicit shortcut key. A pinned key is taken out of the
  automatic pools first, so no session can be handed the same letter, and a
  key the dashboard already owns is refused rather than silently replacing the
  mapping behind it. A command that fails is reported instead of throwing out
  of the mapping.
- Added `g:simplestartify_skiplist`, defaulting to the `.git` files another
  tool writes (`COMMIT_EDITMSG` and friends). They are readable, and readable
  used to be the only test a recent file had to pass, so a commit cost a
  shortcut slot. It applies both when a buffer is recorded and when the
  dashboard is drawn.
- An entry past the end of its shortcut alphabet is now drawn without a marker
  and opened with the cursor, instead of being given a fake `[?]` key.
- `:SimpleStartifyHealth` gained a SECTIONS block: what would be drawn, with
  entry counts, and which configured section was left out for being empty.
- Added `g:simplestartify_session_autoload`: with no active session, a
  `Session.vim` in the working directory is loaded at `VimEnter` when no file
  was named on the command line, before the dashboard would open, and on a
  global directory change (`:cd`). Loading a session deletes every listed
  buffer first, so both limits are load-bearing: `vim README.md` opens
  README.md and no session, and a window-local `:lcd` -- this plugin's own
  after `g:simplestartify_change_to_dir` or
  `g:simplestartify_change_to_vcs_root`, or any other plugin's -- is not
  entering a project and loads nothing. It goes through the ordinary load
  path, so the modified-buffer refusal, the pre-load persistence write and the
  rollback snapshot all still apply, and it is never adopted as the last
  session or rewritten automatically.
- Added `g:simplestartify_session_savevars` and
  `g:simplestartify_session_savecmds`, appended to the temporary file before
  the rename so a session carrying extra state is still replaced atomically.
  A variable holding something `string()` cannot render as sourceable text is
  skipped instead of producing a session that fails to load.
- Added `g:simplestartify_custom_header` and `g:simplestartify_custom_footer`,
  each a list of lines or a string. A string that looks like a function call
  is evaluated on every draw, which is how a dynamic header works: Vim refuses
  to store a Funcref in a lowercase global (`E704`), so that shape could never
  have been supported. Each layout still renders the lines in its own style,
  and an expression that throws falls back to the built-in banner instead of
  breaking the dashboard.
- Added incremental filtering: `/` and `<C-f>` narrow the dashboard as you
  type, matching the label and the path, session name or command behind it.
  Each keystroke re-draws from the cached model, so no file is stat'ed and no
  directory is scanned while filtering, and the cached model itself is left
  whole so backspacing costs nothing. The query is shown in the footer as well
  as on the command line. `<CR>` ends filter mode and clears the query with
  it, so an entry that leaves the dashboard on screen -- a command, a restyle,
  a session load the modified-buffer check refuses -- does not strand it
  narrowed under a footer whose keys no longer read anything.
- `g:simplestartify_recent_count` now accepts up to 50 instead of 9. Nine was
  the digit alphabet, not a sensible ceiling: entries past it are drawn
  without a marker and reached with `j`/`k` or the filter.
- Added the `User` events `SimpleStartifySessionSavePre`, `SavePost`,
  `LoadPre` and `LoadPost`. `SavePre` runs inside the same `try` as the write,
  so a hook that throws fails the save and leaves the old session file intact.

- Recent files are now tracked as they are opened instead of being read only
  from `v:oldfiles`, which Vim freezes at startup and never updates. Files
  opened during this session appear on the dashboard immediately, including in
  the mid-session `:SClose` flow, and the section is no longer permanently
  empty under `vim -i NONE`, an empty `'viminfo'`, a fresh container, or a
  first-ever launch. In-session entries rank ahead of `v:oldfiles`.
- Added `g:simplestartify_mru_persist`, `g:simplestartify_mru_max`, and
  `g:simplestartify_mru_file` for that record. It is written atomically at
  `VimLeavePre` and merged with whatever another Vim instance wrote, so
  concurrent instances do not discard each other's history. A cache that
  cannot be parsed or written costs entries, never an error or a lost session.
- Added `:SimpleStartifyForget [path]`, `<Plug>(simplestartify-forget)`, and
  the `D` dashboard mapping, which drop a file from the record and from
  `v:oldfiles` so it does not return on the next draw. The removal also
  survives the merge-and-rewrite the cache performs at `VimLeavePre`, so a
  forgotten path does not reappear in the next Vim either; opening the file
  again is what records it once more.
- `:SimpleStartifyHealth` now reports the recent-file count from each source
  and the resolved cache path, which is the answer to "why is this section
  empty".
- Added `?` and `g?` on the dashboard, plus `<Plug>(simplestartify-help)`,
  showing every live key in a popup. It is built from the buffer's actual
  entries, so it always names the current session letters -- the keys that
  replace a normal-mode command while the dashboard is open, which nothing
  previously told you. The footer now degrades by window width instead of
  being ellipsized away, and always keeps the pointer to `?`.
- Disabling the dashboard no longer removes Vim's intro message anyway.
  `shortmess+=I` was applied unconditionally at plugin load, so a user who set
  `g:simplestartify_auto_open = 0` got a blank buffer and no intro. Intro
  suppression now follows that option and can be overridden with the new
  `g:simplestartify_hide_intro`.
- `:SimpleStartifyHealth` now opens a report instead of echoing two lines. It
  answers "why is my recent list empty" by naming an unusable `'viminfo'`,
  catches a mistyped `g:simplestartify_style` once instead of erroring on
  every draw, surfaces leftover `.simplestartify-tmp-*` files from an
  interrupted save, and reports the state of the last-session pointer. `ok` is
  now false for any ERROR-level fact, including the existing-but-unwritable
  session directory and the existing-but-unwritable recent-file cache
  directory, both of which it previously computed and ignored.
- Added `:SimpleStartifyClean` to remove those leftover temporaries.
- Dashboard entries can now be opened in a horizontal split, a vertical split
  or a new tab with `s`/`<C-x>`, `v`/`<C-v>` and `t`/`<C-t>`, and
  `g:simplestartify_open_action` chooses what plain `<CR>` does. The dashboard
  keeps its window for the split verbs, so several files can be opened in a
  row. `s`, `t` and `v` were removed from the session shortcut alphabet so a
  session can never shadow one of them; 17 letters remain against a cap of 13.
- Fixed `SimpleStartifyKey` never rendering. The documented `[key]` highlight
  competed with a whole-line entry match anchored at column 1, which always
  won Vim's earlier-start priority rule, so setting the group had no effect at
  all. Dashboard highlighting now uses text properties, where the key marker
  is a nested higher-priority span; builds without `+textprop` get the same
  structure through a `contained` syntax match. This also replaces roughly
  forty regex rules rebuilt on every draw.
- Fixed a dashboard window resized while focus was elsewhere keeping its old,
  too-wide content. Reflow now walks the windows showing a dashboard instead
  of testing the current buffer, so a `nowrap` dashboard is no longer chopped
  mid-glyph after resizing its neighbour.
- Reflow now re-lays out a cached model and only when the width actually
  changed, instead of re-reading every recent file and re-scanning the session
  directory on every window entry. Session listing stats each file once
  instead of twice per sort comparison. `:SimpleStartifyRefresh` and the `R`
  mapping remain the way to pick up new data.
- Fixed dashboard shortcut letters surviving a refresh. Deleting a session or
  drawing a style with fewer entries left its letter mapped to a lookup that
  matched nothing, so the shadowed normal-mode motion became a silent no-op
  for the life of the buffer. Only keys the dashboard installed are removed,
  so a user's own `FileType startify` mappings are untouched.
- Fixed `g:simplestartify_mru_max = 0` disabling the cap instead of keeping no
  paths. The documented lower bound of the range meant "unbounded", so the
  in-session record and the cache written at `VimLeavePre` grew without limit
  for exactly the user who asked for the smallest possible store.
- Moved the atomic temp-then-rename primitive into
  `autoload/simplestartify/atomic.vim` so the session store and the
  recent-files cache share one implementation and one reserved namespace.
- Moved the repository-free temporary directory the "outside a repository"
  fixtures need into `tests/fixture.vim`, and gave it back the two things
  Vim's own `tempname()` directory was providing before the tests stepped
  outside it. It is now removed on `VimLeave` as well as at the end of the
  script, so a run that dies part way through no longer leaves a fixture tree
  behind for good; and it is created 0700, and created in a way that fails
  when the name already exists, so a symlink pre-created by another user of
  the machine under world-writable `/dev/shm` or `/var/tmp` can no longer
  redirect the fixture into a directory of their choosing. `make check` gained
  a `test-fixture` target covering both.
- Fixed the entire recent-file history being lost whenever Vim did not reach
  `VimLeavePre`. `SIGKILL`, the OOM killer, `pkill vim`, a stopped container
  or a flat battery wrote nothing at all, which is precisely the case a record
  independent of `v:oldfiles` exists for. Recording a file now arms a
  five-second flush window and the timer writes the cache mid-session. The
  window is not restarted by later files, so a busy session cannot postpone
  the write indefinitely; a failed write is not retried until the next file is
  recorded, so a read-only home cannot turn into a doomed rewrite every few
  seconds; and `VimLeavePre` still makes the final attempt, still without
  being able to cost the user their quit. The dashboard also re-reads the
  cache when it draws, so a second Vim's files now appear in a Vim that has
  been open for hours instead of only in the next one to start.
- Fixed the recent-file scan at `VimEnter` being bounded only on the accept
  side. Every candidate that no longer existed paid a `fnamemodify`, the
  skiplist regexes and a `stat` without spending any of the hundred-path
  budget, so a `v:oldfiles` that had been accumulating for years was walked in
  full: 4096 dead paths measured 13 ms of frozen editor on a warm local disk,
  and a network or FUSE home at a millisecond per `stat` makes that seconds on
  every `vim`. Rejects have a budget of their own now -- the search gives up
  after four hundred recorded paths that no longer exist or that
  `g:simplestartify_skiplist` matches, both of which cost the work the budget
  bounds -- and a path that has been judged once is not stat'ed again when the
  record and `v:oldfiles` both name it.
- Fixed session-name completion re-globbing and re-stat'ing the whole session
  directory on every `<Tab>`. `:SSave`, `:SLoad` and `:SDelete` all complete
  from the same listing, which measured 3.8 ms per keypress at 500 sessions;
  it is now reused until the session directory's own modification time
  changes, and a scan that raced the clock within a second of a write is used
  and thrown away rather than remembered, so a session written a moment ago is
  never missing from the next completion.
- Fixed `g:simplestartify_mru_max` values above 4096 being unattainable and
  lossy. The cap was normalized into 0..5000 while the cache was read 4096
  lines at a time, and since each write rewrites whatever the read returned,
  the tail past 4096 was destroyed on the way out rather than merely ignored.
  The read now follows the cap, and the 5000 ceiling is enforced on both sides
  for a value assigned after startup.
- `BufWinEnter` and `BufWritePost` no longer build a throwaway copy of every
  path in the record to find one of them, which cost 0.96 ms per opened file
  at a cap of 4096 -- on every quickfix jump. A plain scan is 3 to 7 times
  quicker at a raised cap and free for a file at the front of the record.
- Fixed forgetting a recent file running its name through `expand()`. That is
  a wildcard, environment-variable, `%`/`#`-special and backtick expander, not
  a path normaliser, and both `:SimpleStartifyForget` and `D` on the dashboard
  applied it to a path taken straight out of the recent-files record -- twice,
  once in each half. A file honestly named `lit$HOME.txt` was rewritten into a
  path that matches no entry, so it was reported as "not a recent file"
  forever and never left the dashboard; a file whose name contains backticks
  had the enclosed text run through the shell. Both now use
  `fnamemodify(':p')`, which is what opening a file has always used, and which
  still resolves `~` and relative names.

## 0.1.0 - 2026-08-07

- Initial Vim9 release with four responsive layouts: `minimal`, `boxed`,
  `centered`, and `terminal`.
- Added width-aware random style selection, configurable candidate pools, and
  optional immediate-repeat avoidance.
- Added recent-file actions, keyboard navigation, refresh/reflow behavior, and
  window-local directory changes for a file or its Git root.
- Added confined session save/load/delete/close operations with same-directory
  replacement, explicit overwrite/deletion/discard gates, load rollback, and
  optional automatic managed persistence. Explicit close always saves its
  active managed session. Whenever a managed rewrite is due, a missing,
  replaced, unreadable, or unwritable file aborts the corresponding pre-load
  or close transition.
- Added non-interactive bare `:SLoad!` restore through the hidden,
  atomically-updated `.simplestartify-last` pointer, plus migration support for
  vim-startify's hidden legacy `__LAST__` file/symlink convention. Named
  `:SLoad! name` retains its modified-buffer discard meaning.
- Moved atomic session-directory writes to collision-free hidden
  `.simplestartify-tmp-*` names. Legal session names cannot enter that
  namespace, and crash leftovers are filtered from listings and completion.
- Added the vim-startify command, option, filetype, and user-event
  compatibility layer.
- Added Vim9 compilation, smoke, layout-width, random-choice, and session
  regression tests behind `make check`.
