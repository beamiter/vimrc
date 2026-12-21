" Related files share the picker, but own only one asynchronous file walk.
set nocompatible encoding=utf-8 hidden nomore noswapfile columns=200
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 40
runtime plugin/simplefinder.vim
runtime plugin/simplefinder.vim
let s:tmp = tempname()
let s:project = s:tmp .. '/示例 dir'
let s:other = s:project .. '-next'
for s:dir in ['src', 'tests', 'include', 'notes', 'build']
  call mkdir(s:project .. '/' .. s:dir, 'p')
endfor
call mkdir(s:other, 'p')
call system('git -C ' .. shellescape(s:project) .. ' init -q')
call assert_equal(0, v:shell_error)
let s:origin = s:project .. '/src/入 口.cpp'
let s:target = s:project .. '/tests/test_入 口.cpp'
let s:header = s:project .. '/include/入 口.hpp'
let s:live = s:project .. '/src/入 口.spec.cpp'
let s:outside = s:other .. '/入 口.cpp'
call writefile(['original'], s:origin)
call writefile(['test'], s:target)
call writefile(['declaration'], s:header)
call writefile(['outside'], s:outside)
call writefile(['ignored'], s:project .. '/build/入 口.cpp')
call writefile(['/build'], s:project .. '/.gitignore')
call writefile(['not the same stem'], s:project .. '/src/入 口Helper.cpp')
call writefile(['remote'], s:project .. '/src/入 口.rs')
call writefile(['camel'], s:project .. '/tests/入 口Test.cpp')
call writefile(['doc'], s:project .. '/notes/入 口.md')
if has('unix')
  call system('ln -s ' .. shellescape(s:outside) .. ' ' .. shellescape(s:project .. '/src/入 口.h'))
  call assert_equal(0, v:shell_error)
endif

function! s:Wait() abort
  for s:count in range(500)
    if bufname() ==# 'SimpleFinder' && getline(1) !~# 'searching'
      return
    endif
    sleep 10m
  endfor
  call assert_report('Timed out: ' .. string(getline(1, 4)))
endfunction

try
  execute 'edit ' .. fnameescape(s:outside)
  execute 'edit ' .. fnameescape(s:project .. '/src/入 口.rs')
  let b:vimrc_remote_read = {'pending': 1}
  execute 'edit ' .. fnameescape(s:live)
  let s:live_buf = bufnr()
  call setline(1, 'new test')
  execute 'edit ' .. fnameescape(s:origin)
  call setline(1, 'modified')
  let s:origin_buf = bufnr()
  let s:owner = win_getid()
  let @/ = 'unchanged'
  call setqflist([{'text': 'keep me'}])
  let s:qf = getqflist({'id': 0, 'changedtick': 0})
  SimpleFinderRelated
  call s:Wait()
  call assert_match('Related.*5 results', getline(1))
  call assert_match('src/入 口.spec.cpp', getline(4))
  call assert_match('include/入 口.hpp', getline(7))
  call assert_match('notes/入 口.md', getline(8))
  call assert_match('new test', join(getbufline(winbufnr(popup_list()[0]), 1, '$')))
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<C-q>", 'xt')
  cclose
  call assert_equal(s:owner, win_getid())
  call assert_equal('related', getqflist({'context': 0}).context.simplefinder)
  call assert_equal(s:qf, getqflist({'id': s:qf.id, 'changedtick': 0}))
  call assert_equal(5, len(getqflist()))
  call assert_equal(s:live_buf, getqflist()[0].bufnr)

  " Loaded files are authoritative, including a file never written to disk.
  SimpleFinderRelated spec
  call s:Wait()
  call setbufline(s:live_buf, 1, 'edited')
  let s:qf = getqflist({'id': 0, 'changedtick': 0})
  call feedkeys("\<C-q>\<CR>", 'xt')
  call assert_equal('SimpleFinder', bufname())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  call s:Wait()
  call assert_match('edited', join(getbufline(winbufnr(popup_list()[0]), 1, '$')))
  call feedkeys("\<Tab>\<C-l>", 'xt')
  lclose
  call assert_equal([s:live_buf], map(getloclist(s:owner), 'v:val.bufnr'))
  SimpleFinderResume
  call s:Wait()
  call feedkeys("\<C-v>", 'xt')
  call assert_notequal(s:owner, win_getid())
  call assert_equal(s:live_buf, bufnr())
  call assert_equal('edited', getline(1))
  hide close

  " Replacing the panel must cancel the old child, even before output arrives.
  SimpleFinderRelated include
  call simplefinder#Pick({'title': 'Other', 'items': [{'display': 'kept'}]})
  sleep 90m
  call assert_match('Other', getline(1))
  call assert_match('kept', getline(4))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderRelated include
  call s:Wait()
  call delete(s:header)
  call feedkeys("\<CR>\<C-q>", 'xt')
  call assert_equal('SimpleFinder', bufname())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderResume
  call s:Wait()
  call assert_match('0 results', getline(1))
  call feedkeys("\<Esc>", 'xt')

  SimpleFinderRelated test_
  call s:Wait()
  let g:simplefinder_root = s:other
  call feedkeys("\<CR>", 'xt')
  call assert_equal('SimpleFinder', bufname())
  let g:simplefinder_root = ''
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderRelated
  let g:simpleremote_workspace = {'id': 3, 'kind': 'ssh', 'target': 'demo', 'root': '/srv'}
  doautocmd <nomodeline> User SimpleRemoteConnected
  sleep 90m
  call assert_equal(s:owner, win_getid())
  call assert_equal([], popup_list())
  SimpleFinderRelated
  call assert_equal(s:origin_buf, bufnr())
  unlet g:simpleremote_workspace
  doautocmd <nomodeline> User SimpleRemoteDisconnected

  " An unavailable scanner still leaves the new buffer searchable.
  let s:path = $PATH
  try
    let $PATH = s:tmp
    SimpleFinderRelated
    call s:Wait()
    call assert_match('loaded only.*1 result', getline(1))
    call assert_match('src/入 口.spec.cpp', getline(4))
    call feedkeys("\<Esc>", 'xt')
    if has('unix')
      " A late child can write the rest of a filename after the parent exits.
      call writefile(['#!/bin/sh', "printf './tests/test_入'",
            \ "(sleep 0.10; printf ' 口.cpp\\n') &", 'exit 0'], s:tmp .. '/rg')
      call setfperm(s:tmp .. '/rg', 'rwxr-xr-x')
      let $PATH = s:tmp .. ':' .. s:path
      SimpleFinderRelated
      call s:Wait()
      call assert_match('2 results', getline(1))
      call assert_match('tests/test_入 口.cpp', getline(5))
      call feedkeys("\<Esc>", 'xt')
      call delete(s:tmp .. '/rg')
    endif
  finally
    let $PATH = s:path
  endtry

  set nohidden autowriteall
  SimpleFinderRelated test_
  call s:Wait()
  call feedkeys("\<CR>", 'xt')
  call assert_equal(s:target, expand('%:p'))
  call assert_equal(['modified'], getbufline(s:origin_buf, 1))
  call assert_equal(['original'], readfile(s:origin))
  call assert_equal(0, filereadable(s:live))
  SimpleFinderResume
  call assert_equal(s:target, expand('%:p'))
  SimpleFinderRelated
  call s:Wait()
  call assert_match('src/入 口.cpp', getline(4))
  call feedkeys("\<CR>", 'xt')
  call assert_equal(s:origin_buf, bufnr())
  call assert_equal('unchanged', @/)
  call assert_false(simplefinder#core#IsRunning())
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  set noautowriteall
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
