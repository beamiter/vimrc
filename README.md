# SimpleMotion

Visible-target motion for Vim9. It labels two-character matches across the
current tab, or visible lines above/below the cursor, with popup hints.

The plugin exposes `<Plug>(simplemotion-overwin-f2)`,
`<Plug>(simplemotion-down)` and `<Plug>(simplemotion-up)` and leaves user keys
untouched. Visible-target motions work in both local and SimpleRemote
document windows.

## Project bookmarks

Run `:SimpleMotionBookmark` on a line you want to revisit. Repeat on that
line to remove the bookmark. The low-priority `B` sign follows edits without
using Vim's letter marks or changing other plugins' signs.

| Command | Action |
| --- | --- |
| `:SimpleMotionBookmarkNext` | Visit the next bookmarked line, wrapping across files |
| `:SimpleMotionBookmarkPrev` | Visit the previous bookmarked line |
| `:SimpleMotionBookmarks` | Append a snapshot to quickfix |
| `:SimpleMotionBookmarks!` | Append a snapshot to this window's location list |

Jumps follow file path and line order and open folds at the destination.
They reuse an existing split in the current tab when possible. The snapshots
include unsaved text and keep the source window focused. Try `:copen` or
`:SimpleFinderQuickfix` to browse them. Export again after editing to
refresh the snapshot.

These commands require `+signs` and named, listed local text buffers.
Bookmarks last until the buffer is unloaded. The project root comes from
Vimrc when available. Standalone use picks the closest parent containing
`.git`, `.hg` or `.svn`, falling back to the file's own directory. Remote
workspaces and buffers under Vimrc's large-file protection are excluded.

## Visible targets

`:SimpleMotionQuickfix` labels visible quickfix results across the current
tab. `:SimpleMotionLocations` uses the invoking window's location list.
Both leave the list index and history untouched. Results in closed folds
or hidden files get no labels. Editing a list, folding a target or moving
its text away from the label cancels the jump. Consecutive results on a
line share one read of that line, including when it appears in two splits.

With SimpleCC, `:SimpleMotionDiagnostics` labels visible diagnostic locations
across the tab. Add `error`, `warning`, `info` or `hint` to select a severity.
Messages at the same position share a label. If that position no longer
matches when the server refreshes diagnostics, the jump is cancelled. The optional
mapping target is `<Plug>(simplemotion-diagnostics)`.

Use `:SimpleMotionLoclist warning` or `:SimpleMotionDiagnostics! warning`
to review visible warnings from every split in the current tab. A new
location list opens in the invoking split. `:lolder` returns to the previous
list. Quickfix stays untouched. A message visible in multiple splits appears
once, while different messages at one position stay separate. This requires
SimpleCC with `DiagnosticEntries()`.

With SimpleMulti, use `:SimpleMotionSelections` to label visible selections
across the current tab. Pick a label to make that range primary, then
`:SimpleMultiRemove` to exclude it from the next edit. Closed folds and
off-screen columns get no labels. Escape cancels. The mapping target is
`<Plug>(simplemotion-selections)`.

## Configuration

Set these options before the plugin loads.

```vim
let g:simplemotion_keys = 'asdfghjklqwertyuiopzxcvbnm'
let g:simplemotion_smartcase = 1
let g:simplemotion_max_targets = 500
```

`g:simplemotion_max_targets` is a hard non-negative cap shared by searches and
line motions; `0` disables target collection. Invalid option types fall back to
the defaults, and an unusable key alphabet falls back to `asdfghjkl`.

Run `make check` for standalone tests, `make check-integration` with sibling
SimpleWhichKey and SimpleMulti checkouts, and `make vim-cc` with a sibling
SimpleCC checkout supporting `DiagnosticEntries()`. Override these paths
with `SIMPLEWHICHKEY_ROOT`, `SIMPLEMULTI_ROOT` or `SIMPLECC_ROOT`.
