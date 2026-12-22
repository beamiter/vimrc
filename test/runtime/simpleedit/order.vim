set nocompatible encoding=utf-8 hidden nomore nomagic ignorecase
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
runtime plugin/simpleedit.vim
call setreg('"', 'kept')
call setreg('0', 'yanked')
call setreg('a', 'named')
let @/ = 'do not touch'
let s:regs = [getreg('"'), getreg('0'), getreg('a'), @/]

function! s:Start(rows, num, col) abort
  enew!
  call setline(1, a:rows)
  let &l:undolevels = &l:undolevels
  call cursor(a:num, a:col)
endfunction

try
  " The cursor follows its original occurrence. Leading spaces and tabs
  " compare literally, regardless of the tab width.
  set tabstop=2
  let s:original = ['head', '  项10', '  项2', '  项02', '  项1', "\ttail", '  项0']
  call s:Start(s:original, 2, 6)
  SimpleEditSort
  call assert_equal(['head', '  项1', '  项2', '  项02', '  项10', "\ttail", '  项0'], getline(1, '$'))
  call assert_equal([5, 6], getcurpos()[1 : 2])
  let s:tick = b:changedtick
  SimpleEditSort
  call assert_equal(s:tick, b:changedtick)
  undo
  call assert_equal(s:original, getline(1, '$'))

  " Natural order without integer overflow. Even reversed, ties involving
  " case and leading zeros preserve their original order.
  let s:huge = 'v10.' .. repeat('9', 80)
  let s:bigger = 'v10.1' .. repeat('0', 80)
  let s:numbers = ['v10.9', 'v1.000', 'V1.00', 'v1.00', s:bigger, 'v10.12', s:huge, 'v2.00']
  call s:Start(s:numbers, 2, 4)
  %SimpleEditSort! i
  call assert_equal([s:bigger, s:huge, 'v10.12', 'v10.9', 'v2.00', 'v1.000', 'V1.00', 'v1.00'], getline(1, '$'))
  call assert_equal([6, 4], getcurpos()[1 : 2])
  undo
  call assert_equal(s:numbers, getline(1, '$'))

  " An explicit range includes complete rows and never changes neighbors.
  let s:duplicates = ['before', 'β', 'a', 'β', 'A', 'a', 'a ', 'β', 'after']
  call s:Start(s:duplicates, 8, 1)
  2,8SimpleEditUnique
  call assert_equal(['before', 'β', 'a', 'A', 'a ', 'after'], getline(1, '$'))
  call assert_equal([2, 1], getcurpos()[1 : 2])
  undo
  call assert_equal(s:duplicates, getline(1, '$'))
  call cursor(9, 2)
  2,8SimpleEditUnique i
  call assert_equal(['before', 'β', 'a', 'a ', 'after'], getline(1, '$'))
  call assert_equal([5, 2], getcurpos()[1 : 2])
  undo
  call assert_equal(s:duplicates, getline(1, '$'))

  " Deleting a trailing duplicate must not join the preceding change.
  call s:Start(['B', 'A', 'A'], 1, 1)
  SimpleEditUnique
  call assert_equal(['B', 'A'], getline(1, '$'))
  undo
  call assert_equal(['B', 'A', 'A'], getline(1, '$'))

  call s:Start(['v3', 'v2', '', 'v1', '  ', 'v5', 'v6'], 1, 1)
  call feedkeys("\<Plug>(simpleedit-sort)", 'xt')
  call assert_equal(['v2', 'v3', '', 'v1', '  ', 'v5', 'v6'], getline(1, '$'))
  let s:tick = b:changedtick
  call cursor(3, 1)
  SimpleEditSort!
  call cursor(5, 1)
  SimpleEditUnique
  2SimpleEditSort!
  :%SimpleEditSort bad
  setlocal readonly
  %SimpleEditSort
  setlocal noreadonly nomodifiable
  %SimpleEditSort!
  setlocal modifiable
  call assert_equal(s:tick, b:changedtick)

  " Keep an inferred range out of a following nested block.
  call s:Start(['z = 1', 'y = 2', 'def f():', '    pass'], 1, 1)
  SimpleEditSort
  call assert_equal(['y = 2', 'z = 1', 'def f():', '    pass'], getline(1, '$'))
  let s:tick = b:changedtick
  call cursor(3, 1)
  SimpleEditSort!
  call assert_equal(s:tick, b:changedtick)

  " A deleted duplicate must not replace an unchanged marked tail.
  call s:Start(['x', 'y', 'x', 'z'], 4, 1)
  normal! ma
  call prop_type_add('SimpleEditKeep', {})
  call prop_add(4, 1, {'type': 'SimpleEditKeep', 'length': 1})
  SimpleEditUnique
  call assert_equal(['x', 'y', 'z'], getline(1, '$'))
  call assert_equal(3, line("'a"))
  call assert_equal(1, len(prop_list(3, {'types': ['SimpleEditKeep']})))
  call prop_type_delete('SimpleEditKeep')

  " No hidden edits to folded lines.
  call s:Start(['x2', 'x1', 'x4', 'x3', 'x0'], 1, 1)
  setlocal foldmethod=manual foldenable
  3,4fold
  call cursor(1, 1)
  SimpleEditSort
  call assert_equal(['x1', 'x2', 'x4', 'x3', 'x0'], getline(1, '$'))
  let s:tick = b:changedtick
  %SimpleEditSort
  call assert_equal(s:tick, b:changedtick)
  call assert_equal(3, foldclosed(4))

  " Reversed Visual selections keep their direction, including after
  " removing duplicates. A second action reuses the reduced range.
  xnoremap <F6> <Cmd>let g:region = [mode(), line('v'), line('.')]<CR>
  call s:Start(['z', 'a10', 'a2', 'a1', 'a2', 'a0'], 5, 2)
  call feedkeys("V3k\<Plug>(simpleedit-unique)\<F6>\<Esc>", 'xt')
  call assert_equal(['V', 4, 2], g:region)
  call assert_equal(['z', 'a10', 'a2', 'a1', 'a0'], getline(1, '$'))
  call feedkeys("gv\<Plug>(simpleedit-sort)\<F6>\<Esc>", 'xt')
  call assert_equal(['V', 4, 2], g:region)
  call assert_equal(['z', 'a1', 'a2', 'a10', 'a0'], getline(1, '$'))
  call cursor(2, 1)
  call feedkeys("v2j\<Plug>(simpleedit-sort-desc)\<F6>\<Esc>", 'xt')
  call assert_equal(['V', 2, 4], g:region)
  call assert_equal(['z', 'a10', 'a2', 'a1', 'a0'], getline(1, '$'))

  call assert_equal(s:regs, [getreg('"'), getreg('0'), getreg('a'), @/])
catch
  call assert_report(v:exception .. ' at ' .. v:throwpoint)
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
