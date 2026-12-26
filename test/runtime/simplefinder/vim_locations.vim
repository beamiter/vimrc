" Real file results, editable location suffixes, preview and acceptance.
set nocompatible encoding=utf-8 hidden nomore noswapfile
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplefinder_debounce_ms = 80
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 32
let s:dir = tempname()
call mkdir(s:dir)
call mkdir(s:dir .. '/目录:1')
let s:unicode = '目录:1/中 文:42'
let s:accent = "cafe\u0301-finder.rs"
let s:wide = "cafe\u0301-" .. repeat('long', 20) .. '.rs'
let g:simplefinder_root = s:dir
let s:lines = map(range(1, 120), {_, n -> printf('中 row %03d', n)})
for s:name in ['alpha.txt', 'beta.txt', 'gamma.txt', 'notes:42', s:unicode, '标记 !draft', '标记 other', s:accent, s:wide]
  call writefile(s:lines, s:dir .. '/' .. s:name)
endfor
call writefile(['old_query', 'ignored', '  latest_query', 'def oldname():', 'def freshname():'],
      \ s:dir .. '/targets.py')
runtime plugin/simplefinder.vim
call assert_equal(1, g:simplefinder_initial_query)

function! s:Row() abort
  return get(filter(getline(4, '$'), {_, text -> text =~# '^▸'}), 0, '')
endfunction
function! s:Highlighted() abort
  let marks = prop_list(4, {'types': ['sf_match']})
  return join(map(marks, {_, p -> strpart(getline(4), p.col - 1, p.length)}), '')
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
  SimpleFinderFiles notes::42:33
  call s:Wait('s:Row() =~# "notes:42:33"')
  call feedkeys(':1', 'xt')
  call assert_match(':33:1', popup_getoptions(popup_list()[0]).title)
  call feedkeys("\<CR>", 'xt')
  call assert_equal([33, 1], getcurpos()[1:2])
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

  " Absolute and ./ queries must use the normal project listing. Preserve
  " spaces, multibyte names and a numeric filename component before :line:col.
  let s:path = s:dir .. '/' .. s:unicode
  let s:query = s:dir .. '/目录:1/中 文::42:61:5'
  call simplefinder#Files(s:query)
  call s:Wait('s:Row() =~# "中 文:42:61:5"')
  call feedkeys("\<CR>", 'xt')
  call assert_equal(s:path, expand('%:p'))
  call assert_equal([61, 5], getcurpos()[1:2])
  call assert_equal('中 row 061', getline('.'))
  SimpleFinderFiles ./目录:1/中 文::42:27:2
  call s:Wait('s:Row() =~# "中 文:42:27:2"')
  let s:match = filter(getmatches(popup_list()[0]), {_, m -> m.group ==# 'SFinderMatch'})[0]
  call assert_equal([1, 3], s:match.pos1[1:], 'highlight a complete UTF-8 character')
  call feedkeys("\<CR>", 'xt')
  call assert_equal([27, 1], getcurpos()[1:2], 'cursor lands on the same character')
  execute 'SimpleFinderBuffers ' .. s:query
  call assert_match('中 文:42:61:5', s:Row())
  call feedkeys("\<C-l>", 'xt')
  call assert_equal([[61, 5]], map(getloclist(0), {_, v -> [v.lnum, v.col]}))
  lclose
  SimpleFinderRecent 中 文::42:73
  call assert_match('中 文:42:73', s:Row())
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  call feedkeys("\<CR>", 'xt')
  call assert_equal([73, 1], getcurpos()[1:2])
  if executable('git')
    call system('git -C ' .. shellescape(s:dir) .. ' init -q')
    execute 'SimpleFinderGitFiles ' .. s:query
    call assert_match('中 文:42:61:5', s:Row())
    call feedkeys("\<CR>", 'xt')
    call assert_equal([61, 5], getcurpos()[1:2])
  endif
  " A composing accent is part of the preceding character. Match the
  " bytes Vim displays, leaving both the location and ellipsis unmarked.
  call simplefinder#Files("'e-finder")
  call s:Wait('s:Row() =~# "-finder.rs"')
  call assert_equal("e\u0301-finder", s:Highlighted())
  call feedkeys("\<Esc>", 'xt')
  call simplefinder#Files(s:accent .. ':17')
  call s:Wait('s:Row() =~# "-finder.rs:17"')
  call assert_equal(s:accent, s:Highlighted())
  call feedkeys("\<Esc>", 'xt')
  call simplefinder#Files(s:wide)
  call s:Wait('s:Row() =~# "-long.*…$"')
  call assert_equal(strcharpart(s:Row(), 3, strchars(s:Row(), 1) - 4, 1), s:Highlighted())
  call feedkeys("\<Esc>", 'xt')

  let g:simplefinder_max_results = 1
  SimpleFinderFiles 标记 !draft:17
  call feedkeys("\<CR>", 'xt')
  call s:Wait('bufname() !=# "SimpleFinder"')
  call assert_equal('标记 !draft', expand('%:t'), 'literal path wins over fuzzy operators')
  call assert_equal(17, line('.'))
  let g:simplefinder_exclude_globs = ['目录:1/*']
  call simplefinder#Files(s:query)
  call s:Wait('getline(1) =~# "0 results"')
  call assert_equal('', s:Row(), 'pasted paths respect globs')
  call feedkeys("\<Esc>", 'xt')

  " A buffer number survives :file. Never delete or open its new identity
  " from a result that still displays the old name.
  new stale-before.txt
  let s:target = bufnr()
  let s:other = win_getid()
  wincmd p
  SimpleFinderBuffers stale-before
  let s:panel = win_getid()
  call win_execute(s:other, 'file stale-after.txt')
  call feedkeys("\<C-d>", 'xt')
  call assert_true(buflisted(s:target), 'cannot delete a renamed buffer')
  call assert_match('Buffer changed', getline('$'))
  call feedkeys("\<CR>", 'xt')
  call assert_equal(s:panel, win_getid(), 'cannot open a renamed buffer')
  call feedkeys("\<Esc>", 'xt')

  " Editing an already modified buffer leaves its [+] flag unchanged.
  call setbufline(s:target, 1, 'unsaved')
  SimpleFinderBuffers stale-after
  call feedkeys("\<Tab>", 'xt')
  call setbufline(s:target, 1, 'later unsaved')
  let s:qf = getqflist()
  call feedkeys("\<C-q>", 'xt')
  call assert_equal(s:qf, getqflist(), 'stale marks cannot replace quickfix')
  call assert_match('Buffer changed', getline('$'))
  call feedkeys("\<C-v>", 'xt')
  call assert_match('Buffer changed', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  call feedkeys("\<C-d>", 'xt')
  call assert_match('Unsaved changes', getline('$'))
  call feedkeys("\<CR>", 'xt')
  call assert_equal('later unsaved', getline(1))
  call assert_true(&modified)

  badd stale-gone.txt
  SimpleFinderBuffers stale-gone
  bwipeout stale-gone.txt
  call feedkeys("\<CR>", 'xt')
  call assert_match('Buffer changed', getline('$'))
  call feedkeys("\<Esc>", 'xt')

  badd stale-fresh.txt
  SimpleFinderBuffers stale-fresh
  call feedkeys("\<CR>", 'xt')
  call assert_equal('stale-fresh.txt', expand('%:t'), 'an unloaded listed buffer is valid')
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
