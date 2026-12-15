vim9script

set nocompatible encoding=utf-8 hidden nomore lines=32 columns=100
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemotion.vim
assert_equal([], simplemotion#ResultTargets(true))
assert_equal([], simplemotion#ResultTargets(false))
const SOURCE = win_getid()
const FIRST = bufnr()
const UNLOADED = bufadd(tempname())
setline(1, ['first', 'fold', 'hidden', '中x', "\tsecond"])
setlocal foldmethod=manual tabstop=8
:2,3fold
cursor(1, 1)
var rows = [
  {bufnr: FIRST, lnum: 2, col: 1}, {bufnr: FIRST, lnum: 3, col: 1},
  {bufnr: UNLOADED, lnum: 1}, {valid: 0, text: 'compiler output'},
  {bufnr: FIRST, lnum: 1, col: 99, vcol: 1},
  {bufnr: FIRST, lnum: 4, col: 2}, {bufnr: FIRST, lnum: 4, col: 99},
  {bufnr: FIRST, lnum: 4, col: 4}, {bufnr: FIRST, lnum: 4, col: 4},
  {bufnr: FIRST, lnum: 5, col: 9, vcol: 1}, {bufnr: FIRST, lnum: 5},
]
setqflist([], ' ', {items: rows})
const BEFORE = getqflist({id: 0, idx: 0, changedtick: 0})
redraw!
assert_equal([[4, 4], [5, 2]], mapnew(simplemotion#ResultTargets(false), (_, t) => [t.lnum, t.col]))
feedkeys('s', 'nt')
SimpleMotionQuickfix
assert_equal([5, 2], getcurpos()[1 : 2])
assert_equal(BEFORE, getqflist({id: 0, idx: 0, changedtick: 0}))
assert_false(bufloaded(UNLOADED))
assert_equal([], popup_list())
# Multiple columns and repeated diagnostics share one copy of each visible
# line. Virtual and byte columns that coincide still get a single label.
var repeated = repeat([{bufnr: FIRST, lnum: 5, col: 9, vcol: 1}], 5000)
add(repeated, {bufnr: FIRST, lnum: 5, col: 2})
add(repeated, {bufnr: FIRST, lnum: 5, col: 3})
add(repeated, {bufnr: FIRST, lnum: 5, col: 99})
setloclist(0, [], ' ', {items: repeated})
const READS = simplemotion#Counters().result_line_reads
assert_equal([2, 3], mapnew(simplemotion#ResultTargets(true), (_, t) => t.col))
assert_equal(1, simplemotion#Counters().result_line_reads - READS)
g:simplemotion_max_targets = 1
redraw!
assert_equal(1, len(simplemotion#ResultTargets(false)))
vnew
const SECOND = bufnr()
setline(1, ['first', '    second'])
setloclist(0, [], ' ', {items: [{bufnr: SECOND, lnum: 1}]})
setloclist(SOURCE, [], ' ', {items: [{bufnr: SECOND, lnum: 2}]})
win_gotoid(SOURCE)
redraw!
SimpleMotionLocations
assert_equal(SECOND, bufnr())
assert_equal([2, 5], getcurpos()[1 : 2])
assert_equal(1, getloclist(0)[0].lnum)
assert_equal(2, getloclist(SOURCE)[0].lnum)
assert_equal(BEFORE, getqflist({id: 0, idx: 0, changedtick: 0}))
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
