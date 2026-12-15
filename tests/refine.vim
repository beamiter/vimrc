vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

assert_false(simplemulti#Lines())
assert_false(simplemulti#Unique())
assert_false(exists('b:simplemulti_state'))
set ignorecase nomagic
var source = ["\t标记  标记   ", 'ignored', '  标记  标记', " 标记 😀e\u0301\t", '标记 abc']
setline(1, source)
&l:undolevels = &l:undolevels
cursor(4, 2)
@/ = 'keep search'
setreg('"', 'keep register')
var tick = b:changedtick
var seq = undotree().seq_cur
var pos = getcurpos()
SimpleMultiSearch 标记
assert_equal(6, simplemulti#Summary().count)
feedkeys("\<Plug>(simplemulti-lines)", 'xt')
assert_equal(['标记  标记', '标记  标记', "标记 😀e\u0301", '标记 abc'], simplemulti#SelectionTexts())
assert_equal([1, 3, 4, 5], simplemulti#SelectionLines())
assert_equal(3, simplemulti#Summary().primary)
feedkeys("\<Plug>(simplemulti-unique)", 'xt')
assert_equal([1, 4, 5], simplemulti#SelectionLines())
assert_equal(2, simplemulti#Summary().primary)
assert_equal([1, 4, 5], mapnew(simplemulti#SelectionSnapshot().items, (_, item) => item.lnum))
assert_equal(pos, getcurpos())
assert_equal(tick, b:changedtick)
assert_equal(seq, undotree().seq_cur)
assert_equal('keep search', @/)
assert_equal('keep register', getreg('"'))
SimpleMultiYank a
assert_equal(['标记  标记', "标记 😀e\u0301", '标记 abc'], getreg('a', true, true))
SimpleMultiAll
SimpleMultiReplace done
assert_equal(["\tdone   ", 'ignored', '  标记  标记', " done\t", 'done'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(source, getline(1, '$'))

# Vertical cursors can identify rows before there is any text to compare.
enew!
setline(1, ['  hello ', '', " \t ", "\tworld"])
cursor(4, 2)
SimpleMultiAbove
SimpleMultiAbove
SimpleMultiAbove
assert_false(simplemulti#Unique())
assert_equal(4, simplemulti#Summary().count)
SimpleMultiLines!
assert_equal(['  hello ', " \t ", "\tworld"], simplemulti#SelectionTexts())
SimpleMultiLines
assert_equal(['hello', 'world'], simplemulti#SelectionTexts())
SimpleMultiAll
assert_equal([1, 4], simplemulti#SelectionLines())
cursor(2, 1)
SimpleMultiClear
SimpleMultiBelow
var empty_rows = simplemulti#SelectionSnapshot()
assert_false(simplemulti#Lines())
assert_equal(empty_rows, simplemulti#SelectionSnapshot())

# Exact comparison is independent of ignorecase. The bang uses Vim's
# tolower(), retaining the first spelling and its original byte position.
enew!
set magic
setline(1, ['Äbc äBC Äbc abc ABC abc', 'abc'])
SimpleMultiSearch \S\+
SimpleMultiUnique
assert_equal(['Äbc', 'äBC', 'abc', 'ABC'], simplemulti#SelectionTexts())
SimpleMultiUnique!
assert_equal(['Äbc', 'abc'], simplemulti#SelectionTexts())
SimpleMultiAll
assert_equal(['Äbc', 'abc'], simplemulti#SelectionTexts())
var distinct = simplemulti#SelectionSnapshot()
SimpleMultiUnique!
assert_equal(distinct, simplemulti#SelectionSnapshot())
setlocal readonly
assert_false(simplemulti#Unique())
assert_false(simplemulti#Lines())
setlocal noreadonly
assert_equal(distinct, simplemulti#SelectionSnapshot())
g:simplemulti_max_selections = 1
assert_false(simplemulti#Unique())
assert_equal(distinct, simplemulti#SelectionSnapshot())
g:simplemulti_max_selections = 1000
setline(1, 'stale')
assert_false(simplemulti#Unique())
assert_false(simplemulti#Lines())
assert_equal({}, simplemulti#SelectionSnapshot())

# Selection order wrapped from the end. Keep the earliest occurrence.
enew!
setline(1, ['token', 'token', 'token'])
cursor(3, 1)
SimpleMultiNext
SimpleMultiUnique
SimpleMultiAll
assert_equal([1], simplemulti#SelectionLines())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
