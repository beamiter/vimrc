vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
execute 'set runtimepath^=' .. fnameescape(ROOT .. '/../simplemulti')
runtime plugin/simpleedit.vim
runtime plugin/simplemulti.vim

var original = ['first', '  中 go go', 'go one', 'gap', 'go 😀', 'tail', 'last']
setline(1, original)
&l:undolevels = &l:undolevels
setreg('"', 'safe')
@/ = 'unchanged'

# No implicit edit of the current line if the selection is missing,
# stale or read-only, or if an explicit range disagrees with the bang.
var tick = b:changedtick
SimpleEditDuplicateDown!
cursor(2, 10)
SimpleMultiSearch go
:3,4SimpleEditMoveUp!
setlocal readonly
SimpleEditDuplicateUp!
setlocal noreadonly
SimpleEditMoveUp! 0
assert_equal(tick, b:changedtick)
assert_equal(4, simplemulti#Summary().count)
assert_equal(2, simplemulti#Summary().primary)

# Moving farther than the intervening gap must leave it intact. Reaching
# either edge clamps the whole move, then becomes a no-op.
SimpleEditMoveDown! 20
assert_equal(['first', 'gap', 'tail', '  中 go go', 'go one', 'last', 'go 😀'], getline(1, '$'))
assert_equal([4, 5, 7], simplemulti#SelectionLines())
assert_equal([4, 10], getcurpos()[1 : 2])
assert_equal(2, simplemulti#Summary().primary)
assert_equal(repeat(['go'], 4), simplemulti#SelectionTexts())
assert_false(simplemulti#CanUndoSelection())
tick = b:changedtick
SimpleEditMoveDown!
assert_equal(tick, b:changedtick)
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(original, getline(1, '$'))
assert_equal({}, simplemulti#Summary())
assert_equal([], prop_list(2) + prop_list(3) + prop_list(5))

SimpleMultiSearch go
feedkeys("8\<Plug>(simpleedit-move-selections-up)", 'xt')
assert_equal(['  中 go go', 'go one', 'first', 'go 😀', 'gap', 'tail', 'last'], getline(1, '$'))
assert_equal([1, 2, 4], simplemulti#SelectionLines())
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(original, getline(1, '$'))

# Each contiguous run is copied as a block once. The next edit acts only
# on the copies, even if SelectAll is used before that edit.
var duplicated = ['first', '  中 go go', 'go one', '  中 go go', 'go one',
  'gap', 'go 😀', 'go 😀', 'tail', 'last']
for choice in ['Up', 'Down']
  cursor(2, 10)
  SimpleMultiSearch go
  execute 'SimpleEditDuplicate' .. choice .. '!'
  assert_equal(duplicated, getline(1, '$'))
  var rows = choice ==# 'Up' ? [2, 3, 7] : [4, 5, 8]
  assert_equal(rows, simplemulti#SelectionLines())
  assert_equal([rows[0], 10], getcurpos()[1 : 2])
  SimpleMultiAll
  assert_equal(rows, simplemulti#SelectionLines())
  assert_equal(repeat(['go'], 4), simplemulti#SelectionTexts())
  &l:undolevels = &l:undolevels
  SimpleMultiReplace x
  var edited = copy(duplicated)
  for row in rows
    edited[row - 1] = substitute(edited[row - 1], 'go', 'x', 'g')
  endfor
  assert_equal(edited, getline(1, '$'))
  silent undo
  doautocmd <nomodeline> TextChanged
  assert_equal(duplicated, getline(1, '$'))
  silent undo
  doautocmd <nomodeline> TextChanged
  assert_equal(original, getline(1, '$'))
endfor

# Keep zero-length insertion points through a duplicate and further move.
enew!
setline(1, ['abcd', '', 'tail', 'end'])
cursor(1, 3)
SimpleMultiBelow
SimpleEditDuplicateDown!
assert_equal([3, 4], simplemulti#SelectionLines())
assert_equal('vertical', simplemulti#Summary().kind)
SimpleEditMoveDown!
assert_equal([4, 5], simplemulti#SelectionLines())
SimpleMultiInsert X
assert_equal(['abcd', '', 'tail', 'abXcd', 'X', 'end'], getline(1, '$'))
assert_equal('safe', getreg('"'))
assert_equal('unchanged', @/)
cursor(1, 1)
SimpleMultiAll
setline(1, 'edited')
tick = b:changedtick
SimpleEditDuplicateDown!
assert_equal(tick, b:changedtick)

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
