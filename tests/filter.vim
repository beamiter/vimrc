vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

setline(1, '中1 中23 abc 中4')
SimpleMultiSearch \S\+
SimpleMultiFilter ^中
assert_equal(['中1', '中23', '中4'], simplemulti#SelectionTexts())
SimpleMultiFilter! 23
SimpleMultiAll
assert_equal(['中1', '中4'], simplemulti#SelectionTexts())
assert_false(simplemulti#Filter('missing'))
assert_false(simplemulti#Filter('\('))
assert_equal(['中1', '中4'], simplemulti#SelectionTexts())
SimpleMultiReplace X
assert_equal('X 中23 abc X', getline(1))

set ignorecase smartcase
setline(1, 'A1 A2 a3 test')
SimpleMultiSearch \S\+
SimpleMultiFilter ^a
assert_equal(['A1', 'A2', 'a3'], simplemulti#SelectionTexts())
SimpleMultiFilter ^A
assert_equal(['A1', 'A2'], simplemulti#SelectionTexts())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
