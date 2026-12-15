vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
g:simpleline_auto_enable = 0
g:simpleline_git_enabled = 0
runtime plugin/simpleline.vim

setlocal filetype=simpletree
&l:statusline = 'tree'
SimpleLine
assert_equal('tree', &l:statusline)
for i in range(10)
  new
  assert_match('simpleline#Active', &l:statusline)
  assert_equal(1, simpleline#CacheStats().saved_windows)
  close
  assert_equal(0, simpleline#CacheStats().saved_windows)
endfor
assert_equal('tree', &l:statusline)
g:simpleline_preserve_filetypes = []
simpleline#ActivateWindow()
assert_match('simpleline#Active', &l:statusline)
SimpleLineDisable
assert_equal('tree', &l:statusline)
assert_false(exists('#SimpleLineAutoUpdate#WinClosed'))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
