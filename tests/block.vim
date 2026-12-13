vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplecomment.vim

&l:commentstring = '// %s'
setline(1, ['code', ' // 中', '// b', '', '// c'])
cursor(3, 1)
normal ygc
assert_equal([' // 中', '// b'], getreg('"', 1, 1))
normal dgc
assert_equal(['code', '', '// c'], getline(1, '$'))
cursor(1, 1)
normal dgc
assert_equal(['code', '', '// c'], getline(1, '$'))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
