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
