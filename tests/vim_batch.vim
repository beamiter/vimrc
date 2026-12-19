" Real grep daemon. Use SimpleMulti when installed alongside the checkout
" and a recording receiver for the same public interface in standalone CI.
set nocompatible encoding=utf-8 hidden nomore noswapfile
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:root)
let g:simplefinder_daemon_path = s:root .. '/target/debug/simplefinder-daemon'
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 38
let g:simplemulti_default_mappings = 0
let s:dir = tempname()
call mkdir(s:dir)
let g:simplefinder_root = s:dir
let s:lines = ['中😀hit hit  ', 'other', 'HIT last']
call writefile(s:lines, s:dir .. '/a.txt')
call writefile(['hit'], s:dir .. '/b.txt')
let s:real = $SIMPLEFINDER_TEST_MULTI ==# '1'
if s:real
  execute 'set rtp^=' .. fnameescape(s:root .. '/../simplemulti')
  runtime plugin/simplemulti.vim
else
  call mkdir(s:dir .. '/autoload')
  call writefile(['function! simplemulti#SelectRanges(rows) abort',
        \ '  let g:received = deepcopy(a:rows)', '  return v:true', 'endfunction'],
        \ s:dir .. '/autoload/simplemulti.vim')
  execute 'source ' .. fnameescape(s:dir .. '/autoload/simplemulti.vim')
endif
runtime plugin/simplefinder.vim

function! s:Search() abort
  let g:received = []
  SimpleFinderIGrep hit
  for i in range(300)
    if getline(1) =~# 'results\?\>' && getline(1) !~# 'searching'
      return
    endif
    sleep 10m
  endfor
  throw 'grep did not finish: ' .. string(getline(1, 5))
endfunction

function! s:Positions() abort
  let rows = s:real ? simplemulti#GetState().items : g:received
  return map(copy(rows), {_, row -> [row.lnum, row.col, row.length]})
endfunction

try
  execute 'lcd ' .. fnameescape(s:dir)
  edit start.txt
  call setqflist([{'lnum': 1, 'text': 'existing'}])
  let s:prior = getqflist()
  call s:Search()
  call assert_equal(2, len(filter(prop_list(4), {_, p -> p.type ==# 'sf_match'})))
  let s:popup = popup_list()[0]
  let s:match = filter(getmatches(s:popup), {_, m -> m.group ==# 'SFinderMatch'})[0]
  call assert_equal([1, 8, 3], s:match.pos1)
  call assert_equal([1, 12, 3], s:match.pos2)
  call feedkeys("\<C-b>", 'xt')
  call assert_equal('a.txt', expand('%:t'))
  call assert_equal([[1, 8, 3], [1, 12, 3], [3, 1, 3]], s:Positions())
  call assert_equal(s:prior, getqflist())
  if s:real
    SimpleMultiReplace done
    call assert_equal(['中😀done done  ', 'other', 'done last'], getline(1, '$'))
    silent undo
    call assert_equal(s:lines, getline(1, '$'))
    call assert_equal(s:lines, readfile('a.txt'))
  endif

  call s:Search()
  call feedkeys("\<Tab>\<C-b>", 'xt')
  call assert_equal('a.txt', expand('%:t'))
  call assert_equal([[1, 8, 3], [1, 12, 3]], s:Positions(), 'only the marked row')
  if s:real
    SimpleMultiClear
  endif

  " Ctrl-B in the same input burst as the final query must never select
  " ranges from the visible but outdated results.
  let g:simplefinder_debounce_ms = 80
  call s:Search()
  call feedkeys("\<C-u>other\<C-b>", 'xt')
  for s:i in range(300)
    if bufname() !=# 'SimpleFinder' | break | endif
    sleep 10m
  endfor
  call assert_equal([[2, 1, 5]], s:Positions(), 'select the new query')
  if s:real
    SimpleMultiClear
  endif
  call s:Search()
  call feedkeys("\<C-u>other\<C-b>\<Esc>", 'xt')
  sleep 120m
  call assert_equal([], s:Positions(), 'cancel a pending selection')
  call s:Search()
  call feedkeys("\<Tab>\<C-j>\<Tab>\<C-b>", 'xt')
  call assert_equal('SimpleFinder', bufname(), 'mixed files stay in the panel')
  call assert_equal([], g:received)
  call feedkeys("\<Esc>", 'xt')

  " Disk search and the unsaved buffer disagree on a selected line.
  call setline(1, 'unsaved text')
  call s:Search()
  call feedkeys("\<C-b>", 'xt')
  call assert_equal('SimpleFinder', bufname(), 'stale results are rejected')
  call feedkeys("\<Esc>", 'xt')
  call assert_equal('unsaved text', getline(1))
  call assert_equal([], s:Positions())
  call setline(1, s:lines[0])
  let g:simplefinder_max_results = 1
  call s:Search()
  call feedkeys("\<C-b>", 'xt')
  call assert_equal('SimpleFinder', bufname(), 'a capped result needs explicit marks')
  call feedkeys("\<Tab>\<C-b>", 'xt')
  call assert_equal([[1, 8, 3], [1, 12, 3]], s:Positions())
  if s:real
    SimpleMultiClear
  endif
  let g:received = []
  enew
  let s:live = bufnr()
  let s:wide = repeat('漢', 600)
  call setline(1, ['中😀tmp tmp', s:wide .. 'tmp', 'other'])
  enew
  call setline(1, 'tmp')
  SimpleFinderGrepBuffers tmp
  call feedkeys("\<Tab>\<C-j>\<Tab>\<C-b>", 'xt')
  call assert_equal('SimpleFinder', bufname(), 'marks across unnamed buffers must not mix')
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderGrepBuffers tmp
  call feedkeys("\<C-b>", 'xt')
  call assert_equal(s:live, bufnr())
  call assert_equal([[1, 8, 3], [1, 12, 3], [2, strlen(s:wide) + 1, 3]], s:Positions())
  if s:real
    SimpleMultiReplace ok
    call assert_equal(['中😀ok ok', s:wide .. 'ok', 'other'], getline(1, '$'))
    silent undo
    call assert_equal('中😀tmp tmp', getline(1))
  endif
  let g:received = []
  SimpleFinderGrepBuffers! tmp
  call feedkeys("\<Tab>\<C-b>", 'xt')
  call assert_equal([[1, 8, 3], [1, 12, 3]], s:Positions())
  if s:real
    SimpleMultiClear
  endif
  let g:received = []
  SimpleFinderGrepBuffers ^中\ze😀tmp
  call feedkeys("\<C-b>", 'xt')
  call assert_equal([[1, 1, 3]], s:Positions(), 'anchor applies only at byte zero')
  if s:real
    SimpleMultiClear
  endif
  let g:received = []
  SimpleFinderGrepBuffers ^中\ze😀tmp
  call setbufline(s:live, 3, 'unrelated edit')
  call feedkeys("\<C-b>", 'xt')
  call assert_equal('SimpleFinder', bufname(), 'revision changed')
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderGrepBuffers ^\ze中😀tmp
  call feedkeys("\<C-b>", 'xt')
  call assert_equal('SimpleFinder', bufname(), 'empty range')
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderGrepBuffers 漢
  call feedkeys("\<C-b>", 'xt')
  call assert_equal('SimpleFinder', bufname(), 'truncated ranges')
  call feedkeys("\<Esc>", 'xt')
  call assert_equal([], s:Positions())
  call assert_equal(s:prior, getqflist())

  " Export real spans from an unsaved buffer, including a match outside
  " the display excerpt. Refilter and then import into SimpleMulti.
  SimpleFinderGrepBuffers! tmp
  call feedkeys("\<Tab>\<Tab>\<C-q>", 'xt')
  cclose
  let s:qf = deepcopy(getqflist())
  call assert_equal({'vimrc_grep': v:true, 'line': '中😀tmp tmp', 'matches': [[7,10],[11,14]]},
        \ s:qf[0].user_data)
  call assert_equal([1, 8, 11], [s:qf[0].end_lnum, s:qf[0].col, s:qf[0].end_col])
  call assert_equal(s:wide .. 'tmp', s:qf[1].user_data.line)
  call assert_equal(s:wide .. 'tmp', s:qf[1].text)
  SimpleFinderQuickfix
  call feedkeys("\<C-a>\<C-j>\<C-d>\<C-l>", 'xt')
  lclose
  call assert_equal([s:qf[0]], getloclist(0))
  call assert_equal(s:qf, getqflist())
  if s:real
    SimpleMultiFromQuickfix!
    call assert_equal([[1, 8, 3], [1, 12, 3]], s:Positions())
    SimpleMultiClear
    SimpleMultiFromQuickfix
    call assert_equal([[1, 8, 3], [1, 12, 3], [2, strlen(s:wide) + 1, 3]], s:Positions())
    SimpleMultiClear
    call setline(1, 'changed tmp tmp')
    call assert_false(simplemulti#FromQuickfix())
    call assert_equal([], s:Positions())
  endif

  " Rows with incomplete spans remain navigable but never look selectable.
  SimpleFinderGrepBuffers 漢
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_false(has_key(getqflist()[0], 'user_data'))
  call assert_equal(0, getqflist()[0].end_col)

  " A capped daemon result needs explicit marks for exact ranges.
  edit a.txt
  call s:Search()
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_false(has_key(getqflist()[0], 'user_data'))
  call s:Search()
  call feedkeys("\<Tab>\<C-q>", 'xt')
  cclose
  call assert_equal({'vimrc_grep': v:true, 'line': s:lines[0], 'matches': [[7,10],[11,14]]},
        \ getqflist()[0].user_data)
  let g:simplefinder_max_results = 100
  call s:Search()
  call feedkeys("\<C-l>", 'xt')
  lclose
  call assert_equal(3, len(getloclist(0)))
  if s:real
    SimpleMultiFromQuickfix!
    call assert_equal([[1, 8, 3], [1, 12, 3], [3, 1, 3]], s:Positions())
    SimpleMultiClear
  endif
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
