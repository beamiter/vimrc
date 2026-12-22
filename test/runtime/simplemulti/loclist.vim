vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

const SOURCE = win_getid()
const TEXT = ['a 中ab é', 'word', '😀 é']
setline(1, TEXT)
cursor(1, 3)
const POS = getcurpos()
const BUF = bufnr()
const TICK = b:changedtick
const INFO = {id: 0, changedtick: 0, items: 0, idx: 0}
setqflist([], ' ', {title: 'global', items: [{text: 'keep'}]})
const QF = getqflist(INFO)
assert_false(simplemulti#FromLoclist())
setloclist(0, [], ' ', {items: [{bufnr: BUF, lnum: 1}], title: 'first'})
setloclist(0, [], ' ', {items: [{bufnr: BUF, lnum: 2}], title: 'second'})
silent lolder
assert_false(simplemulti#Loclist())
assert_equal(1, getloclist(0, {nr: 0}).nr)
@/ = 'untouched'
setreg('"', 'keep')
g:events = 0
autocmd User SimpleResultsChanged g:events += 1
autocmd User SimpleResultsChanged ++once throw 'broken redraw'
SimpleMultiSearch \S\+
const INITIAL = simplemulti#SelectionSnapshot()
feedkeys("\<Plug>(simplemulti-loclist)", 'xt')
var rows = getloclist(0)
assert_equal(1, g:events)
assert_equal(3, getloclist(0, {nr: 0}).nr)
assert_equal('second', getloclist(0, {nr: 2, title: 0}).title)
assert_equal(2, getloclist(0, {idx: 0}).idx)
assert_equal({simplemulti: true, winid: SOURCE, bufnr: BUF, changedtick: TICK},
  getloclist(0, {context: 0}).context)
assert_equal(['a', '中ab', 'é', 'word', '😀', "e\u0301"], mapnew(rows, (_, row) => row.text))
assert_equal([3, 8], [rows[1].col, rows[1].end_col])
assert_equal([1, 5], [rows[4].col, rows[4].end_col])
assert_equal(INITIAL, simplemulti#SelectionSnapshot())
assert_equal(SOURCE, win_getid())
assert_equal(POS, getcurpos())
assert_equal(QF, getqflist(INFO))
assert_equal(TICK, b:changedtick)
assert_equal('untouched', @/)
assert_equal('keep', getreg('"'))

# A list filter or picker can change order, title, context and the active
# entry. Restore the selected entry as primary without moving the cursor.
SimpleMultiClear
setloclist(0, [], ' ', {items: [rows[5], rows[2], rows[4]], idx: 3, context: {other: true}})
const SUBSET = getloclist(0, INFO)
feedkeys("\<Plug>(simplemulti-from-loclist)", 'xt')
assert_equal(['é', '😀', "e\u0301"], simplemulti#SelectionTexts())
assert_equal(2, simplemulti#Summary().primary)
assert_equal(SUBSET, getloclist(0, INFO))
assert_equal(POS, getcurpos())
assert_equal(1, g:events)
SimpleMultiAll
assert_equal(['é', '😀', "e\u0301"], simplemulti#SelectionTexts())

# Fail closed for a transferred list, a different document, wrong metadata,
# or a partial invalid set. Preserve the currently reviewed selections.
const BEFORE = simplemulti#SelectionSnapshot()
split
setloclist(0, [], ' ', {items: rows})
assert_false(simplemulti#FromLoclist())
close
enew!
setline(1, TEXT)
assert_false(simplemulti#FromLoclist())
execute 'buffer ' .. BUF
assert_equal(BEFORE, simplemulti#SelectionSnapshot())
setlocal readonly
assert_false(simplemulti#FromLoclist())
setlocal noreadonly
g:simplemulti_max_selections = 2
assert_false(simplemulti#FromLoclist())
g:simplemulti_max_selections = 1000
for patch in [{user_data: 0}, {user_data: []}, {user_data: {}}, {valid: 0}, {vcol: 1},
    {text: 'wrong'}, {col: 4}, {lnum: 2}, {end_lnum: 3}, {end_col: 9}, {pattern: 'a'},
    {user_data: extendnew(rows[1].user_data, {changedtick: 0})},
    {user_data: extendnew(rows[1].user_data, {col: []})},
    {user_data: extendnew(rows[1].user_data, {revision: '1'})}]
  setloclist(0, [], ' ', {items: [rows[0], extendnew(rows[1], patch)]})
  assert_false(simplemulti#FromLoclist(), string(patch))
  assert_equal(BEFORE, simplemulti#SelectionSnapshot())
endfor
setloclist(0, [], ' ', {items: [rows[0], rows[0]]})
assert_false(simplemulti#FromLoclist())
assert_equal(BEFORE, simplemulti#SelectionSnapshot())
SimpleMultiLoclist
var more = getloclist(0)
setloclist(0, [], ' ', {items: [rows[0], more[1]]})
assert_false(simplemulti#FromLoclist())
assert_equal(BEFORE, simplemulti#SelectionSnapshot())
SimpleMultiClear
SimpleMultiBelow
const PRIOR = getloclist(0, INFO)
assert_false(simplemulti#Loclist())
assert_equal(PRIOR, getloclist(0, INFO))

# Even a same-text rewrite changes the snapshot version.
setloclist(0, [], ' ', {items: rows})
setline(2, 'word')
SimpleMultiSearch ab
var after = simplemulti#SelectionSnapshot()
assert_false(simplemulti#FromLoclist())
assert_equal(after, simplemulti#SelectionSnapshot())
assert_equal(TEXT, getline(1, '$'))
assert_equal(QF, getqflist(INFO))

# A wrapped match appears first in file order. Keep it primary when
# publishing and restoring from another position in the source window.
enew!
setline(1, ['token x', 'gap', 'token y'])
cursor(3, 1)
SimpleMultiNext
SimpleMultiLoclist
assert_equal([1, 3], mapnew(getloclist(0), (_, item) => item.lnum))
assert_equal(1, getloclist(0, {idx: 0}).idx)
SimpleMultiClear
cursor(3, 1)
SimpleMultiFromLoclist
assert_equal(1, simplemulti#Summary().primary)
assert_equal(3, line('.'))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
