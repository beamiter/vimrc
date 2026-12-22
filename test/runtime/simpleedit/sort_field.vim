set nocompatible encoding=utf-8 hidden nomore nomagic ignorecase
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
runtime plugin/simpleedit.vim
call setreg('"', 'kept')
call setreg('0', 'yanked')
call setreg('a', 'named')
let @/ = 'kept search'
let s:regs = [getreg('"'), getreg('0'), getreg('a'), @/]

function! s:Start(rows, num, col) abort
  enew!
  call setline(1, a:rows)
  let &l:undolevels = &l:undolevels
  call cursor(a:num, a:col)
endfunction

try
  " The cursor is on the first character of the second field. Ignore
  " leading whitespace and collapse runs of tabs and spaces.
  let s:rows = ['before', '  甲 项10 AB', "  乙\t项2  XY", '  丙   项02 CC', '  丁 项1 D', 'after']
  call s:Start(s:rows, 2, 7)
  normal! ma
  call setpos("'b", [0, 4, 3, 0])
  call setpos("'c", [0, 6, 2, 0])
  SimpleEditSortField
  let s:sorted = [s:rows[0], s:rows[4], s:rows[2], s:rows[3], s:rows[1], s:rows[5]]
  call assert_equal(s:sorted, getline(1, '$'))
  call assert_equal([5, 7], getcurpos()[1 : 2])
  call assert_equal([5, 7], getpos("'a")[1 : 2])
  call assert_equal([4, 3], getpos("'b")[1 : 2])
  call assert_equal([6, 2], getpos("'c")[1 : 2])
  let s:tick = b:changedtick
  SimpleEditSortField
  call assert_equal(s:tick, b:changedtick)
  undo
  call assert_equal(s:rows, getline(1, '$'))
  call assert_equal([2, 7], getpos("'a")[1 : 2])
  redo
  call assert_equal(s:sorted, getline(1, '$'))
  call assert_equal([5, 7], getpos("'a")[1 : 2])

  " Match a literal separator including regex punctuation and embedded
  " backslashes. Empty fields are valid. A missing field cancels all rows.
  for s:sep in [',', ':', '||', '::', '：', '.', '[', '\', '\zs', 'Ab', "\t"]
    let s:rows = map(['a/3', 'b/12', 'c/', 'd/03', '/2'], {_, t -> join(split(t, '/', 1), s:sep)})
    call s:Start(['header'] + s:rows, 1, 2)
    let s:arg = s:sep ==# "\t" ? '<Tab>' : s:sep
    execute '2,6SimpleEditSortField! 2 ' .. s:arg
    call assert_equal(['header', s:rows[1], s:rows[0], s:rows[3], s:rows[4], s:rows[2]], getline(1, '$'), s:arg)
    call assert_equal([1, 2], getcurpos()[1 : 2])
    undo
    call assert_equal(['header'] + s:rows, getline(1, '$'))
    let s:tick = b:changedtick
    execute '%SimpleEditSortField! 2 ' .. s:arg
    call assert_equal(s:tick, b:changedtick)
  endfor
  let s:prefix = repeat('..', 33)
  call s:Start([s:prefix .. 'v10', s:prefix .. 'v1'], 1, 1)
  :%SimpleEditSortField 34 ..
  call assert_equal([s:prefix .. 'v1', s:prefix .. 'v10'], getline(1, '$'))
  call s:Start(['xAb2', 'yab1'], 1, 1)
  :%SimpleEditSortField 2 Ab
  call assert_equal(['xAb2', 'yab1'], getline(1, '$'))

  " Visual selections use the active cursor, keep direction and cover
  " whole records. Both mapping directions preserve equal-key order.
  xnoremap <F6> <Cmd>let g:region = [mode(), line('v'), line('.')]<CR>
  call s:Start(['head', 'a 11', 'b 2', 'c 02', 'd 1', 'tail'], 5, 3)
  call feedkeys("V3k\<Plug>(simpleedit-sort-field)\<F6>\<Esc>", 'xt')
  call assert_equal(['V', 5, 2], g:region)
  call assert_equal(['head', 'd 1', 'b 2', 'c 02', 'a 11', 'tail'], getline(1, '$'))
  call cursor(2, 3)
  call feedkeys("v3j\<Plug>(simpleedit-sort-field-desc)\<F6>\<Esc>", 'xt')
  call assert_equal(['V', 2, 5], g:region)
  call assert_equal(['head', 'a 11', 'b 2', 'c 02', 'd 1', 'tail'], getline(1, '$'))

  " Empty or missing fields at the cursor, invalid arguments, folds and
  " guarded buffers must not introduce partial edits or new undo states.
  call s:Start(['k1 9', 'k2 2', 'k3 1'], 1, 3)
  let s:tick = b:changedtick
  SimpleEditSortField
  :%SimpleEditSortField 0
  :%SimpleEditSortField 3
  :%SimpleEditSortField -1
  :%SimpleEditSortField 99999999999999999999999999999
  :%SimpleEditSortField 2 |let g:injected=1
  call assert_false(exists('g:injected'))
  call cursor(3, 4)
  1,2SimpleEditSortField
  setlocal readonly
  :%SimpleEditSortField 2
  setlocal noreadonly nomodifiable
  :%SimpleEditSortField 2
  setlocal modifiable undolevels=-1
  :%SimpleEditSortField 2
  setlocal undolevels=1000 foldmethod=manual foldenable
  2,3fold
  :%SimpleEditSortField 2
  call assert_equal(s:tick, b:changedtick)
  call assert_equal(2, foldclosed(3))
  for s:rows in [['b 3'] + repeat(['a 2'], 10000), ['b 3', 'a 2' .. repeat('x', 1024 * 1024)]]
    call s:Start(s:rows, 1, 3)
    let s:tick = b:changedtick
    SimpleEditSortField
    :%SimpleEditSortField 2
    call assert_equal(s:tick, b:changedtick)
  endfor
  call assert_equal(s:regs, [getreg('"'), getreg('0'), getreg('a'), @/])
catch
  call assert_report(v:exception .. ' at ' .. v:throwpoint)
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
