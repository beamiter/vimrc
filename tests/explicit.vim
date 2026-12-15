vim9script

set nocompatible encoding=utf-8 hidden nomore nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplecomment.vim

&l:commentstring = '// %s'
var source = ["\t中 = 1", '  // existing', ' ', '', ' x', '// // nested']
setline(1, source)
cursor(2, 5)
var pos = getcurpos()
setreg('"', 'untouched')
&l:undolevels = &l:undolevels
:1,5SimpleCommentAdd
assert_equal(["\t// 中 = 1", '  // existing', ' ', '', ' // x', '// // nested'], getline(1, '$'))
assert_equal(pos[1 : 2], getcurpos()[1 : 2])
assert_equal('untouched', getreg('"'))
var tick = b:changedtick
:%SimpleCommentAdd
assert_equal(tick, b:changedtick)
silent undo
assert_equal(source, getline(1, '$'))
:%SimpleCommentRemove
assert_equal(["\t中 = 1", '  existing', ' ', '', ' x', 'nested'], getline(1, '$'))
tick = b:changedtick
:%SimpleCommentRemove
assert_equal(tick, b:changedtick)

&l:commentstring = '/*%s*/'
setline(1, ['keep', '  /* first */', '  second', '  /* incomplete', '  almost */'])
cursor(3, 1)
SimpleCommentAdd
assert_equal(['keep', '  /* first */', '  /* second */'], getline(1, 3))
SimpleCommentRemove
assert_equal('  second', getline(3))
:2,5SimpleCommentRemove
assert_equal(['  first', '  second', '  /* incomplete', '  almost */'], getline(2, 5))
cursor(2, 1)
feedkeys("Vj\<Plug>(simplecomment-add)", 'xt')
assert_equal(['  /* first */', '  /* second */'], getline(2, 3))
cursor(3, 1)
feedkeys("Vk\<Plug>(simplecomment-remove)", 'xt')
assert_equal(['  first', '  second'], getline(2, 3))

tick = b:changedtick
SimpleCommentAdd!
setlocal readonly
:%SimpleCommentAdd
setlocal noreadonly
assert_equal(tick, b:changedtick)

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
