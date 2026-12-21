" Real popup keys and deterministic delayed LSP replies.
set nocompatible encoding=utf-8 hidden noswapfile nomore
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplecc_auto_start = 0
let g:simplecc_no_default_maps = 1
let g:simplecc_daemon_path = '/nonexistent/simplecc-daemon'
runtime plugin/simplecc.vim
runtime autoload/simplecc.vim
let s:sid = getscriptinfo({'name': 'autoload/simplecc.vim'})[0].sid
function! s:Call(name, ...) abort
  return call(function(printf('<SNR>%d_%s', s:sid, a:name)), a:000)
endfunction
function! s:State() abort
  return getscriptinfo({'sid': s:sid})[0].variables
endfunction
function! s:Reply(id, items) abort
  call s:Call('OnBackendEvent', {'type': 'workspaceSymbol', 'id': a:id, 'symbols': a:items})
endfunction
function! s:Keys(keys) abort
  call feedkeys(a:keys, 'xt')
endfunction
let s:dir = tempname()
call mkdir(s:dir, 'p')
let s:file = s:dir .. '/符号 file.py'
call writefile(['start'] + repeat(['中😀symbol'], 50), s:file)
let s:uri = simplecc#PathToUri(s:file)
let s:rows = map(range(1, 45), {_, n -> {'kind': 'Function', 'name': 'symbol' .. n,
      \ 'line': n, 'character': 3, 'detail': s:uri}})
try
  execute 'edit ' .. fnameescape(s:file)
  setlocal filetype=python
  setlocal foldmethod=manual
  2,51fold
  call cursor(1, 1)
  call assert_false(simplecc#WorkbenchSupports('workspace_symbol'))
  call assert_false(s:Call('IsRunning'), 'the feature probe never starts a backend')
  call s:Call('OnBackendEvent', {'type': 'initialized'})
  let s:server = {'type': 'serverStatus', 'status': 'running', 'server': 'language',
        \ 'filetypes': ['python', 'test'], 'capabilities': {}}
  call s:Call('OnBackendEvent', s:server)
  call assert_false(simplecc#WorkbenchSupports('workspace_symbol'), 'old daemon')
  let s:server.capabilities.workspace_symbol = v:false
  call s:Call('OnBackendEvent', s:server)
  call assert_false(simplecc#WorkbenchSupports('workspace_symbol'))
  let s:server.capabilities.workspace_symbol = v:true
  let s:server.primary_filetypes = ['test']
  call s:Call('OnBackendEvent', s:server)
  call assert_false(simplecc#WorkbenchSupports('workspace_symbol'), 'not primary for Python')
  let s:server.primary_filetypes = ['python']
  call s:Call('OnBackendEvent', s:server)
  call assert_true(simplecc#WorkbenchSupports('workspace_symbol'))
  let g:simpleremote_workspace = {'kind': 'ssh', 'target': 'example', 'root': '/root', 'id': 3}
  call assert_false(simplecc#WorkbenchSupports('workspace_symbol'), 'local buffer, remote daemon')
  unlet g:simpleremote_workspace
  let s:origin = win_getid()
  call setqflist([], ' ', {'title': 'first'})
  call setqflist([], ' ', {'title': 'newer'})
  silent colder
  let s:before = getqflist({'id': 0, 'changedtick': 0})
  call assert_equal(1, g:simplecc_workspace_symbol_live_query)
  SimpleCCWorkspaceSymbolLive 甲 foo
  let s:old = s:State().s_ws_id
  call assert_true(s:old > 0)
  call assert_equal('甲 foo', s:State().s_ws_input)
  call s:Reply(s:old, s:rows)
  call s:Keys("好😀\<BS>\<CR>")
  call assert_equal('甲 foo好', s:State().s_ws_input)
  call assert_equal(1, line('.'), 'Enter during debounce cannot jump')
  call assert_equal([], s:State().s_ws_results)
  for i in range(100)
    if s:State().s_ws_id > s:old
      break
    endif
    sleep 10m
  endfor
  let s:current = s:State().s_ws_id
  call assert_true(s:current > s:old)
  call s:Reply(s:old, s:rows)
  call assert_equal([], s:State().s_ws_results)
  call s:Call('OnBackendEvent', {'type': 'error', 'id': s:current, 'message': 'busy'})
  call s:Reply(s:current, s:rows)
  call assert_equal([], s:State().s_ws_results, 'error retires the request')
  call s:Keys("\<C-r>")
  call s:Reply(s:State().s_ws_id, [])
  call s:Keys("\<C-r>")
  call assert_true(s:State().s_ws_id > s:current)
  call assert_equal('甲 foo好', s:State().s_ws_input)
  call s:Reply(s:State().s_ws_id, s:rows)
  call s:Keys("\<PageDown>\<PageDown>\<C-n>")
  let s:idx = s:State().s_ws_selected
  call assert_true(s:idx >= 20, 'navigation reaches symbols after the old 20-row cutoff')
  call assert_match('▸ .*symbol' .. (s:idx + 1) .. ' ', join(getbufline(winbufnr(s:State().s_ws_popup), 1, '$')))
  call s:Keys("\<CR>")
  call assert_equal([s:idx + 2, 8], [line('.'), col('.')])
  call assert_equal(-1, foldclosed(line('.')), 'open a folded symbol at its actual line')
  call assert_equal([], popup_list())
  call s:Keys("\<C-o>")
  call assert_equal([1, 1], [line('.'), col('.')])
  call assert_equal(s:before, getqflist({'id': 0, 'changedtick': 0}))

  " Local kind filters narrow only the current reply, including Ctrl-L export.
  SimpleCCWorkspaceSymbolLive :Method
  call assert_equal(0, s:State().s_ws_id, 'no unbounded empty search')
  call s:Keys("  渲染\<C-r>")
  call assert_equal('渲染', s:State().s_ws_source.needle)
  let s:mixed = copy(s:rows)
  let s:mixed[1] = extend(copy(s:rows[1]), {'kind': 'Method'})
  let s:mixed[5] = extend(copy(s:rows[5]), {'kind': 'Method'})
  call s:Reply(s:State().s_ws_id, s:mixed)
  call assert_equal(45, len(s:mixed))
  call assert_equal([s:mixed[1], s:mixed[5]], s:State().s_ws_results)
  call s:Keys("\<Down>\<C-l>")
  call assert_equal([3, 7], map(getloclist(s:origin), {_, item -> item.lnum}))
  call assert_equal(2, getloclist(s:origin, {'idx': 0}).idx)
  call assert_equal(s:before, getqflist({'id': 0, 'changedtick': 0}))
  lclose
  call setloclist(s:origin, [], "f")
  for s:name in ['::render', ':notakind main', ':class::draw']
    call simplecc#WorkspaceSymbolLive(s:name)
    call assert_equal(s:name, s:State().s_ws_source.needle)
    call assert_equal('', s:State().s_ws_source.kind)
    call s:Keys("\<Esc>")
  endfor
  SimpleCCWorkspaceSymbolLive :class Widget
  call assert_equal('Widget', s:State().s_ws_source.needle)
  call s:Reply(s:State().s_ws_id, s:rows)
  call s:Keys("\<CR>")
  call assert_equal([], s:State().s_ws_results)
  call s:Keys("\<C-u>plain\<C-r>")
  call assert_equal('', s:State().s_ws_source.kind)
  let s:old = s:State().s_ws_id
  call cursor(1, 2)
  call s:Reply(s:old, s:rows)
  call assert_equal([], popup_list(), 'moving the source cursor rejects a delayed result')
  call cursor(1, 1)

  SimpleCCWorkspaceSymbolLive old
  let s:old = s:State().s_ws_id
  call s:Keys("\<Esc>")
  call s:Reply(s:old, s:rows)
  call assert_equal(s:before, getqflist({'id': 0, 'changedtick': 0}), 'late reply after Esc')
  SimpleCCWorkspaceSymbolLive 旧
  let s:old = s:State().s_ws_id
  SimpleCCWorkspaceSymbolLive 新
  call assert_equal(1, len(popup_list()))
  call s:Reply(s:old, s:rows)
  call assert_equal([], s:State().s_ws_results)
  let s:old = s:State().s_ws_id
  call s:Keys("\<C-u>")
  call s:Reply(s:old, s:rows)
  call assert_equal([], s:State().s_ws_results)
  call s:Keys("á\<BS>")
  call assert_equal('', s:State().s_ws_input)
  call assert_equal(0, s:State().s_ws_timer)
  call s:Keys('x')
  call popup_close(s:State().s_ws_popup)
  call assert_equal(0, s:State().s_ws_timer)
  SimpleCCWorkspaceSymbolLive old
  let s:old = s:State().s_ws_id
  split
  close
  call s:Reply(s:old, s:rows)
  call assert_equal([], popup_list(), 'WinLeave cancels the old picker')
  call assert_equal(s:before, getqflist({'id': 0, 'changedtick': 0}))
  SimpleCCWorkspaceSymbolLive old
  let s:old = s:State().s_ws_id
  call setline(1, 'edited')
  call s:Reply(s:old, s:rows)
  call assert_equal([], popup_list(), 'a stale buffer cannot consume a reply')
  let g:events = 0
  augroup WorkspaceSymbolsTest
    autocmd!
    autocmd User SimpleResultsChanged let g:events += 1
    autocmd User SimpleResultsChanged throw 'observer failure'
  augroup END
  SimpleCCWorkspaceSymbolLive sym
  call s:Reply(s:State().s_ws_id, s:rows)
  call s:Keys("\<Down>\<C-q>")
  call assert_equal(2, getqflist({'idx': 0}).idx)
  call assert_equal(45, len(getqflist()))
  call assert_equal(8, getqflist()[1].col)
  call assert_equal('newer', getqflist({'nr': 2, 'title': 0}).title)
  cclose
  let s:before = getqflist({'id': 0, 'changedtick': 0})
  SimpleCCWorkspaceSymbolLive sym
  call s:Reply(s:State().s_ws_id, s:rows)
  call s:Keys("\<Down>\<Down>\<C-l>")
  call assert_equal(3, getloclist(s:origin, {'idx': 0}).idx)
  call assert_equal(45, len(getloclist(s:origin)))
  call assert_equal(s:before, getqflist({'id': 0, 'changedtick': 0}))
  lclose
  SimpleCCWorkspaceSymbol sym
  let s:old = s:State().s_ws_id
  SimpleCCWorkspaceSymbolLive now
  call s:Reply(s:old, s:rows)
  call assert_equal([], s:State().s_ws_results)
  call s:Keys("\<Esc>")
  SimpleCCWorkspaceSymbol sym
  call s:Reply(s:State().s_ws_id, s:rows)
  call assert_equal(45, len(getqflist()))
  call assert_equal(3, g:events)
  cclose
  SimpleCCWorkspaceSymbol sym
  let s:old = s:State().s_ws_id
  call setqflist([], ' ', {'title': 'manual'})
  call s:Reply(s:old, s:rows)
  call assert_equal('manual', getqflist({'title': 0}).title)
  " A delayed outline is bound to its document, split and list history.
  let s:doc = {'type': 'documentSymbol', 'symbols': [s:rows[0]]}
  SimpleCCOutline
  let s:doc.id = s:State().s_next_id
  split
  close
  call s:Call('OnBackendEvent', s:doc)
  call assert_equal(s:origin, win_getid())
  SimpleCCOutline
  let s:doc.id = s:State().s_next_id
  call setloclist(0, [], ' ', {'title': 'manual'})
  call s:Call('OnBackendEvent', s:doc)
  call assert_equal('manual', getloclist(0, {'title': 0}).title)
  silent lolder
  SimpleCCOutline
  let s:doc.id = s:State().s_next_id
  call s:Call('OnBackendEvent', s:doc)
  call assert_equal(8, getloclist(s:origin)[0].col)
  call assert_equal('manual', getloclist(s:origin, {'nr': 2, 'title': 0}).title)
  call assert_equal(4, g:events)
  lclose
  SimpleCCWorkspaceSymbolLive sym
  call s:Call('OnDaemonExit', 1, v:false)
  call assert_false(simplecc#WorkbenchSupports('workspace_symbol'))
  call s:Call('OnBackendEvent', {'type': 'initialized'})
  call assert_false(simplecc#WorkbenchSupports('workspace_symbol'), 'no cached capability after restart')
  call assert_equal([], popup_list())
finally
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
