vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplepairs.vim

setline(1, 'a(b(中文)c)')
cursor(1, 5)
SimplePairsChange (
assert_equal('a(b(中文)c)', getline(1))
SimplePairsChange ( 【
assert_equal('a(b【中文】c)', getline(1))
SimplePairsUnwrap 】
assert_equal('a(b中文c)', getline(1))
assert_equal(4, col('.'))
setline(1, 'a "one\"two" b')
cursor(1, 9)
SimplePairsUnwrap "
assert_equal('a one\"two b', getline(1))
setline(1, '[still here')
SimplePairsUnwrap [
assert_equal('[still here', getline(1))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
