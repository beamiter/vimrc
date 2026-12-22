set nocompatible encoding=utf-8 hidden nomore nomagic ignorecase
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
runtime plugin/simpleedit.vim
runtime plugin/simpleedit.vim

function! s:Start(rows, num, col) abort
  enew!
  call setline(1, a:rows)
  let &l:undolevels = &l:undolevels
  call cursor(a:num, a:col)
endfunction

try
  call setreg('"', 'kept')
  call setreg('0', 'yanked')
  call setreg('a', 'named')
  let @/ = 'unrelated'
  let s:regs = [getreg('"'), getreg('0'), getreg('a'), @/]
  let s:data = ['head=x', '  a=1=2', '  中文=2', "  e\u0301=3", '  gap', '  zzzzz=0', 'tail=y']
  call s:Start(s:data, 2, 5)
  call feedkeys("\<Plug>(simpleedit-align)", 'xt')
  let s:aligned = ['head=x', '  a   =1=2', '  中文=2', "  e\u0301   =3", '  gap', '  zzzzz=0', 'tail=y']
  call assert_equal(s:aligned, getline(1, '$'))
  call assert_equal([2, 8], getcurpos()[1 : 2])
  let s:tick = b:changedtick
  SimpleEditAlign
  call assert_equal(s:tick, b:changedtick)
  undo
  call assert_equal(s:data, getline(1, '$'))
  redo
  call assert_equal(s:aligned, getline(1, '$'))

  " Preserve prefix tabs and already inserted spaces. The first literal
  " delimiter is aligned even when another follows it on the same line.
  set tabstop=4
  call s:Start(["\tx:one:two", "值\t:three", 'a  :b', 'tail:'], 4, 2)
  1,3SimpleEditAlign :
  call assert_equal(["\tx:one:two", "值\t :three", 'a    :b', 'tail:'], getline(1, '$'))
  call assert_equal([4, 2], getcurpos()[1 : 2])
  call s:Start(["\tx\t1", "\t中文\t2"], 1, 1)
  SimpleEditAlign <Tab>
  call assert_equal(["\tx   \t1", "\t中文\t2"], getline(1, '$'))
  call s:Start(['x.2', 'bbb.3'], 1, 1)
  :%SimpleEditAlign .
  call assert_equal(['x  .2', 'bbb.3'], getline(1, '$'))
  call s:Start(['a：1', '长：2', 'c:3'], 1, 1)
  :%SimpleEditAlign ：
  call assert_equal(['a ：1', '长：2', 'c:3'], getline(1, '$'))

  call s:Start(['x|1', 'long|2'], 1, 1)
  :%SimpleEditAlign |
  call assert_equal(['x   |1', 'long|2'], getline(1, '$'))
  call s:Start(['a b', 'cc d'], 1, 1)
  call assert_false(simpleedit#lines#Align(1, 2, ' '))
  call assert_equal(['a b', 'cc d'], getline(1, '$'))

  let s:comments = ['x // comment', '  // heading', 'keep', '', 'abc // another // note', 'z//']
  call s:Start(s:comments, 5, 1)
  call prop_type_add('SimpleEditKeep', {})
  call prop_add(3, 1, {'type': 'SimpleEditKeep', 'length': 1})
  :%SimpleEditAlign //
  call assert_equal(['x   // comment', '  // heading', 'keep', '', 'abc // another // note', 'z   //'], getline(1, '$'))
  call assert_equal(1, len(prop_list(3, {'types': ['SimpleEditKeep']})))
  call prop_type_delete('SimpleEditKeep')
  undo
  call assert_equal(s:comments, getline(1, '$'))

  " Whole-line alignment follows the direction of live selections.
  xnoremap <F6> <Cmd>let g:region = [mode(), line('v'), line('.')]<CR>
  call s:Start(['before=0', 'a=1', 'bb=2', 'z=3', 'after=4'], 4, 1)
  call feedkeys("V2k\<Plug>(simpleedit-align)\<F6>\<Esc>", 'xt')
  call assert_equal(['V', 4, 2], g:region)
  call assert_equal(['before=0', 'a =1', 'bb=2', 'z =3', 'after=4'], getline(1, '$'))
  undo
  call cursor(2, 1)
  call feedkeys("v2j\<Plug>(simpleedit-align)\<F6>\<Esc>", 'xt')
  call assert_equal(['V', 2, 4], g:region)
  call assert_equal(['before=0', 'a =1', 'bb=2', 'z =3', 'after=4'], getline(1, '$'))

  " Refuse invalid or oversized plans before changing any text.
  call s:Start(['a=1', 'bb=2', 'c=3', 'long=4'], 1, 1)
  let s:tick = b:changedtick
  1SimpleEditAlign
  :%SimpleEditAlign //|let g:injected=1
  call assert_false(exists('g:injected'))
  call assert_false(simpleedit#lines#Align(1, 8))
  call assert_false(simpleedit#lines#Align(1, 3, "\n"))
  call assert_false(simpleedit#lines#Align(1, 3, repeat('=', 129)))
  setlocal readonly
  :%SimpleEditAlign
  setlocal noreadonly nomodifiable
  SimpleEditAlign
  setlocal modifiable
  setlocal undolevels=-1
  :%SimpleEditAlign
  setlocal undolevels<
  setlocal foldmethod=manual foldenable
  3,4fold
  :%SimpleEditAlign
  call assert_equal(s:tick, b:changedtick)
  call cursor(1, 1)
  SimpleEditAlign
  call assert_equal(['a =1', 'bb=2', 'c=3', 'long=4'], getline(1, '$'))
  call assert_equal(3, foldclosed(4))

  for s:bad in [['a=1', repeat('b', 4097) .. '=2'],
        \ ['a=1', 'bb=' .. repeat('x', 1024 * 1024)],
        \ ['a=1'] + repeat(['bb=2'], 10000),
        \ [repeat('b', 4096) .. '=2'] + repeat(['a=1'], 300)]
    call s:Start(s:bad, 1, 1)
    let s:tick = b:changedtick
    SimpleEditAlign
    :%SimpleEditAlign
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
