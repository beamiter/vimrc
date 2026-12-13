" Real file results, editable location suffixes, preview and acceptance.
set nocompatible encoding=utf-8 hidden nomore noswapfile
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplefinder_daemon_path = s:root .. '/target/debug/simplefinder-daemon'
if !executable(g:simplefinder_daemon_path)
  let g:simplefinder_daemon_path = s:root .. '/lib/simplefinder-daemon'
endif
let g:simplefinder_debounce_ms = 80
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 32
let s:dir = tempname()
call mkdir(s:dir)
let g:simplefinder_root = s:dir
let s:lines = map(range(1, 120), {_, n -> printf('中 row %03d', n)})
for s:name in ['alpha.txt', 'beta.txt', 'gamma.txt', 'notes:42']
  call writefile(s:lines, s:dir .. '/' .. s:name)
endfor
call writefile(['old_query', 'ignored', '  latest_query', 'def oldname():', 'def freshname():'],
      \ s:dir .. '/targets.py')
runtime plugin/simplefinder.vim

function! s:Row() abort
  return get(filter(getline(4, '$'), {_, text -> text =~# '^▸'}), 0, '')
endfunction
function! s:Wait(condition) abort
  for i in range(300)
    if eval(a:condition) | return | endif
    sleep 10m
  endfor
  call assert_report('timeout ' .. a:condition .. ' ' .. string(getline(1, 8)))
endfunction
try
  execute 'lcd ' .. fnameescape(s:dir)
  edit alpha.txt
  call setline(71, '中 changed and unsaved')
  let @/ = 'original'
  enew
  SimpleFinderGrepBuffers changed.*unsaved
  call assert_match('alpha.txt:71.*changed', getline(4))
  call feedkeys("\<CR>", 'xt')
  call assert_equal('alpha.txt', bufname())
  call assert_equal([71, 5], getpos('.')[1:2])
  call assert_equal('original', @/)
  SimpleFinderGrepBuffers \(
  call assert_equal('alpha.txt', bufname())
  call cursor(1, 1)
  SimpleFinderFiles :71:5
  call assert_false(simplefinder#core#IsRunning(), 'line-only jumps do not start a scan')
  call assert_match(':71:5', popup_getoptions(popup_list()[0]).title)
  let s:preview = popup_list()[0]
  let s:match = filter(getmatches(s:preview), {_, m -> m.group ==# 'SFinderMatch'})[0]
  call assert_equal([5, 1], s:match.pos1[1:])
  call assert_match('unsaved', getbufline(winbufnr(s:preview), s:match.pos1[0])[0])
  call feedkeys("\<CR>", 'xt')
  call assert_equal([71, 5], getcurpos()[1:2])
  call assert_true(&modified)

  let s:tick = b:changedtick
  let &l:commentstring = '// %s'
  SimpleFinderFiles alpha:71:7
  call feedkeys("\<CR>", 'xt')
  call s:Wait('expand("%:t") ==# "alpha.txt"')
  call assert_equal([71, 7], getcurpos()[1:2])
  call assert_equal(s:tick, b:changedtick)
  call assert_equal('// %s', &l:commentstring)
  call assert_equal('中 changed and unsaved', getline(71))

  SimpleFinderFiles beta:58:5
  call s:Wait('s:Row() =~# "beta.txt:58:5"')
  call feedkeys("\<C-v>", 'xt')
  call assert_equal('beta.txt', expand('%:t'))
  call assert_equal([58, 5], getcurpos()[1:2])
  close
  SimpleFinderResume
  call s:Wait('s:Row() =~# "beta.txt:58:5"')
  call assert_match('beta:58:5', getline(2))
  call feedkeys("\<Tab>\<BS>7\<Tab>\<C-q>", 'xt')
  call assert_equal([[58, 5], [58, 7]], map(getqflist(), {_, v -> [v.lnum, v.col]}))
  cclose

  " Changing just the suffix retains the focused result through every digit.
  SimpleFinderFiles txt
  call s:Wait('getline(1) =~# "3 results"')
  call feedkeys("\<C-j>", 'xt')
  let s:row = s:Row()
  call feedkeys(':42:6', 'xt')
  sleep 130m
  call assert_equal(s:row .. ':42:6', s:Row())
  call feedkeys("\<C-l>", 'xt')
  call assert_equal([[42, 6], [42, 6], [42, 6]],
        \ map(getloclist(0), {_, v -> [v.lnum, v.col]}))
  lclose

  " A fast Enter must not open the previous query's result. The daemon
  " returns asynchronously after the input queue has drained.
  SimpleFinderFiles alpha
  call s:Wait('s:Row() =~# "alpha.txt"')
  call feedkeys("\<C-u>gamma:76:5\<CR>", 'xt')
  call s:Wait('expand("%:t") ==# "gamma.txt"')
  call assert_equal([76, 5], getcurpos()[1:2])
  SimpleFinderFiles beta
  call feedkeys("\<CR>\<Esc>", 'xt')
  sleep 180m
  call assert_equal('gamma.txt', expand('%:t'), 'Escape cancels a queued open')

  SimpleFinderBuffers
  call feedkeys("alpha:19:5\<CR>", 'xt')
  call assert_equal('alpha.txt', expand('%:t'))
  call assert_equal([19, 5], getcurpos()[1:2])
  SimpleFinderRecent
  call feedkeys("gamma:37\<CR>", 'xt')
  call assert_equal('gamma.txt', expand('%:t'))
  call assert_equal([37, 1], getcurpos()[1:2])
  SimpleFinderFiles notes::42
  call s:Wait('s:Row() =~# "notes:42"')
  call feedkeys("\<CR>", 'xt')
  call assert_equal('notes:42', expand('%:t'))
  call assert_notequal(42, line('.'), 'literal file name did not trigger a jump')
  call setline(1, ['note:43', 'note:42'])
  SimpleFinderLines
  call feedkeys('note:42', 'xt')
  call s:Wait('getline(1) =~# "1 result\\>"')
  call assert_match('2: note:42', s:Row())
  call feedkeys("\<Esc>", 'xt')

  SimpleFinderIGrep old_query
  call s:Wait('s:Row() =~# "old_query"')
  call feedkeys("\<C-u>latest_query\<CR>", 'xt')
  call s:Wait('expand("%:t") ==# "targets.py"')
  call assert_equal([3, 3], getcurpos()[1:2], 'open the latest grep result')
  setlocal filetype=python
  SimpleFinderSymbols oldname
  call s:Wait('s:Row() =~# "oldname"')
  call feedkeys("\<C-u>freshname\<C-v>", 'xt')
  call s:Wait('bufname() !=# "SimpleFinder"')
  call assert_equal(5, line('.'), 'open the latest symbol in a split')
  close
  SimpleFinderIGrep old_query
  call s:Wait('s:Row() =~# "old_query"')
  call feedkeys("\<C-u>latest_query\<C-q>", 'xt')
  call s:Wait('&buftype ==# "quickfix"')
  call assert_equal([3], map(getqflist(), {_, v -> v.lnum}), 'export the latest grep result')
  cclose
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call simplefinder#Stop()
  execute 'lcd ' .. fnameescape(s:root)
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
