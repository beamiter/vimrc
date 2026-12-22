vim9script

set nocompatible nomore hidden encoding=utf-8
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

def Positions(): list<list<number>>
  return mapnew(simplemulti#GetState().items, (_, item) => [item.lnum, item.col, item.length])
enddef

# A counted gesture emits only one revision and one notification. No-op
# next, skip and select-all gestures must not swallow an undo step.
var notifications = 0
def Observe()
  notifications += 1
enddef
autocmd User SimpleMultiChanged Observe()
setreg('"', 'safe')
@/ = 'unchanged'
var source = ['one one one', 'two', 'one', 'one']
setline(1, source)
&l:undolevels = &l:undolevels
var seq = undotree().seq_cur
var tick = b:changedtick
assert_false(simplemulti#CanUndoSelection())
cursor(1, 2)
feedkeys("3\<Plug>(simplemulti-next)", 'xt')
assert_equal([[1, 1, 3], [1, 5, 3], [1, 9, 3], [3, 1, 3]], Positions())
assert_equal(1, notifications)
var selected = simplemulti#SelectionSnapshot()
SimpleMultiSkip
assert_equal([4, 1], getcurpos()[1 : 2])
SimpleMultiUndo
assert_equal([3, 1], getcurpos()[1 : 2])
assert_equal(selected.items, simplemulti#SelectionSnapshot().items)
assert_false(simplemulti#FocusAt(1, 1, selected.revision))
SimpleMultiAll
SimpleMultiAll
SimpleMultiNext
SimpleMultiSkip
SimpleMultiUndo
assert_equal(selected.items, simplemulti#SelectionSnapshot().items)
feedkeys("\<Plug>(simplemulti-undo)", 'xt')
assert_equal({}, simplemulti#Summary())
assert_equal([1, 2], getcurpos()[1 : 2])
assert_equal([], prop_list(1) + prop_list(3) + prop_list(4))
assert_false(simplemulti#UndoSelection())
g:simplemulti_max_selections = 3
cursor(4, 1)
feedkeys("99\<Plug>(simplemulti-next)", 'xt')
assert_equal([[4, 1, 3], [1, 1, 3], [1, 5, 3]], Positions())
SimpleMultiUndo
assert_false(simplemulti#CanUndoSelection())
g:simplemulti_max_selections = 1000
cursor(1, 2)
assert_equal(seq, undotree().seq_cur)
assert_equal(tick, b:changedtick)
assert_equal('safe', getreg('"'))
assert_equal('unchanged', @/)

# Undo restores the reviewed set, including the provider behind SelectAll
# and the current primary, even after a clear or the last removal.
SimpleMultiSearch \k\+
SimpleMultiFilter ^two
SimpleMultiRemove
assert_equal({}, simplemulti#Summary())
SimpleMultiUndo
assert_equal(['two'], simplemulti#SelectionTexts())
SimpleMultiAll
SimpleMultiUndo
assert_equal(6, simplemulti#Summary().count)
SimpleMultiFocusNext
var primary = simplemulti#Summary().primary
SimpleMultiRemove
SimpleMultiClear
SimpleMultiUndo
assert_equal(5, simplemulti#Summary().count)
SimpleMultiUndo
assert_equal(primary, simplemulti#Summary().primary)
SimpleMultiRemove
SimpleMultiAll
assert_equal(6, simplemulti#Summary().count)

# Changing buffers keeps independent stacks. Editing text invalidates
# history even before TextChanged fires and even after a native undo.
var original = bufnr()
enew!
assert_false(simplemulti#CanUndoSelection())
assert_true(simplemulti#CanUndoSelection(original))
setline(1, ['中ab', '', "\tfoo", 'abcdef', '中a'])
cursor(3, 2)
feedkeys("2\<Plug>(simplemulti-above)", 'xt')
assert_equal([[3, 2, 0], [2, 1, 0], [1, 6, 0]], Positions())
:2SimpleMultiBelow
assert_equal([1, 2, 3, 4, 5], simplemulti#SelectionLines())
SimpleMultiUndo
assert_equal([1, 2, 3], simplemulti#SelectionLines())
SimpleMultiUndo
assert_false(simplemulti#CanUndoSelection())
execute 'buffer! ' .. original
SimpleMultiUndo
assert_equal(5, simplemulti#Summary().count)
SimpleMultiReplace changed
assert_false(simplemulti#CanUndoSelection())
silent undo
assert_false(simplemulti#UndoSelection())
assert_equal(source, getline(1, '$'))
doautocmd <nomodeline> TextChanged
assert_equal([], prop_list(1) + prop_list(2) + prop_list(3) + prop_list(4))
SimpleMultiAll
SimpleMultiClear
setline(1, 'edited')
assert_false(simplemulti#UndoSelection())

# An invalid provider must not reattach ranges to different text.
:2SimpleMultiSearch two
def BadMove(rows: list<number>): list<number>
  setline(rows[0], 'wrong')
  return rows
enddef
assert_false(simplemulti#EditLines(BadMove))
assert_equal({}, simplemulti#Summary())
assert_false(simplemulti#CanUndoSelection())

enew!
setline(1, 'one one')
for i in range(20)
  SimpleMultiAll
  SimpleMultiClear
endfor
for i in range(32)
  assert_true(simplemulti#UndoSelection())
endfor
assert_false(simplemulti#CanUndoSelection())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
