vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simpleedit.vim

setline(1, '中a')
cursor(1, 4)
setreg('"', 'keep')
SimpleEditUnicode alpha
assert_equal('中αa', getline(1))
SimpleEditUnicode \beta
assert_equal('中βαa', getline(1))
assert_equal('keep', getreg('"'))
if $SIMPLEEDIT_TEST_FINDER ==# '1'
  execute 'set runtimepath^=' .. fnameescape(ROOT .. '/../simplefinder')
  runtime plugin/simplefinder.vim
  &l:undolevels = &l:undolevels
  SimpleEditUnicode
  assert_equal('SimpleFinder', bufname())
  feedkeys("alpha\<CR>", 'xt')
  assert_equal('中αβαa', getline(1))
  silent undo
endif
setlocal readonly
SimpleEditUnicode alpha
assert_equal('中βαa', getline(1))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
