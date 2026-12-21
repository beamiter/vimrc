# Simplegit

Simplegit brings GitLens-style Git insight to Vim 9: an inline current-line blame annotation, a whole-file blame sidebar, file history, diff against any revision, commit inspection, a repository status window, and hunk handling: sign-column change markers with navigation, preview, stage and undo.

Like the other `simple*` plugins, rendering stays in Vim9script and all git work runs in a small asynchronous Rust daemon over a JSON line protocol — editing never waits on `git`.

## Features

- **Inline line blame** (GitLens style): `author, 3 days ago • commit summary` appears as virtual text after the current line, debounced and only when the buffer is unmodified. One line is blamed at a time (`git blame -L`) and cached per line, so deep history costs nothing extra; the layout is `g:simplegit_blame_format`.
- **Blame sidebar** (`:SimpleGitBlame`): per-line commit/date/author, scroll-synced with the file; `<CR>` opens the commit, `p` pops up its details, `q` closes.
- **File history** (`:SimpleGitHistory`): `git log --follow` for the current file; `<CR>` shows the commit's changes to this file, `a` the whole commit.
- **Commit graph** (`:SimpleGitLog`): repository-wide `git log --graph` with branch topology, refs and dates; `<CR>` shows the commit under the cursor, `m` loads more commits.
- **Diff against a revision** (`:SimpleGitDiff [rev]`): vertical `diffthis` split of the working file against HEAD or any revision.
- **Commit inspection** (`:SimpleGitShow [rev]`): message, stats and patch with `git` syntax highlighting.
- **Repository status** (`:SimpleGitStatus`): branch plus changed files; `<CR>` opens a file, `d` opens and diffs it, `a`/`u` stage/unstage it, `A`/`U` stage/unstage the whole repository, `R` refreshes.
- **Line blame popup** (`:SimpleGitBlameLine`): commit, author, date, and summary for the line under the cursor.
- **Hunk handling** (GitGutter style): `+`/`~`/`_` signs for changes against the index — updated live while you type, without saving — plus hunk navigation (`:SimpleGitHunkNext`/`Prev`), a diff preview popup, and per-hunk stage (`:SimpleGitHunkStage`) and undo (`:SimpleGitHunkUndo`). Stage, revert and preview also take a range, so a visual selection acts on every hunk it touches, and `ih` / `ah` select a hunk as a text object.
- **Statusline API**: `simplegit#StatusLine()` renders `main ↑2 ↓1 +12 ~3 -1`; `simplegit#StatusDict()`, `simplegit#Head()` and `simplegit#HunkSummary()` expose the same data, and every file buffer carries `b:simplegit_status_dict`, sign column on or off. All of it reads caches the plugin already keeps — not the daemon and not the filesystem — so it is safe on the redraw path; no statusline plugin needs to run its own `git`.
- **Remote workspaces** (SimpleRemote): a `remote:///path` buffer, which has no local file at all, gets the same blame, history, hunks, status and commits as any other — the daemon runs `<simpleremote exec prefix> git -C <remote dir> …` instead of its own local git, so nothing is reimplemented for SSH or Docker. Prefixed requests use their own concurrency pool and index queue, so a stalled connection cannot hold up local repositories. Optional (`g:simplegit_remote_git`) for projected sshfs/bind-mount workspaces too. See [Remote workspaces](#remote-workspaces).
- Asynchronous daemon with a version/capability handshake, request correlation, concurrency limiting and timeouts; the live diff hands unsaved buffer text to git through a private scratch directory created and removed around that one diff (0700, files 0600); index-changing requests run through a FIFO lane, while UI replies are tied to their initiating tab/window/repository and never pull focus back after you move on. `:SimpleGitHealth` exposes the negotiated support.

## Requirements

- Vim 9.1 with `+vim9script`, `+job`, `+channel`.
- Virtual text (patch 9.0.0067+) for the inline annotation; `+popupwin` for popups; `+timers` for debouncing. Everything else degrades gracefully.
- Git, and Rust/Cargo 1.88 or newer to build the daemon.

Simplegit is Vim9-only. Neovim does not implement Vim9script or Vim's job/channel API, so it is not supported by this plugin.

## Installation

With vim-plug:

```vim
Plug 'beamiter/simplegit', {'do': './install.sh'}
```

Or clone/update the plugin and run:

```sh
./install.sh
```

The installer performs a locked release build, atomically installs `lib/simplegit-daemon`, and generates Vim help tags when `vim` is on `PATH`. Rerun it after every source update.

## Usage

| Command | Action |
| --- | --- |
| `:SimpleGitBlame` | Toggle the blame sidebar |
| `:SimpleGitBlameLine` | Popup blame for the current line |
| `:SimpleGitHistory` | File history window |
| `:SimpleGitLog` | Repository commit graph |
| `:SimpleGitPickLog[!] [query]` | Find a recent commit in SimpleFinder. Add `!` to follow the current file's history across renames. |
| `:SimpleGitPickDiff [query]` | Compare the current buffer with the same path on a local branch, remote-tracking branch or tag |
| `:SimpleGitDiff [rev]` | Diff file against `rev` (default `HEAD`) |
| `:SimpleGitShow [rev]` | Show a commit |
| `:SimpleGitPickStatus [query]` | Search local changes with SimpleFinder by path or status, e.g. `staged` or `conflict`. Works in a status window while it refreshes. |
| `:SimpleGitGrepChanged[!] [pattern]` | Search the full text of changed files in the local worktree. Use a Vim regex or add `!` for literal text. Omit the pattern to enter it at a prompt. |
| `:SimpleGitStatus` | Repository status window |
| `:SimpleGitStageAll` / `:SimpleGitUnstageAll` | Stage / unstage the whole repository |
| `:SimpleGitToggleLineBlame` | Toggle the inline annotation |
| `:SimpleGitHunkNext` / `:SimpleGitHunkPrev` | Jump to the next/previous hunk |
| `:SimpleGitPickHunk [query]` | Filter the current file's unstaged hunks in SimpleFinder and preview each diff |
| `:SimpleGitProjectHunks` | Collect unstaged changes across the local project in quickfix, including edits in hidden tracked buffers. |
| `:SimpleGitHunkList` | Send unstaged hunks to the current window's location list. Use `:lnext` or `:lopen` to review them. Unsaved edits are supported within the live diff limit. |
| `:[range]SimpleGitSelectedLinesPreview` | Read-only diff of selected saved lines (Linux x86-64) |
| `:[range]SimpleGitHunkPreview` | Popup diff of the hunk under the cursor, or of every hunk in the range |
| `:[range]SimpleGitHunkStage` | Stage the hunk under the cursor, or every hunk the range touches |
| `:[range]SimpleGitHunkUndo` | Revert the hunk under the cursor, or every hunk the range touches |
| `:SimpleGitToggleSigns` | Toggle the sign-column markers |
| `:SimpleGitHealth` | Diagnostics |

### Find a commit

From a readable file in a local Git worktree, try `:SimpleGitPickLog parser`
to search recent commits on the current branch or
`:SimpleGitPickLog! Alice` to narrow the history to that file. Type a
subject, author, date or commit ID. Repository rows also include refs.
The picker previews commit metadata. Press Enter for the full message,
stats and patch, then `q` to return. Esc cancels the picker.

This uses SimpleFinder with picker validation and the existing asynchronous
SimpleGit daemon. It searches the first page of the corresponding history
(default 200, capped at 1000 commits). For older commits use
`:SimpleGitLog` and press `m`. The picker leaves the index, unsaved edits
and both result lists alone.

### Compare with a branch or tag

Open a local UTF-8 file and run `:SimpleGitPickDiff release` to search
matching branches and tags, or omit the query to see all candidates.
Press Enter to compare a read-only snapshot of the selected revision with
the current buffer, including unsaved text. Use `]c` and `[c` to move
between changes. Press `q` or Esc on either side to return. The source
window keeps its original diff settings.

SimpleFinder with picker validation and the daemon's `ref_compare`
capability are required. Run `./install.sh` after upgrading. Git reads up
to 1000 local refs ordered by creator date, including already fetched
remote-tracking branches. The chosen commit stays fixed even if the ref
moves. The path must be a regular file in both versions. Each side must
be below 2 MiB and 100,000 lines, with each line below 20,000 bytes.

### Search changed files

For a review of just the changed lines, run `:SimpleGitProjectHunks` and
then `:copen`. Each row shows a hunk's type and the first text added or
removed. Use `:SimpleFinderQuickfix delete` to focus on deletions or
`:cnext` to move between hunks. This compares tracked files with the
index, including unsaved changes. Staged-only edits, untracked files,
deleted files and conflicts remain available in `:SimpleGitStatus`.
See `:help :SimpleGitProjectHunks` for the review limits.

Run `:SimpleGitGrepChanged! TODO` and use `:copen` or `:cnext` to review
the matches. Git enumerates staged, unstaged and untracked files, including
files in new directories. Search reads the current working text, including
hidden edits and tracked buffers changed only in Vim. It follows renames to
their destination. Deleted files, symlinks and binary files are skipped.

Each matching line appears once. With the companion plugins you can filter
the list using `:SimpleFinderQuickfix`, import the files into an open tree
with `:SimpleTreeMarkQuickfix`, or select matches in the current file with
`:SimpleMultiFromQuickfix`. Rebuild SimpleGit with `./install.sh` after
updating. See `:help :SimpleGitGrepChanged` for the search limits.

### Selected lines: review and optional staging (Linux x86-64)

In an unmodified local file, select a range in Vim and run
`:'<,'>SimpleGitSelectedLinesPreview` (or use `:12,14SimpleGitSelectedLinesPreview`).
Without a range it uses the cursor line. The split is read-only; press `q`
to close it without staging. In a supported preview, press `S` (or run
`:SimpleGitStageReviewedLines`) and explicitly choose **Stage**. Cancel is the
default. The review is single-use after confirmation and only stages the shown
patch; it never writes the file or commits. If the original Vim view, saved
bytes or Git index changed, open a fresh preview. If the daemon cannot confirm
a result, check the Git index before retrying. Reload if another process changed the saved bytes since Vim
last read them. Reinstall the preview daemon after updating the plugin.

The standalone equivalent is
`./lib/simplegit-daemon --preview-selected-lines 12 14 -- /path/to/tracked-file`.
The inclusive range is in the saved file, not unsaved Vim text. The preview
reports the worktree/path, mode, original indexed blob ID, saved blob ID and
proposed blob ID, then the Git-rendered patch. For an ordinary single Git
index of at most 8 MiB, it also reports an `index-snapshot` identifier and
rejects changes to the entire index during preview, including unrelated paths.
Unsupported index layouts, such as linked worktrees and split indexes, do
not produce a usable index identifier. The identifier does not reserve the index or authorize a write.
The preview does **not** stage anything,
write Git objects or change the existing hunk commands. Partial insertions are
supported; a replacement must include every new line in its run or the preview
refuses to guess which deletions you intended. Deletion-only changes are not
implicitly selected. CRLF and missing final newlines are preserved.

This mode supports small, ordinary local UTF-8 tracked files with simple
ASCII repository-relative names. It rejects symlinks, mode changes, special
index entries and any Git attributes or autocrlf setting that could change
the line coordinate system. It checks the captured target index entry and
saved file again before reporting but does not reserve the index afterward.
#### Explicit staging from the CLI

Only after reviewing that preview, pass its `index-snapshot`, `saved` and
`proposed` values, along with the same saved-file range and path:

```sh
./lib/simplegit-daemon --stage-selected-lines-confirmed INDEX_SNAPSHOT SAVED PROPOSED 12 14 -- /path/to/tracked-file
```

If another writer changed the index, the saved bytes changed, or Git cannot
acquire and prove ownership of its normal index lock, the confirmation is
refused. Re-open the preview rather than retrying the old confirmation. Only
ordinary single-index Linux x86-64 worktrees with accessible `/proc` support this
operation. The command stages the reviewed blob only; it does not save, commit,
push, or overwrite the worktree. Vim's preview command is still read-only.

### Statusline

```vim
set statusline+=%{simplegit#StatusLine()}
autocmd User SimpleGitUpdate redrawstatus!
```

`simplegit#StatusLine()` returns `main ↑2 ↓1 +12 ~3 -1` — upstream distance
plus added/changed/removed lines in the current buffer — and an empty string
while the branch is unknown or the buffer is outside a repository, so it can be
concatenated unconditionally. `simplegit#StatusDict([bufnr])` returns the same
as `{'head', 'ahead', 'behind', 'added', 'changed', 'removed'}`, mirrored on
every file buffer as `b:simplegit_status_dict`. `User SimpleGitUpdate` fires
when that dict changes, and only when something is listening. None of these
accessors dispatches a request, touches the filesystem or blocks; the branch is
read once per repository from the buffer lifecycle instead, and each buffer
resolves its repository once. See `:help simplegit-statusline`.

Whole-repository stage/unstage is an additive protocol-5 capability. If Vim
finds an older protocol-5 daemon, these two commands fail closed with an
upgrade message instead of sending an operation the daemon may misinterpret;
the rest of Simplegit continues to work. Rerun `./install.sh` after updating.

Every view opened by an asynchronous reply — `:SimpleGitShow`,
`:SimpleGitHistory`, `:SimpleGitLog`, `:SimpleGitDiff` and the status window —
remembers the window that asked for it. Move to another window or tab before
the reply lands and it is discarded instead of opening a split where you now
are, and a newer request for the same view supersedes an older one. Reusing a
scratch window is scoped to the current tab, so a view never pulls you into
the tab that first opened it.

Status is latest-request-wins, including the first asynchronous open. A
commit message is likewise generation-guarded: a second `:write` is refused
while the commit is pending, and text typed after the first `:write` is kept
open for a deliberate follow-up instead of being discarded by the reply.
Changes made outside Vim — a `git checkout`, `commit` or `rebase` in another
terminal — are reported by the daemon itself: it polls each repository's git
directory and pushes a change event, so signs, blame and the branch update
without waiting for `FocusGained`, which a terminal Vim may never receive.
See `g:simplegit_watch`.

While a status view is open, `FocusGained` and `ShellCmdPost` refresh it
automatically after a 150 ms debounce. Bursts coalesce, only the existing
window/repository is updated, and an asynchronous reply never changes the
current tab, window, or buffer. Set `g:simplegit_status_auto_refresh = 0` to
disable Focus/Shell-driven refreshes, or tune the debounce with
`g:simplegit_status_refresh_delay`; `R` remains an immediate manual refresh.
Explicit status opens and in-place refreshes share one buffer generation, so
their replies are latest-request-wins even when the two kinds race. Repository
matching resolves symlinks and uses the nearest `.git` directory or gitfile,
so a mutation from a sibling directory refreshes the same worktree view.
Every in-place refresh records both the fallback line and the selected status
path. Reordered rows therefore keep the cursor on the same file; rename rows
also match Git's original path. If the entry disappears, the cursor falls back
to the nearest surviving line (including the clean placeholder or header).

Default mappings (only installed when the keys are free; disable with `let g:simplegit_enable_default_mappings = 0`):

| Mapping | Action |
| --- | --- |
| `<leader>gb` | Blame sidebar |
| `<leader>gm` | Line blame popup |
| `<leader>gh` | File history |
| `<leader>gd` | Diff against HEAD |
| `<leader>gs` | Repository status |
| `]g` / `[g` | Next / previous hunk |
| `<leader>gp` | Preview hunk |
| `<leader>ga` | Stage hunk (visual: every hunk in the selection) |
| `<leader>gu` | Undo hunk (visual: every hunk in the selection) |
| `ih` / `ah` | Hunk text object, without / with the blank lines below it |

## Remote workspaces

With [SimpleRemote](https://github.com/beamiter/simpleremote) connected to an SSH host or a Docker container, Simplegit runs git **on that host**. Every request carries the argv prefix from `g:SimpleRemoteExecArgv()` and the directory git must run in, and the daemon executes `<prefix> git -C <remote dir> …`; the daemon itself stays local and keeps owning the timeouts, concurrency and parsing.

- Virtual-mode buffers (`remote:///abs/path`, `buftype=acwrite`) get the inline annotation, the blame sidebar, history, the commit graph, diff, show, the sign column with stage/undo, the status window, commits and `b:simplegit_status_dict` — everything a local buffer gets.
- Repository identity is namespaced as `remote://<dir>`, so a checkout at the same absolute path on both machines never shares a branch, a watch or a status view.
- The repository watch is refused for a workspace (the daemon cannot stat a git directory that lives elsewhere); remote buffers are re-read on `User SimpleRemoteFilesChanged` instead, alongside `FocusGained`/`ShellCmdPost`.
- Debounces are longer, because each request is a round trip: `g:simplegit_remote_blame_delay` and `g:simplegit_remote_hunk_delay` (750 ms each). The live buffer-vs-index diff reads the index through the workspace and diffs locally, so unsaved text is never shipped across.
- `g:simplegit_remote_git`: `'auto'` (default, `remote://` buffers only), `'always'` (projected sshfs / bind-mount / mapped files as well, so `git status` stops walking the mount), `'never'`.

None of this requires SimpleRemote: without it every buffer is local. When remote git cannot be used — no workspace, no git on the host, no argv-safe transport, or a daemon that predates the `remote_exec` capability — the reason is said once and shown by `:SimpleGitHealth`, and nothing is sent. A background refresh never announces a disconnect, but a command you typed is always told why it did nothing. See `:help simplegit-remote`.

## Configuration

```vim
let g:simplegit_auto_enable = 1        " start on VimEnter
let g:simplegit_line_blame = 1         " inline current-line annotation
let g:simplegit_blame_delay = 350      " ms of cursor rest before it appears
let g:simplegit_blame_format = '%a, %w • %s'  " %a %e %h %d %w %s
let g:simplegit_blame_width = 34       " sidebar width
let g:simplegit_history_limit = 200    " max commits in :SimpleGitHistory
let g:simplegit_log_limit = 200        " commits per :SimpleGitLog page
let g:simplegit_signs = 1              " sign-column hunk markers
let g:simplegit_max_signs = 500        " place no signs above this count
let g:simplegit_hunk_delay = 300       " live-diff debounce while typing (ms)
let g:simplegit_watch = 1              " daemon reports changes made outside Vim
let g:simplegit_watch_interval = 2000  " how often it polls each repository (ms)
let g:simplegit_status_auto_refresh = 1 " refresh open status after Focus/Shell
let g:simplegit_status_refresh_delay = 150 " external status refresh debounce
let g:simplegit_live_max_bytes = 1048576 " live-diff buffer size cap
let g:simplegit_daemon_path = ''       " explicit daemon binary path
let g:simplegit_remote_git = 'auto'    " workspace git: auto | always | never
let g:simplegit_remote_blame_delay = 750 " annotation debounce, remote buffers
let g:simplegit_remote_hunk_delay = 750  " live-diff debounce, remote buffers
```

See `:help simplegit` for the full reference, highlight groups, and troubleshooting.

## Development

`make check` runs the quality gate: `cargo fmt --check`, `cargo clippy -D warnings`, Rust protocol/parser/FIFO tests, the vendored simplecore bundle checksum, and headless Vim suites — smoke, real-Git integration, commit flow, old-daemon capability and status races, the statusline API, per-line blame, asynchronously opened views, hunk navigation, remote workspaces, the supervisor regression suite and a `:defcompile` of every Vim9 function. CI runs the same gate plus an installer/handshake verification; its MSRV job derives the expected toolchain from `Cargo.toml`.

## License

MIT
