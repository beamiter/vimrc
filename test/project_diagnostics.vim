" Project-level export uses cached diagnostics for live local buffers only.
set nocompatible hidden encoding=utf-8 nomore noswapfile
let s:repo = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:repo)
let g:simplecc_auto_start = 0
let g:simplecc_no_default_maps = 1
runtime plugin/simplecc.vim
runtime autoload/simplecc.vim
let s:sid = getscriptinfo({'name': 'autoload/simplecc.vim'})[0].sid
let s:dir = tempname()
let s:root = s:dir .. '/中文 project'
let s:other = s:root .. ' sibling'
function! s:Publish(path, server, message, level) abort
  let item = {'line': 0, 'character': 3, 'end_line': 0, 'end_character': 4,
        \ 'severity': a:level, 'message': a:message}
  call call(function(printf('<SNR>%d_OnDiagnostics', s:sid)),
        \ [{'uri': a:path, 'server': a:server, 'items': [item]}])
endfunction
function! s:Open(path) abort
  execute 'edit ' .. fnameescape(a:path)
  call setline(1, '中😀here')
endfunction
try
  call mkdir(s:root .. '/.git', 'p')
  call mkdir(s:root .. '/src', 'p')
  call mkdir(s:root .. '/nested/.git', 'p')
  call mkdir(s:other .. '/.git', 'p')
  call s:Publish(s:root .. '/unloaded.rs', 'one', 'unloaded', 1)
  for path in [s:other .. '/other.rs', s:root .. '/nested/other.rs']
    call s:Open(path)
    call s:Publish(path, 'one', 'foreign', 1)
  endfor
  if has('unix')
    call writefile(['中😀here'], s:other .. '/escape.rs')
    call system('ln -s ' .. shellescape(s:other .. '/escape.rs') .. ' ' .. shellescape(s:root .. '/link.rs'))
    call assert_equal(0, v:shell_error)
    call s:Open(s:root .. '/link.rs')
    call s:Publish(s:root .. '/link.rs', 'one', 'outside symlink', 1)
    SimpleCCProjectDiagnostics
    call assert_equal([], getqflist(), 'symlink source cannot select a sibling project')
  endif
  let s:peer = s:root .. '/src/b.rs'
  call s:Open(s:peer)
  call s:Publish(s:peer, 'one', 'peer', 1)
  call s:Publish(s:peer, 'two', 'stale', 1)
  call setline(1, '中😀edited')
  call s:Publish(s:peer, 'one', 'peer', 1)
  let s:here = s:root .. '/a.rs'
  call s:Open(s:here)
  call s:Publish(s:here, 'one', 'here', 2)
  call setloclist(0, [], ' ', {'title': 'untouched'})
  let s:local = getloclist(0, {'id': 0, 'changedtick': 0})
  call setqflist([], ' ', {'title': 'first'})
  call setqflist([], ' ', {'title': 'second'})
  silent colder
  call assert_equal(['warning'], getcompletion('SimpleCCProjectDiagnostics w', 'cmdline'))
  SimpleCCProjectDiagnostics
  call assert_equal(1, getwininfo(win_getid())[0].quickfix)
  call assert_equal('second', getqflist({'nr': 2, 'title': 0}).title)
  call assert_equal([['here', 8, 'W'], ['peer', 8, 'E']],
        \ map(getqflist(), {_, item -> [item.text, item.col, item.type]}))
  call assert_equal(-1, bufnr(s:root .. '/unloaded.rs'))
  cclose
  call assert_equal(s:local, getloclist(0, {'id': 0, 'changedtick': 0}))
  SimpleCCProjectDiagnostics error
  call assert_equal(['peer'], map(getqflist(), {_, item -> item.text}))
  cclose
  let s:before = getqflist({'id': 0, 'changedtick': 0})
  let g:simplecc_diag_sources = ['two']
  SimpleCCProjectDiagnostics
  let g:simplecc_diag_sources = []
  SimpleCCProjectDiagnostics hint
  SimpleCCProjectDiagnostics invalid
  let g:simpleremote_workspace = {'kind': 'ssh', 'target': 'example', 'root': s:root}
  SimpleCCProjectDiagnostics
  unlet g:simpleremote_workspace
  call s:Open(s:dir .. '/outside.rs')
  SimpleCCProjectDiagnostics
  call assert_equal(s:before, getqflist({'id': 0, 'changedtick': 0}))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
