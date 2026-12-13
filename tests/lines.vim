set nocompatible encoding=utf-8 hidden nomore
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
runtime plugin/simpleedit.vim
let s:original = ['first', '  中文 text', 'abcde', 'last', 'tail']
call setreg('"', 'kept')
call setreg('0', 'yanked')
call setreg('a', 'named')
let s:regs = [getreg('"'), getreg('0'), getreg('a')]
function! s:Start() abort
  enew!
  call setline(1, s:original)
  let &l:undolevels = &l:undolevels
  call cursor(2, 6)
endfunction

call s:Start()
normal! ma
SimpleEditMoveUp
call assert_equal([1, 6], getcurpos()[1 : 2])
call assert_equal([1, 6], getpos("'a")[1 : 2])
call assert_equal([s:original[1], 'first', 'abcde', 'last', 'tail'], getline(1, '$'))
let s:tick = b:changedtick
SimpleEditMoveUp
call assert_equal(s:tick, b:changedtick, 'edge is a no-op')
undo
call assert_equal(s:original, getline(1, '$'))

call s:Start()
2,3SimpleEditMoveDown 2
call assert_equal(['first', 'last', 'tail', s:original[1], 'abcde'], getline(1, '$'))
call assert_equal([4, 6], getcurpos()[1 : 2])
undo
call assert_equal(s:original, getline(1, '$'))

call s:Start()
call feedkeys("2\<Plug>(simpleedit-move-down)", 'xt')
call assert_equal([4, 6], getcurpos()[1 : 2])
call assert_equal(['first', 'abcde', 'last', s:original[1], 'tail'], getline(1, '$'))
undo
call assert_equal(s:original, getline(1, '$'))

call s:Start()
2,3SimpleEditDuplicateUp
call assert_equal(s:original[:2] + s:original[1:], getline(1, '$'))
call assert_equal([2, 6], getcurpos()[1 : 2])
undo
call assert_equal(s:original, getline(1, '$'))
setlocal readonly
SimpleEditDuplicateDown
call assert_equal(s:original, getline(1, '$'))
setlocal noreadonly

" A reversed selection keeps its active end across repeated mappings.
let g:region = []
xnoremap <F6> <Cmd>let g:region = [mode(), getpos('v')[1 : 2], getpos('.')[1 : 2]]<CR>
call s:Start()
call cursor(3, 3)
call feedkeys("Vk\<Plug>(simpleedit-move-down)\<Plug>(simpleedit-move-down)\<F6>\<Esc>", 'xt')
call assert_equal(['first', 'last', 'tail', s:original[1], 'abcde'], getline(1, '$'))
call assert_equal(['V', 5, 4], [g:region[0], g:region[1][0], g:region[2][0]])
call s:Start()
call cursor(2, 3)
call feedkeys("\<C-v>jl\<Plug>(simpleedit-duplicate-down)\<F6>\<Esc>", 'xt')
call assert_equal(s:original[:2] + s:original[1:], getline(1, '$'))
call assert_equal(["\<C-v>", [4, 3], [5, 4]], g:region)
undo
call assert_equal(s:original, getline(1, '$'))

call s:Start()
setlocal foldmethod=manual foldenable
3,4fold
call cursor(2, 6)
SimpleEditMoveDown
call assert_equal(['first', 'abcde', 'last', s:original[1], 'tail'], getline(1, '$'))
call assert_equal([4, 6], getcurpos()[1 : 2])
call assert_equal(2, foldclosed(3), 'closed fold moves as a unit')
call assert_equal(s:regs, [getreg('"'), getreg('0'), getreg('a')])
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
