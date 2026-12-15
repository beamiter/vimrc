# SimpleMotion

Visible-target motion for Vim9. It labels two-character matches across the
current tab, or visible lines above/below the cursor, with popup hints.

The plugin exposes `<Plug>(simplemotion-overwin-f2)`,
`<Plug>(simplemotion-down)` and `<Plug>(simplemotion-up)` and leaves user keys
untouched. It operates on displayed Vim buffers, so local and SimpleRemote
buffers behave identically.

With SimpleCC, `:SimpleMotionDiagnostics` labels visible diagnostic locations
across the tab. Add `error`, `warning`, `info` or `hint` to select a severity.
Messages at the same position share a label. If that position no longer
matches when the server refreshes diagnostics, the jump is cancelled. The optional
mapping target is `<Plug>(simplemotion-diagnostics)`.

With SimpleMulti, use `:SimpleMotionSelections` to label visible selections
across the current tab. Pick a label to make that range primary, then
`:SimpleMultiRemove` to exclude it from the next edit. Closed folds and
off-screen columns get no labels. Escape cancels. The mapping target is
`<Plug>(simplemotion-selections)`.

Configure it before the plugin loads:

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
SimpleCC checkout supporting `DiagnosticLocations()`. Override these paths
with `SIMPLEWHICHKEY_ROOT`, `SIMPLEMULTI_ROOT` or `SIMPLECC_ROOT`.
