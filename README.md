# SimpleEdit

Small editing primitives shared by the Simple workbench:

- asynchronous yank highlighting using text properties;
- moving, duplicating, aligning, naturally sorting and deduplicating lines
  with one undo step per change;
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

## Sort lines and remove duplicates

Use `:SimpleEditSort` to order a list of names such as `item2`, `item10`
and `item100`. Each run of ASCII digits compares by value, even for numbers
too large for an integer. Equal keys retain their original order, including
when sorting downwards with `:SimpleEditSort!`. Add `i` to ignore case.

`:SimpleEditUnique` keeps the first occurrence of each complete line in the
original order. Spaces and leading zeros matter. Use `:SimpleEditUnique i`
to ignore case. For example, to deduplicate selected lines before sorting
them in descending order:

```vim
xmap <leader>cZ <Plug>(simpleedit-unique)
xmap <leader>cD <Plug>(simpleedit-sort-desc)
xmap <leader>cA <Plug>(simpleedit-sort)
```

Select the lines, press your leader followed by `cZ`, then leader and `cD`.
The result stays selected linewise, including when you selected upwards.
These are optional mappings. The plugin does not bind a leader key.

Without a range, the commands act on adjacent visible nonblank lines with
the same leading whitespace as the cursor line. A trailing header followed
by a more deeply indented line is left in place. Use an explicit range to
choose the exact lines, e.g. `:3,11SimpleEditSort i` or
`:%SimpleEditUnique`. Open any closed folds in that range first.

Each change takes one undo step and leaves registers alone. In Normal mode
the cursor follows its line, or the first surviving copy of a duplicate.
A read-only or unmodifiable buffer is left alone.

## Sort records by a field

Put the cursor on a whitespace-separated field and run
`:SimpleEditSortField`. For example, put the cursor on `item10` in
the following records to sort by the second field.

```text
alice   item10  ready
béa     item2   active
小明    item02  ready
```

The order becomes béa, 小明, alice. The tied keys `item2` and `item02`
also retain their order when sorting downwards with `:SimpleEditSortField!`.
The cursor and local letter marks follow their records. A single `u` restores
the prior order.

Give a one-based field number to sort without moving the cursor. The
following commands sort the current block by its second word, sort lines
2 through 20 by their third comma-separated field in descending order,
and sort all lines by the second tab-separated field, respectively.

```vim
:SimpleEditSortField 2
:2,20SimpleEditSortField! 3 ,
:%SimpleEditSortField 2 <Tab>
```

By default, runs of spaces and tabs form one separator and indentation
is ignored. A literal separator such as `,`, `::` or `<Tab>` keeps empty
fields and surrounding spaces. Quoted text has no special treatment.
A missing field on any row cancels the entire sort. The same range and
fold rules as `:SimpleEditSort` apply. Use editable text with undo enabled
and select at most 10,000 lines and 1 MiB.

Optional mappings for Normal and Visual mode use the field at the active
cursor. The Visual selection keeps its direction and covers whole rows.

```vim
nmap <leader>cF <Plug>(simpleedit-sort-field)
nmap <leader>cG <Plug>(simpleedit-sort-field-desc)
xmap <leader>cF <Plug>(simpleedit-sort-field)
xmap <leader>cG <Plug>(simpleedit-sort-field-desc)
```

## Align assignments, fields and comments

Run `:SimpleEditAlign` on a group of assignments. Vim measures the prefix in
display cells, accounting for tabs, wide characters and combining marks.
For example, these two lines

```text
x = 1
项目 = 2
```

become

```text
x    = 1
项目 = 2
```

The default range stops at a blank line, a closed fold, a different indent
or a line without a matching field. Use a range or a Visual selection to
span gaps. Examples for literal delimiters include

```vim
:3,8SimpleEditAlign :
:'<,'>SimpleEditAlign //
:%SimpleEditAlign <Tab>
```

Only the first occurrence on each line counts, including inside a string.
The command pads with spaces immediately before the delimiter. It preserves
indentation, skips rows without a left field and keeps existing whitespace.
One `u` undoes the change. For optional keys in both modes use

```vim
nmap <leader>cE <Plug>(simpleedit-align)
xmap <leader>cE <Plug>(simpleedit-align)
```

The Visual mapping keeps the touched lines selected in the same direction.
See `:help :SimpleEditAlign` for limits.
