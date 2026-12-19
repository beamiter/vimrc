# SimpleEdit

Small editing primitives shared by the Simple workbench:

- asynchronous yank highlighting using text properties;
- moving or duplicating a range of lines with one undo step;
- Julia-compatible LaTeX/emoji Unicode expansion through
  `simpleedit#UnicodeTab()`;
- completion data exposed without taking ownership of insert-mode mappings.

The Unicode table is generated data derived from Julia's REPL completion table
and replaces the runtime dependency on `julia-vim`.

`g:simpleedit_yank_highlight`, `g:simpleedit_yank_duration` and
`g:simpleedit_unicode_filetypes` control the runtime choices. Invalid types
fall back to `1`, `220` milliseconds and `['julia']` respectively.

## Insert a Unicode symbol

Run `:SimpleEditUnicode alpha` to insert α before the cursor in any filetype.
Press Tab after a prefix such as `alph` or `\alph` for case-sensitive name
completion, even without plugins for search.
With SimpleFinder, `:SimpleEditUnicode` opens the bundled table for fuzzy
search. Use `make vim-finder` to exercise the picker with a sibling checkout.

Run `:SimpleEditUnicodeInfo` on a character to see its Unicode code points
and any matching names from the table. Enter code points directly with
`:SimpleEditUnicode U+1F680` for 🚀 or `:SimpleEditUnicode U+0065 U+0301`
for an e with a combining acute accent. Use four to six hexadecimal digits
per code point. A control character or invalid code point cancels the
entire insertion. These commands also work without SimpleFinder.

To replace several occurrences at once, select them with SimpleMulti and
add `!` to the Unicode command. For example, to turn arrows into →, run

```vim
:SimpleMultiSearch ->
:SimpleEditUnicode! rightarrow
```

Vertical cursors insert the symbol without replacing any text. Undo restores
the entire change in one step. Without active selections, the bang form
leaves the buffer alone. If you use the symbol picker, changing the selection
while it is open cancels the insertion. Run `make vim-multi` with a sibling
SimpleMulti checkout, or `make vim-multi-finder` with SimpleFinder as well.

## Move and duplicate lines

`:SimpleEditMoveUp` and `:SimpleEditMoveDown` move the current line or an
Ex range. Pass a distance, e.g. `:3,6SimpleEditMoveDown 2`. A closed fold
counts as one visible unit. `:SimpleEditDuplicateUp` and
`:SimpleEditDuplicateDown` select the new copy. No keys are assigned.

For example, to keep a Visual selection active while moving it repeatedly,
map the actions in both modes.

```vim
nmap <M-j> <Plug>(simpleedit-move-down)
xmap <M-j> <Plug>(simpleedit-move-down)
nmap <M-k> <Plug>(simpleedit-move-up)
xmap <M-k> <Plug>(simpleedit-move-up)
```

The corresponding duplicate targets are `<Plug>(simpleedit-duplicate-up)`
and `<Plug>(simpleedit-duplicate-down)`.

### Move or duplicate several blocks together

With SimpleMulti, add `!` to any of those commands. For example, to
duplicate each block of lines containing `old` and change only the copies,
run

```vim
:SimpleMultiSearch old
:SimpleEditDuplicateDown!
:SimpleMultiReplace new
```

Lines with several matches are copied once. Contiguous lines stay together.
`:SimpleEditMoveUp! 2` moves all selected blocks by the same number of
physical lines, stopping together at the buffer edge. The selections or
insertion cursors follow the moved lines or the copies. Each line command
is one undo step. Use an explicit range without `!` to work with closed
folds as visible units. Run `make vim-multi` with a sibling SimpleMulti
checkout to test these commands.
