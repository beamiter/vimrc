" Local edit positions should not read projects that happen to share Vim.
set nocompatible encoding=utf-8 hidden nomore noswapfile columns=140
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 38
runtime plugin/simplefinder.vim
" A second source during Vimrc reload must preserve the edit observer.
runtime plugin/simplefinder.vim
let s:tmp = tempname()
let s:project = s:tmp .. '/项目 a'
let s:other = s:project .. '-copy'
call mkdir(s:project .. '/.git', 'p')
call mkdir(s:other .. '/.git', 'p')
let s:target = s:project .. '/源 file:3.py'
let s:origin = s:project .. '/main.py'
call writefile(['中文abc', 'foo', 'bar'], s:target)
call writefile(['origin'], s:origin)
call writefile(['secret'], s:other .. '/other.py')
call writefile(['secret'], s:other .. '/link.py')

function! s:Edit(file, keys) abort
  execute 'edit ' .. fnameescape(a:file)
  call feedkeys(a:keys, 'xt')
  doautocmd <nomodeline> TextChanged
  return bufnr()
endfunction

function! s:Positions(list) abort
  return map(a:list, {_, item -> [item.bufnr, item.lnum, item.col]})
endfunction

try
  let s:source = s:Edit(s:origin, 'rO')
  let s:buf = s:Edit(s:target, 'gg2lrx2Grc3Grdgg2lrC')
  let s:outside = s:Edit(s:other .. '/other.py', 'rS')
  if has('unix')
    call system('ln -s ' .. shellescape(s:other .. '/link.py') .. ' ' .. shellescape(s:project .. '/link.py'))
    call assert_equal(0, v:shell_error)
    call s:Edit(s:project .. '/link.py', 'rS')
  endif
  let s:binary = s:Edit(s:project .. '/binary.txt', "ibinary\<Esc>")
  setlocal binary
  call s:Edit(s:project .. '/mounted.txt', "isecret remote\<Esc>")
  let b:simpleremote_workspace_id = 7
  let b:simpleremote_path = '/srv/mounted.txt'
  call s:Edit(s:project .. '/reading.txt', "isecret pending\<Esc>")
  let b:vimrc_remote_read = {'generation': 7}
  execute 'buffer ' .. s:source
  let s:owner = win_getid()
  let s:original = getchangelist(s:buf)
  let @/ = 'keep'
  call setqflist([{'text': 'original'}])
  let s:before = getqflist({'id': 0, 'changedtick': 0})
  let s:expected = [[s:buf, 1, 7], [s:buf, 3, 1], [s:buf, 2, 1], [s:source, 1, 1]]
  SimpleFinderChanges
  call assert_equal('SimpleFinder', bufname())
  call assert_match('4 results', getline(1))
  call assert_match('源 file:3.py:1:7  中文Cbc', getline(4))
  call assert_notmatch('ecret\|binary', join(getline(1, '$')))
  call assert_equal(1, len(popup_list()))
  call assert_match('中文Cbc', join(getbufline(winbufnr(popup_list()[0]), 1, '$')))
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal(s:expected, s:Positions(getqflist()))
  call assert_equal('changes', getqflist({'context': 0}).context.simplefinder)
  call assert_equal(s:before, getqflist({'id': s:before.id, 'changedtick': 0}))
  call assert_equal(s:owner, win_getid())
  call assert_equal(s:original, getchangelist(s:buf))

  SimpleFinderChanges 中文Cbc
  call feedkeys("\<Tab>\<C-l>", 'xt')
  lclose
  call assert_equal([s:expected[0]], s:Positions(getloclist(s:owner)))
  SimpleFinderResume
  call feedkeys("\<C-u>源 file\<C-a>\<C-d>\<C-l>", 'xt')
  lclose
  call assert_equal(2, len(getloclist(s:owner)))
  SimpleFinderChanges 中文Cbc
  call feedkeys("\<CR>", 'xt')
  call assert_equal([s:owner, s:buf, 1, 7], [win_getid(), bufnr(), line('.'), col('.')])
  call assert_equal(['中文abc', 'foo', 'bar'], readfile(s:target))
  execute 'buffer ' .. s:source

  " Split, vertical split and new tab leave the original window untouched.
  for s:key in ["\<C-x>", "\<C-v>", "\<C-t>"]
    SimpleFinderChanges 中文Cbc
    call feedkeys(s:key, 'xt')
    call assert_notequal(s:owner, win_getid())
    call assert_equal([s:buf, 1, 7], [bufnr(), line('.'), col('.')])
    close
    call assert_equal([s:owner, s:source], [win_getid(), bufnr()])
  endfor

  " A changed hidden target invalidates the marked batch and the jump.
  let s:qf = getqflist({'id': 0, 'changedtick': 0})
  SimpleFinderChanges 中文Cbc
  call setbufline(s:buf, 1, 'updated text')
  call feedkeys("\<Tab>\<C-q>\<CR>", 'xt')
  call assert_equal('SimpleFinder', bufname())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  call assert_notmatch('中文Cbc', join(getline(4, '$')))
  call feedkeys("\<Esc>", 'xt')

  " If another action reused the source window, keep focus and both lists.
  let s:loc = getloclist(s:owner, {'id': 0, 'changedtick': 0})
  SimpleFinderChanges
  let s:picker = win_getid()
  call win_execute(s:owner, 'buffer ' .. s:outside)
  call feedkeys("\<C-q>\<C-l>\<CR>", 'xt')
  call assert_equal(s:picker, win_getid())
  call assert_equal(s:outside, winbufnr(s:owner))
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call assert_equal(s:loc, getloclist(s:owner, {'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  execute 'buffer ' .. s:source

  " Root changes and remote transitions fail closed.
  SimpleFinderChanges
  let g:simplefinder_root = s:other
  call feedkeys("\<C-q>\<CR>", 'xt')
  call assert_equal('SimpleFinder', bufname())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  let g:simplefinder_root = ''
  execute 'buffer ' .. s:outside
  SimpleFinderResume
  call assert_equal(s:outside, bufnr())
  execute 'buffer ' .. s:source
  SimpleFinderChanges
  call assert_equal('SimpleFinder', bufname())
  let g:simpleremote_workspace = {'id': 3, 'kind': 'ssh', 'target': 'demo', 'root': '/srv'}
  doautocmd <nomodeline> User SimpleRemoteConnected
  call assert_equal(s:owner, win_getid())
  call assert_equal(0, len(popup_list()))
  SimpleFinderChanges
  call assert_equal(s:source, bufnr())
  unlet g:simpleremote_workspace
  doautocmd <nomodeline> User SimpleRemoteDisconnected

  " A connection from another tab clears local excerpts without stealing focus.
  SimpleFinderChanges
  let s:panel = bufnr()
  tabnew
  let s:otherwin = win_getid()
  let g:simpleremote_event = {'event': 'SimpleRemoteConnecting'}
  doautocmd <nomodeline> User SimpleRemoteConnecting
  call assert_equal(s:otherwin, win_getid())
  call assert_false(bufexists(s:panel))
  unlet g:simpleremote_event
  tabclose
  call assert_equal(s:owner, win_getid())

  " nohidden must not lose the source buffer's unsaved text.
  set nohidden
  SimpleFinderChanges updated
  call feedkeys("\<CR>", 'xt')
  call assert_equal(s:buf, bufnr())
  call assert_equal(s:source, winbufnr(s:owner))
  call assert_equal('Origin', getbufline(s:source, 1)[0])
  call assert_equal('keep', @/)
  call assert_false(simplefinder#core#IsRunning())
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
