# SimpleMulti

Selection-first multiple editing for Vim9. `<C-n>` selects the word under the
cursor and then its next occurrence; `:SimpleMultiAll` selects every exact
occurrence. Vertical cursors, insert, append, replace and delete operations are
applied as one undo block.

Vertical cursors keep their display column across tabs and short lines, while
edits on a short line clamp safely to its end.

Use a count to select several places in one step. For example, `3<C-n>`
selects the word at the cursor and the next three matches. `4<C-Down>`
adds four insertion cursors below. Changing direction skips existing
cursors, so you can extend the set above its first line too.

`:SimpleMultiUndo` restores the previous selections, primary and cursor,
including after an accidental skip, filter, removal or clear. A counted
gesture is one step. Each buffer keeps up to 32 steps until its next text
change. Use Vim's `u` to undo a text edit. The optional Normal mapping is
`nmap <leader>xU <Plug>(simplemulti-undo)`.

`g:simplemulti_max_selections` caps a scan at 1000 selections by default;
non-positive or non-numeric values fall back to that safe default.

Unlike UI-heavy multicursor emulation, SimpleMulti keeps ordinary Vim modes
intact and exposes explicit batch-edit commands. It works unchanged in
SimpleRemote buffers because edits remain normal buffer modifications.

## Review and edit multiple places

Select a word with `<C-n>`, then use `:SimpleMultiSkip` to move just the
primary selection to the next match. `:SimpleMultiFocusNext` and
`:SimpleMultiFocusPrev` cycle through the selections for review. Drop the
current one with `:SimpleMultiRemove`. With SimpleMotion installed, use
`:SimpleMotionSelections` to pick the primary directly by its on-screen label.

Use `:SimpleMultiFilter ^item` to keep selected text starting with `item`,
or `:SimpleMultiFilter! ^test_` to exclude test names. Patterns respect
`ignorecase` and `smartcase`. An empty result leaves the selection intact.
Filtering locks in the reviewed subset. A later `:SimpleMultiAll` can only
select those ranges, even if all remaining items matched the filter.

After a Vim `/` search, `:SimpleMultiSearch` turns its pattern into editable
selections in the current buffer, including unsaved edits. For example,
`:10,40SimpleMultiSearch id=\zs\d\+` selects the numbers following `id=` on
lines 10–40. Use Vim single-line string patterns without enclosing slashes.
The command preserves the search register and the last substitute command.
An empty match or too many results leaves the previous selection intact.

To collect matching source lines without duplicates, run these commands.

```vim
:SimpleMultiSearch TODO
:SimpleMultiLines
:SimpleMultiUnique
:SimpleMultiYank a
```

`:SimpleMultiLines` selects the content of each matching line once, including
lines reached by vertical cursors. It leaves leading and trailing spaces and
tabs outside the selection. Add `!` to include that whitespace. Empty spans
are skipped. If nothing remains, the previous selections stay in place.

`:SimpleMultiUnique` keeps the first occurrence of each distinct selection in
file order. Use `:SimpleMultiUnique!` for case-insensitive comparison. Both
commands only change the selection. You can review it before copying or
editing, and `:SimpleMultiAll` remains limited to that set.

### Edit search results in the current file

After a project search, open one of the matching files and run
`:SimpleMultiFromQuickfix`. It selects the exact hits in that buffer and
leaves other files, the result list and the cursor alone. Add `!` to read
the current window's location list instead. For example, in Vim itself

```vim
:vimgrep /old_name/gj %
:SimpleMultiFromQuickfix
:SimpleMultiReplace new_name
```

Use `:SimpleMultiUndo` to go back to the previous selection before editing.
After the replacement, one `u` restores the text.

This also works with Vimrc project searches that include exact byte spans,
including multiple matches on one line. For Vimrc diagnostics the buffer
version must also match. If any result in this file has stale text, a
truncated range, overlapping matches or no exact single-line range, the
previous selection stays intact. Refresh or filter the list and try again.
For lists created by `:SimpleMultiLoclist`, use `:SimpleMultiFromLoclist`.

### Review and filter selections in the location list

`:SimpleMultiLoclist` adds a new entry to the current window's location list
history. It leaves the cursor, split layout and global quickfix list alone.
Use `:lopen` to inspect the results, or use the Vimrc workbench's `:LLFilter`
to narrow the list. Back in the original file window, run
`:SimpleMultiFromLoclist` to make the remaining entries the active selections.

For example, with Vimrc installed, select words, keep the ones prefixed with
`api_` and convert those to uppercase.

```vim
:SimpleMultiSearch \k\+
:SimpleMultiLoclist
:LLFilter ^api_
:SimpleMultiFromLoclist
:SimpleMultiTransform upper
```

The two location list commands work without Vimrc too. The list remembers
the original source window, buffer and text version. Editing the buffer
invalidates the export, even after undo. Clearing the selections does not.
A stale entry, a duplicate or a missing metadata field stops the whole
import and leaves the current selections untouched. Only text selections
can be exported. For vertical cursors, use `:SimpleMultiLines` first.

### Convert selected names

Select the names with `<C-n>`, `:SimpleMultiSearch` or
`:SimpleMultiFromQuickfix`, then run `:SimpleMultiTransform snake`. Each
selection converts independently. Press Tab after the command to browse
all styles.

| Style | Result for `getHTTPServer2ID` |
| --- | --- |
| `snake` | `get_http_server2_id` |
| `camel` | `getHttpServer2Id` |
| `pascal` | `GetHttpServer2Id` |
| `kebab` | `get-http-server2-id` |
| `constant` | `GET_HTTP_SERVER2_ID` |

Spaces, tabs, underscores and hyphens separate words inside a name.
Leading and trailing separators stay intact. For example, `__用户ID2__`
becomes `__用户_id2__` in snake case. Select only the name in an expression
such as `obj.getHTTPServer2ID()`. A selection containing syntax such as a
dot or parentheses, or consisting entirely of separators, cancels the
whole batch. This edits only the selected text in this buffer.

### Change case or reorder text

`:SimpleMultiTransform` also accepts `upper`, `lower`, `swapcase`, `sort` and
`reverse`. To alphabetize identifiers in a list such as `pear, fig, apple`,
select them with `:.SimpleMultiSearch \k\+` and run
`:SimpleMultiTransform sort`. The result is `apple, fig, pear`. Sorting uses
case-sensitive byte order. `reverse` swaps the order of whole values.
Both commands fill the selected positions in file order, leaving commas,
indentation and other unselected text in place, even across lines. Every
transform uses one undo step and preserves your registers. A conversion
that changes nothing keeps the selection active.

### Number selections or cursors

To turn `id=?, id=?, id=?` into `id=010, id=015, id=020`, use these commands.

```vim
:.SimpleMultiSearch id=\zs?
:SimpleMultiNumber 10 5 3
```

`:SimpleMultiNumber [start [step [width]]]` replaces selections in file
order, even if the search wrapped. At vertical cursors it inserts numbers
without removing text. The defaults count upward from `1`. Use
`:SimpleMultiNumber 1 -1 2` to count down through `01`, `00`, `-01`.
The width is a minimum of 0 to 64 digits, excluding any minus sign.
Numbers are decimal. A zero step repeats the starting value.

One `u` undoes the entire edit. Invalid input, integer overflow and a
sequence identical to the selected text leave all selections intact.
Map `<Plug>(simplemulti-number)` in Normal mode for the default sequence.

### Adjust existing numbers

To move three existing offsets together, start with
`offset=009, offset=+03, offset=-001` and run

```vim
:.SimpleMultiSearch offset=\zs[+-]\=\d\+
:SimpleMultiAdjust -2
```

The result is `offset=007, offset=+01, offset=-003`. Select the sign along
with the digits. Each value keeps its own leading-zero padding. For example,
subtracting one from `10` gives `9`, while `010` becomes `009`.

`:SimpleMultiAdjust` adds one by default. Supply a signed decimal amount to
add or subtract any step. One `u` restores the batch. A non-integer, an
empty cursor, an overflow or a zero step leaves all selections intact.
The Normal-mode targets `<Plug>(simplemulti-increment)` and
`<Plug>(simplemulti-decrement)` take an optional count.

### More editing operations

Select a fragment such as `http://` or part of an identifier in characterwise
Visual mode. Type `:SimpleMultiAll` with the Visual range to select literal
matches on every line. `:SimpleMultiNext` takes the fragment and the next
match. Both use a single-line selection and preserve the yank registers.

`:SimpleMultiReplace`, `:SimpleMultiInsert` and `:SimpleMultiAppend` with no
argument preview the first few affected lines as you type. Enter accepts
nonempty input. Escape leaves the text, undo history and selections alone.
Set `g:simplemulti_preview_lines` to zero to disable the popup (default 4).

`:SimpleMultiYank a` copies selections as separate lines into register a.
`:SimpleMultiPaste a` replaces selections or inserts at vertical cursors.
One line is repeated, and N lines go to N selections in **file order**.
A mismatched count leaves everything in place. Omit the register to use
the unnamed register.

On a Vim without a working clipboard, install SimpleClipboard for
`:SimpleMultiYank +` and `:SimpleMultiPaste +`. The latter accepts CRLF and
one trailing newline. An asynchronous reply is ignored if the originating
window, cursor, buffer, selection or paste request has changed.

With SimplePairs installed, `:SimplePairsSurround [` wraps each selected
fragment in brackets. Vertical cursors receive an empty pair. The operation
is a single undo step.

With SimpleEdit installed, `:SimpleEditUnicode! rightarrow` replaces each
selection with → or inserts it at each vertical cursor. Omit the name to
choose a symbol through SimpleFinder.

Use `:SimpleEditDuplicateDown!` to copy all selected lines, then
`:SimpleMultiReplace` to edit just the new copies. `:SimpleEditMoveUp! 2`
moves the selected blocks together, retaining every selection.

With SimpleComment installed, `:SimpleCommentSelections` toggles comments
only on the lines with selections. Multiple hits on one line count once.

With SimpleCC, `:SimpleCCSelectReferences` starts a session restricted to
the current symbol's document highlights. `:SimpleMultiAll` restores this
set after removals. SimpleLine can show the primary index and count.

You can add your own bindings for these actions.

```vim
xmap <C-n> <Plug>(simplemulti-next)
xmap <leader>xa <Plug>(simplemulti-all)
nmap <leader>xs <Plug>(simplemulti-skip)
nmap <leader>xe <Plug>(simplemulti-replace)
nmap <leader>xp <Plug>(simplemulti-paste)
```

See `:help simplemulti-api` for the validated byte-range handoff.

## Reproducible timings

On Linux, `python3 bench/compare.py` runs the same select, replace and undo
sequence in terminal Vim and VS Code with four text fixtures. It checks the
selection count and the entire edited and restored document on every run.
See [the benchmark guide](bench/README.md) for dependencies, optional vimrc
testing and the limits of comparing command timings.
