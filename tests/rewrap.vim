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

# Changing a pair to itself must preserve undo history and the cursor.
setline(1, '前(中😀)后')
cursor(1, 4)
var tick = b:changedtick
SimplePairsChange ) ()
assert_equal(tick, b:changedtick)
assert_equal(4, col('.'))
&l:undolevels = &l:undolevels
SimplePairsChange ) 「
assert_equal('前「中😀」后', getline(1))
assert_equal(4, col('.'))
cursor(1, 14)
SimplePairsChange 」 []
assert_equal('前[中😀]后', getline(1))
assert_equal(12, col('.'))
&l:undolevels = &l:undolevels
SimplePairsUnwrap ]
assert_equal('前中😀后', getline(1))
assert_equal(7, col('.'))
silent undo
assert_equal('前[中😀]后', getline(1))

set nomagic
setline(1, "a【e\u0301】tail")
cursor(1, 8)
SimplePairsUnwrap 】
assert_equal("ae\u0301tail", getline(1))
assert_equal(2, col('.'))
setline(1, '【前\】后】')
cursor(1, 11)
SimplePairsChange 】 )
assert_equal('(前\】后)', getline(1))
set magic

# Many repeated brackets on a long line must not rescan its prefix.
var prefix = repeat('中', 50000) .. repeat('()', 5000)
setline(1, prefix .. '(a)')
cursor(1, strlen(prefix) + 2)
SimplePairsChange ( ]
assert_equal(prefix .. '[a]', getline(1))
assert_equal(strlen(prefix) + 2, col('.'))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
