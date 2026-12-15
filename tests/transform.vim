vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
assert_equal(['swapcase'], getcompletion('SimpleMultiTransform s', 'cmdline'))

setreg('"', 'keep')
@/ = 'original'
var lines = ['αaB 中 ǆlj', 'Äbc', "e\u0301Z 😀"]
setline(1, lines)
&l:undolevels = &l:undolevels
for [choice, wanted] in [
    ['upper', ['ΑAB 中 ǄLJ', 'ÄBC', "E\u0301Z 😀"]],
    ['lower', ['αab 中 ǆlj', 'äbc', "e\u0301z 😀"]],
    ['swapcase', ['ΑAb 中 ǄLJ', 'äBC', "E\u0301z 😀"]]]
  SimpleMultiSearch \S\+
  execute 'SimpleMultiTransform ' .. choice
  assert_equal(wanted, getline(1, '$'), choice)
  assert_equal({}, simplemulti#Summary())
  assert_equal('keep', getreg('"'))
  assert_equal('original', @/)
  silent undo
  doautocmd <nomodeline> TextChanged
  assert_equal(lines, getline(1, '$'))
endfor

# Byte width can change while several ranges on the same line are replaced.
setline(1, 'ſſ ſ abc ſ')
:1SimpleMultiSearch \Cſ
SimpleMultiTransform upper
assert_equal('SS S abc S', getline(1))

:1SimpleMultiSearch \Cabc
var unchanged = simplemulti#SelectionSnapshot()
var tick = b:changedtick
assert_false(simplemulti#Transform('lower'))
assert_false(simplemulti#Transform('bogus'))
setlocal readonly
assert_false(simplemulti#Transform('upper'))
setlocal noreadonly
assert_equal(tick, b:changedtick)
assert_equal(unchanged, simplemulti#SelectionSnapshot())
SimpleMultiClear
cursor(1, 1)
SimpleMultiBelow
assert_false(simplemulti#Transform('upper'))
assert_equal(tick, b:changedtick)
setline(1, 'changed')
assert_false(simplemulti#Transform('upper'))
assert_equal('changed', getline(1))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
