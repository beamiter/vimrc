vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
execute 'set runtimepath^=' .. fnameescape(ROOT .. '/../simplemulti')
runtime plugin/simpleedit.vim
runtime plugin/simplemulti.vim

var source = ['中 -> 😀 ->', '  a -> b']
setline(1, source)
&l:undolevels = &l:undolevels
setreg('"', 'keep')
cursor(1, 5)
SimpleEditUnicode! alpha
assert_equal(source, getline(1, '$'))
:SimpleMultiSearch ->
setlocal readonly
SimpleEditUnicode! rightarrow
assert_equal(source, getline(1, '$'))
assert_equal(3, simplemulti#Summary().count)
setlocal noreadonly
SimpleEditUnicode! rightarrow
assert_equal(['中 → 😀 →', '  a → b'], getline(1, '$'))
assert_equal({}, simplemulti#Summary())
assert_equal('keep', getreg('"'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(source, getline(1, '$'))

:SimpleMultiSearch ->
SimpleEditUnicode! U+0041 U+D800
assert_equal(source, getline(1, '$'))
assert_equal(3, simplemulti#Summary().count)
SimpleEditUnicode! U+2192
assert_equal(['中 → 😀 →', '  a → b'], getline(1, '$'))
assert_equal({}, simplemulti#Summary())
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(source, getline(1, '$'))

cursor(1, 1)
SimpleMultiBelow
SimpleEditUnicode! \beta
assert_equal(['β中 -> 😀 ->', 'β  a -> b'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(source, getline(1, '$'))

if $SIMPLEEDIT_TEST_FINDER ==# '1'
  execute 'set runtimepath^=' .. fnameescape(ROOT .. '/../simplefinder')
  runtime plugin/simplefinder.vim
  var origin = win_getid()
  :SimpleMultiSearch ->
  SimpleEditUnicode!
  assert_equal('SimpleFinder', bufname())
  # Recreate an identical set in the source without changing its cursor.
  win_execute(origin, ['SimpleMultiClear', ':SimpleMultiSearch ->'])
  feedkeys("alpha\<CR>", 'xt')
  assert_equal(source, getline(1, '$'))
  assert_equal(3, simplemulti#Summary().count)
  SimpleEditUnicode!
  feedkeys("alpha\<CR>", 'xt')
  assert_equal(['中 α 😀 α', '  a α b'], getline(1, '$'))
  silent undo
  assert_equal(source, getline(1, '$'))
endif
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
