" Exiting Finder shouldn't rebalance the source tab's custom split widths.
set nocompatible nomore noswapfile equalalways
let s:repo = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:repo)
let g:simplefinder_preview = 0
runtime plugin/simplefinder.vim

function! s:Layout() abort
  return [winlayout(), winrestcmd(), win_getid(), bufnr()]
endfunction

function! s:RoundTrip() abort
  let l:initial = s:Layout()
  SimpleFinderWindows
  call feedkeys("\<S-Left>\<S-Left>\<Esc>", 'xt')
  call assert_equal(l:initial, s:Layout())
  SimpleFinderBuffers
  SimpleFinderWindows
  call feedkeys("\<C-c>", 'xt')
  call assert_equal(l:initial, s:Layout())
endfunction

try
  vsplit
  vertical resize 27
  call s:RoundTrip()
  let g:simplefinder_position = 'left'
  call s:RoundTrip()

  " Manual changes invalidate the saved dimensions. Vim applies its own
  " normal close policy when closing the newly resized panel.
  let s:initial = s:Layout()
  SimpleFinderWindows
  vertical resize 24
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(s:initial[0], winlayout())
  call assert_notequal(s:initial[1], winrestcmd())

  " A mixture of horizontal and vertical splits must also survive.
  split
  resize 9
  vsplit
  vertical resize 8
  call s:RoundTrip()
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
