" Buffer search is entirely local. This suite also runs without the daemon.
set nocompatible encoding=utf-8 hidden nomore noswapfile ignorecase
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplefinder_preview = 0
runtime plugin/simplefinder.vim
try
  let @/ = 'untouched'
  let s:prefix = repeat('汉字', 540)
  call setline(1, [s:prefix .. 'Target[\', 'target[\'])
  let s:buf = bufnr()
  enew
  SimpleFinderGrepBuffers! Target[\
  call assert_match('….*Target', getline(4))
  call feedkeys("\<C-q>", 'xt')
  let s:rows = getqflist()
  call assert_equal(1, len(s:rows))
  call assert_equal([s:buf, 1, strlen(s:prefix) + 1],
        \ [s:rows[0].bufnr, s:rows[0].lnum, s:rows[0].col])
  cclose
  SimpleFinderGrepBuffers Target\ze\[
  call feedkeys("\<C-l>", 'xt')
  lclose
  call assert_equal([1, 2], map(getloclist(0), 'v:val.lnum'))
  call assert_equal('untouched', @/)
  SimpleFinderResume
  call setbufline(s:buf, 1, 'new text')
  call feedkeys("\<C-q>", 'xt')
  call assert_equal('SimpleFinder', bufname())
  call assert_equal(s:rows, getqflist(), 'stale matches cannot replace quickfix')
  call feedkeys("\<Esc>", 'xt')
  call assert_false(simplefinder#core#IsRunning())
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
