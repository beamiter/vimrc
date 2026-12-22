" A picker row identifies one live window, even for views of the same buffer.
set nocompatible encoding=utf-8 nomore noswapfile nohidden columns=155 lines=40
set switchbuf=useopen,usetab
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 44
runtime plugin/simplefinder.vim
let s:tmp = tempname()
call mkdir(s:tmp, 'p')
let s:file = s:tmp .. '/源 file:4.txt'
call writefile(['one', '中文两', 'three'], s:file)
try
  execute 'cd ' .. fnameescape(s:tmp)
  execute 'edit ' .. fnameescape(s:file)
  call setline(2, '中文unsaved')
  call cursor(2, 7)
  let s:first = win_getid()
  let s:shared = bufnr()
  split
  call cursor(3, 2)
  let s:other = win_getid()
  tabnew
  call setline(1, 'unnamed draft')
  let s:owner = win_getid()
  let s:origin = bufnr()
  let @/ = 'untouched'
  new
  setlocal buftype=nofile
  call setline(1, 'utility')
  new
  file projection.txt
  let b:vimrc_remote_read = { 'generation': 2 }
  call setline(1, 'pending')
  new
  file preview.txt
  setlocal previewwindow
  call setline(1, 'preview only')
  call win_gotoid(s:owner)
  let s:layout = winlayout()
  call assert_equal('<Cmd>SimpleFinderWindows<CR>', maparg('<Plug>(simplefinder-windows)', 'n'))
  SimpleFinderWindows
  call assert_equal('SimpleFinder', bufname())
  call assert_match('3 results', getline(1))
  call assert_match('T1 W1 + .*源 file:4.txt:3:2', getline(4))
  call assert_match('T1 W2 + .*源 file:4.txt:2:7', getline(5))
  call assert_match('%+ .*unnamed draft', getline(6))
  call assert_notmatch('utility\|pending\|preview only', join(getline(4, '$')))
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(s:layout, winlayout())
  call assert_equal(s:owner, win_getid())
  call assert_true(&modified)
  SimpleFinderWindows 中文unsaved
  call assert_match('1 result', getline(1))
  call assert_match('中文unsaved', join(getbufline(winbufnr(popup_list()[0]), 1, '$')))
  call feedkeys("\<CR>", 'xt')
  call assert_equal([s:first, 2, 7], [win_getid(), line('.'), col('.')])
  call assert_equal([3, 2], getcurpos(s:other)[1:2])
  SimpleFinderWindows unnamed draft
  call feedkeys("\<CR>", 'xt')
  call assert_equal([s:owner, s:origin], [win_getid(), bufnr()])
  SimpleFinderWindows T1 W1
  call feedkeys("\<CR>", 'xt')
  call assert_equal(s:other, win_getid())
  call win_gotoid(s:owner)
  for s:key in ["\<C-v>", "\<C-x>", "\<C-t>"]
    SimpleFinderWindows 中文unsaved
    call feedkeys(s:key, 'xt')
    call assert_equal(-1, index([s:first, s:other, s:owner], win_getid()))
    call assert_equal([s:shared, 2, 7], [bufnr(), line('.'), col('.')])
    close
    call assert_equal([s:owner, s:origin], [win_getid(), bufnr()])
  endfor

  " Mark the same file twice. Locations keep each view's own byte column.
  SimpleFinderWindows 源 file
  call feedkeys("\<Tab>\<Tab>\<C-l>", 'xt')
  lclose
  let s:locs = getloclist(s:owner, {'context': 0, 'items': 0})
  call assert_equal('windows', s:locs.context.simplefinder)
  call assert_equal([[s:shared, 3, 2], [s:shared, 2, 7]],
        \ map(s:locs.items, {_, e -> [e.bufnr, e.lnum, e.col]}))
  let s:qf = getqflist({'id': 0, 'changedtick': 0})
  SimpleFinderWindows 中文unsaved
  let s:panel = win_getid()
  call win_execute(s:first, 'call cursor(1, 1)')
  call feedkeys("\<C-q>\<CR>", 'xt')
  call assert_equal(s:panel, win_getid())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  call assert_notmatch('中文unsaved', join(getline(4, '$')))
  call feedkeys("\<Esc>", 'xt')

  " A source reused during the search invalidates the whole result set.
  SimpleFinderWindows three
  let s:panel = win_getid()
  call win_execute(s:owner, 'hide enew')
  call feedkeys("\<C-q>\<CR>", 'xt')
  call assert_equal(s:panel, win_getid())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  execute 'buffer ' .. s:origin

  " Renumbering the other tab's splits cannot redirect an accepted row.
  SimpleFinderWindows three
  call win_execute(s:first, 'close')
  call feedkeys("\<CR>", 'xt')
  call assert_equal(s:other, win_getid())
  call win_gotoid(s:owner)
  SimpleFinderWindows three
  let s:panel = win_getid()
  call setbufline(s:shared, 3, 'replacement')
  call feedkeys("\<C-q>\<CR>", 'xt')
  call assert_equal(s:panel, win_getid())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderWindows replacement
  let s:panel = win_getid()
  call win_execute(s:other, 'file renamed.txt')
  call feedkeys("\<C-q>\<CR>", 'xt')
  call assert_equal(s:panel, win_getid())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  let s:panel = win_getid()
  call win_execute(s:other, 'hide enew')
  call feedkeys("\<C-q>\<CR>", 'xt')
  call assert_equal(s:panel, win_getid())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderWindows
  let g:simpleremote_workspace = {'id': 3, 'kind': 'ssh', 'target': 'demo', 'root': '/srv'}
  doautocmd <nomodeline> User SimpleRemoteConnected
  call assert_equal(s:owner, win_getid())
  SimpleFinderResume
  call assert_equal(s:owner, win_getid())
  unlet g:simpleremote_workspace
  call assert_equal(['one', '中文两', 'three'], readfile(s:file))
  call assert_equal('unnamed draft', getline(1))
  call assert_equal('untouched', @/)
  call assert_false(simplefinder#core#IsRunning())
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  execute 'cd ' .. fnameescape(s:root)
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
