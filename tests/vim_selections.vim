vim9script

set nocompatible encoding=utf-8 hidden nomore
set lines=36 columns=120
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
const MULTI = empty($SIMPLEMULTI_ROOT) ? ROOT .. '/../simplemulti' : $SIMPLEMULTI_ROOT
execute 'set runtimepath^=' .. fnameescape(MULTI)
g:simplemulti_default_mappings = 0
g:simplemotion_keys = 'asdf'
runtime plugin/simplemulti.vim
runtime plugin/simplemotion.vim
def Positions(): list<any>
  return mapnew(simplemotion#SelectionTargets(), (_, item) => [item.lnum, item.col])
enddef

enew
setlocal foldmethod=manual
var doc = ['a 中 a', 'a', 'a', 'xx a', 'a']
setline(1, doc)
cursor(1, 1)
SimpleMultiAll
assert_equal(6, simplemulti#Summary().count)
:2,3fold
redraw!
assert_equal([[1, 1], [1, 7], [4, 4], [5, 1]], Positions(), 'skip closed folds')
var tick = b:changedtick
feedkeys('d', 'nt')
SimpleMotionSelections
assert_equal([4, 4], getcurpos()[1 : 2])
assert_equal(5, simplemulti#Summary().primary)
assert_equal(tick, b:changedtick)
assert_equal([], popup_list())
feedkeys("\<Esc>", 'nt')
SimpleMotionSelections
assert_equal(5, simplemulti#Summary().primary, 'Esc')
SimpleMultiRemove
# Ex mode can scroll the newly focused line to the top of the window.
cursor(1, 1)
winrestview({topline: 1})
redraw!
assert_equal([[1, 1], [1, 7], [5, 1]], Positions())
assert_equal(doc, getline(1, '$'))
g:simplemotion_max_targets = 0
assert_equal([], Positions())
g:simplemotion_max_targets = 1
assert_equal([[1, 1]], Positions())
g:simplemotion_max_targets = 500
var left = win_getid()
vnew
setlocal buftype=acwrite
setline(1, ['xx', 'a', 'a'])
cursor(2, 1)
SimpleMultiAll
redraw!
var targets = simplemotion#SelectionTargets()
assert_equal(5, len(targets))
var index = indexof(targets, (_, t) => t.winid == left && t.lnum == 1 && t.col == 7)
assert_true(index >= 0)
feedkeys(simplemotion#LabelCodes(len(targets))[index], 'nt')
SimpleMotionSelections
assert_equal(left, win_getid())
assert_equal([1, 7], getcurpos()[1 : 2])
assert_equal(2, simplemulti#Summary().primary)
only!
SimpleMultiClear
assert_equal([], Positions())
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
