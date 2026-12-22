vim9script

set nocompatible nomore encoding=utf-8
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
# Re-sourcing the guarded plugin must leave <SID> command targets callable.
runtime plugin/simplemulti.vim

def Pos(): list<any>
  return mapnew(simplemulti#GetState().items, (_, item) => [item.lnum, item.col, item.length])
enddef

new
setline(1, ['alpha alpha alpha', 'alpha beta'])
assert_equal({}, simplemulti#Summary())
assert_equal({}, simplemulti#SelectionSnapshot())
assert_equal([], simplemulti#SelectionLines())
assert_false(exists('b:simplemulti_state'))
var observed: list<any> = []
def Record()
  add(observed, simplemulti#Summary())
enddef
autocmd User SimpleMultiChanged Record()
cursor(1, 1)
SimpleMultiNext
assert_equal([[1, 1, 5], [1, 7, 5]], Pos())
SimpleMultiSkip
assert_equal([[1, 1, 5], [1, 13, 5]], Pos())
var snapshot = simplemulti#SelectionSnapshot()
snapshot.items[0].col = 99
assert_equal([[1, 1, 5], [1, 13, 5]], Pos())
assert_false(simplemulti#FocusAt(1, 99, snapshot.revision))
assert_true(simplemulti#FocusAt(1, 1, snapshot.revision))
assert_equal(1, simplemulti#Summary().primary)
assert_false(simplemulti#FocusAt(1, 13, snapshot.revision))
assert_true(simplemulti#FocusAt(1, 13, simplemulti#SelectionSnapshot().revision))
assert_equal([1], simplemulti#SelectionLines())
SimpleMultiFocusNext
assert_equal([1, 1], getcurpos()[1 : 2])
SimpleMultiFocusPrev
assert_equal([1, 13], getcurpos()[1 : 2])
SimpleMultiNext
assert_equal([1, 2], simplemulti#SelectionLines())
assert_equal({count: 3, primary: 3, kind: 'word'}, observed[-1])
:2SimpleMultiFocusPrev
assert_equal([1, 1], getcurpos()[1 : 2])
SimpleMultiRemove
assert_equal([1, 13], getcurpos()[1 : 2])
SimpleMultiClear
assert_equal({}, observed[-1])

# A selection seeded in Visual mode is literal, even inside another word,
# under ignorecase, or when the selection contains regex punctuation.
set ignorecase
setline(1, ['A.b a.b', '中a.b文 a.b'])
cursor(1, 5)
setreg('"', 'keep this')
feedkeys("v2l\<Plug>(simplemulti-next)", 'xt')
assert_equal('literal', simplemulti#Summary().kind)
assert_equal([[1, 5, 3], [2, 4, 3]], Pos())
assert_equal('keep this', getreg('"'))
SimpleMultiAll
assert_equal([[1, 5, 3], [2, 4, 3], [2, 11, 3]], Pos())
SimpleMultiReplace !
assert_equal(['A.b !', '中!文 !'], getline(1, 2))
set noignorecase
setline(1, ['中😀区/中😀区', 'other'])
cursor(1, 4)
feedkeys("vh\<Plug>(simplemulti-all)", 'xt')
assert_equal([[1, 1, 7], [1, 12, 7]], Pos())
SimpleMultiClear
set selection=exclusive
cursor(1, 1)
feedkeys("v2l\<Esc>", 'xt')
legacy execute "'<,'>SimpleMultiAll"
assert_equal([[1, 1, 7], [1, 12, 7]], Pos())
set selection=inclusive
SimpleMultiClear
setline(1, 'aaaaaa')
cursor(1, 2)
feedkeys("vl\<Plug>(simplemulti-all)", 'xt')
assert_equal([[1, 2, 2], [1, 4, 2]], Pos(), 'the wrap cannot overlap the anchor')
SimpleMultiReplace x
assert_equal('axxa', getline(1))

# Imported positions are a closed set. An unrelated alpha must never be
# added by a subsequent All or Next, even after the caller edits its list.
setline(1, ['😀alpha alpha', 'alpha Ωβ'])
&l:undolevels = &l:undolevels
cursor(2, 7)
var source = [{lnum: 2, col: 7, length: 4}, {lnum: 1, col: 5, length: 5}]
assert_true(simplemulti#SelectRanges(source))
source[0].col = 1
assert_equal([[1, 5, 5], [2, 7, 4]], Pos())
assert_equal({count: 2, primary: 2, kind: 'ranges'}, observed[-1])
SimpleMultiRemove
SimpleMultiAll
SimpleMultiNext
SimpleMultiSkip
SimpleMultiBelow
assert_equal([[1, 5, 5], [2, 7, 4]], Pos())
var previous = simplemulti#GetState()
for bad in [[], [0], [{}], [{lnum: '1', col: 1, length: 1}],
    [{lnum: 0, col: 5, length: 1}], [{lnum: 3, col: 1, length: 1}],
    [{lnum: 1, col: 5, length: 0}], [{lnum: 1, col: 0, length: 1}],
    [{lnum: 1, col: 2, length: 3}], [{lnum: 1, col: 1, length: 1}],
    [{lnum: 2, col: 9, length: 3}], [{lnum: 1, col: 1, length: 99}],
    [{lnum: 2, col: 2, length: 2}, {lnum: 2, col: 1, length: 3}]]
  assert_false(simplemulti#SelectRanges(bad), string(bad))
  assert_equal(previous, simplemulti#GetState(), string(bad))
endfor
g:simplemulti_max_selections = 1
assert_false(simplemulti#SelectRanges(source))
g:simplemulti_max_selections = 1000
setlocal readonly
assert_false(simplemulti#SelectRanges(source))
setlocal noreadonly
SimpleMultiYank a
assert_equal(['alpha', 'Ωβ'], getreg('a', true, true))
setreg('b', ['one', 'two', 'three'], 'V')
SimpleMultiPaste b
assert_equal(previous, simplemulti#GetState())
setreg('b', ['新', 'ok'], 'V')
SimpleMultiPaste b
assert_equal(['😀新 alpha', 'alpha ok'], getline(1, 2))
assert_equal({}, observed[-1])
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(['😀alpha alpha', 'alpha Ωβ'], getline(1, 2))
assert_equal([], prop_list(1) + prop_list(2))
silent redo
assert_equal(['😀新 alpha', 'alpha ok'], getline(1, 2))
cursor(2, 1)
SimpleMultiNext
SimpleMultiPaste a
assert_equal(['😀新 alpha', 'Ωβ ok'], getline(1, 2), 'paste in buffer order after wrap')
cursor(1, 1)
SimpleMultiBelow
setreg('b', 'X')
SimpleMultiPaste b
assert_equal(['X😀新 alpha', 'XΩβ ok'], getline(1, 2))
cursor(1, 1)
SimpleMultiBelow
setline(2, 'changed')
assert_equal({}, simplemulti#Summary())
assert_equal([], simplemulti#SelectionLines())
SimpleMultiPaste b
assert_equal('changed', getline(2))

# Skipping past a full match page must keep moving through the buffer.
g:simplemulti_max_selections = 2
setline(1, ['go go go go go', 'done'])
cursor(1, 1)
SimpleMultiNext
for target in [7, 10, 13, 4]
  SimpleMultiSkip
  assert_equal([[1, 1, 2], [1, target, 2]], Pos())
endfor
SimpleMultiClear
g:simplemulti_max_selections = 1000

# Externally supplied spans must keep composing marks with their base.
setline(1, ["e\u0301 abc", '中'])
assert_false(simplemulti#SelectRanges([{lnum: 1, col: 1, length: 1}]))
assert_false(simplemulti#SelectRanges([{lnum: 1, col: 2, length: 2}]))
assert_true(simplemulti#SelectRanges([{lnum: 1, col: 1, length: 3},
  {lnum: 1, col: 5, length: 3}, {lnum: 2, col: 1, length: 3}]))
assert_false(simplemulti#Surround("\n", ']'))
assert_true(simplemulti#Surround('[', ']'))
assert_equal(["[e\u0301] [abc]", '[中]'], getline(1, 2))
cursor(1, 1)
SimpleMultiBelow
assert_true(simplemulti#Surround('(', ')'))
assert_equal(["()[e\u0301] [abc]", '()[中]'], getline(1, 2))

# A vertical cursor inside an unselected word must never produce an
# overlapping edit plan after the scan wraps back to that word.
setline(1, ['go go', '  go go'])
cursor(1, 1)
SimpleMultiNext
SimpleMultiBelow
SimpleMultiNext
SimpleMultiNext
assert_equal([[1, 1, 2], [1, 4, 2], [2, 4, 0], [2, 6, 2]], Pos())
SimpleMultiReplace !
assert_equal(['! !', '  g!o !'], getline(1, 2))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
