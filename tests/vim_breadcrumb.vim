" Exercise the daemon, its payload digest and the public per-window cache.
set nocompatible encoding=utf-8 hidden nomore noswapfile
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simpletreesitter_daemon_path = s:root .. '/target/debug/ts-hl-daemon'
let g:simpletreesitter_breadcrumb = 1
let g:simpletreesitter_debounce = 10
let s:with_line = $SIMPLETREESITTER_TEST_SIMPLELINE ==# '1'
if s:with_line
  execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simpleline')
  let g:simpleline_auto_enable = 0
  let g:simpleline_nerdfont = 0
  let g:simpleline_git_enabled = 0
  runtime plugin/simpleline.vim
  SimpleLine
  set columns=144 laststatus=3
  call assert_notmatch('SimpleLineBreadcrumb', simpleline#ActiveStatusline())
  call assert_false(exists('*simpletreesitter#BreadcrumbParts'))
endif
runtime plugin/simpletreesitter.vim
let s:refreshes = []
autocmd User SimpleTreeSitterSymbolsChanged call add(s:refreshes, simpletreesitter#SymbolSnapshot(bufnr()))

function! s:Expect(parts) abort
  for i in range(300)
    if simpletreesitter#BreadcrumbParts() ==# a:parts
      return
    endif
    sleep 10m
  endfor
  throw 'Expected ' .. string(a:parts) .. ', got ' .. string(simpletreesitter#BreadcrumbParts())
        \ .. ' ' .. execute('messages')
endfunction

function! s:State() abort
  let sid = getscriptinfo({'name': 'autoload/simpletreesitter.vim'})[0].sid
  return getscriptinfo({'sid': sid})[0].variables
endfunction

try
  call assert_false(simpletreesitter#SymbolSnapshot(bufnr()).available)
  call assert_false(simpletreesitter#core#IsRunning(), 'a cold snapshot must not launch the daemon')
  call setline(1, ['class 控制器:', '    def 读取(self):', '        name = 1',
        \ '        return name', '', '    def 更新(self):', '        return 2'])
  call cursor(3, 1)
  setfiletype python
  let s:source = win_getid()
  call s:Expect(['控制器', '读取'])
  let s:snapshot = simpletreesitter#SymbolSnapshot(bufnr())
  call assert_equal(s:snapshot, s:refreshes[-1], 'listeners see the new view')
  call assert_true(s:snapshot.available)
  call assert_false(s:snapshot.partial)
  call assert_equal(s:snapshot.total, len(s:snapshot.items))
  call assert_equal(['控制器', '读取'], map(copy(s:snapshot.items[:1]), 'v:val.name'))
  call assert_equal([2, 9, 'method', '控制器'], [s:snapshot.items[1].lnum,
        \ s:snapshot.items[1].column, s:snapshot.items[1].kind, s:snapshot.items[1].container_name])
  let s:snapshot.items[0].name = 'modified by client'
  let s:limited = simpletreesitter#SymbolSnapshot(bufnr(), 1)
  call assert_true(s:limited.partial)
  call assert_equal(s:snapshot.total, s:limited.total)
  call assert_equal(['控制器'], map(s:limited.items, 'v:val.name'))
  call assert_equal([], simpletreesitter#SymbolSnapshot(bufnr(), 0).items)
  call assert_equal([], simpletreesitter#SymbolSnapshot(bufnr() + 1000).items)
  let s:copy = simpletreesitter#BreadcrumbParts()
  call remove(s:copy, 0)
  call assert_equal(['控制器', '读取'], simpletreesitter#BreadcrumbParts())
  if s:with_line
    call assert_match('SimpleLineBreadcrumb# 控制器 > 读取 ', simpleline#ActiveStatusline())
  endif
  " No repeated timer or symbol request while moving inside one scope.
  let s:req = s:State().s_next_symbol_request_id
  call cursor(4, 1)
  doautocmd CursorMoved
  call assert_equal(['控制器', '读取'], simpletreesitter#BreadcrumbParts())
  call assert_equal(0, s:State().s_bc_timer)
  call assert_equal(s:req, s:State().s_next_symbol_request_id)
  split
  call cursor(7, 1)
  doautocmd CursorMoved
  call s:Expect(['控制器', '更新'])
  call assert_equal(['控制器', '读取'], simpletreesitter#BreadcrumbParts(s:source))
  if s:with_line
    call assert_match('控制器 > 更新', simpleline#ActiveStatusline())
    let g:statusline_winid = s:source
    call assert_match('控制器 > 读取', simpleline#ActiveStatusline())
    unlet g:statusline_winid
  endif
  close
  call cursor(5, 1)
  call assert_equal([], simpletreesitter#BreadcrumbParts(), 'left a method')
  doautocmd CursorMoved
  call s:Expect(['控制器'])
  call cursor(7, 1)
  call assert_equal([], simpletreesitter#BreadcrumbParts(), 'entered a child')
  doautocmd CursorMoved
  call s:Expect(['控制器', '更新'])

  " The changed text leaves all symbols and ranges identical. A protocol 7
  " unchanged response must make the cache visible under the new revision.
  let s:refreshes = []
  call setline(7, '        return 3')
  call assert_false(simpletreesitter#SymbolSnapshot(bufnr()).available, 'dirty cache')
  call assert_equal([], simpletreesitter#BreadcrumbParts())
  call assert_equal('', simpletreesitter#Breadcrumb())
  doautocmd TextChanged
  call s:Expect(['控制器', '更新'])
  call assert_true(s:refreshes[-1].available, 'unchanged payload at a new revision')
  call setline(6, '    def 写入(self):')
  doautocmd TextChanged
  call assert_equal([], simpletreesitter#BreadcrumbParts())
  call s:Expect(['控制器', '写入'])
  let b:simpletreesitter_disable = 1
  call assert_false(simpletreesitter#SymbolSnapshot(bufnr()).available)
  call assert_equal([], simpletreesitter#BreadcrumbParts())
  unlet b:simpletreesitter_disable
  let g:simpletreesitter_breadcrumb = 0
  call assert_equal([], simpletreesitter#BreadcrumbParts())
  let g:simpletreesitter_breadcrumb = 1
  setlocal filetype=rust
  call assert_false(simpletreesitter#SymbolSnapshot(bufnr()).available, 'different parser')
  call assert_equal([], simpletreesitter#BreadcrumbParts(), 'filetype change without changedtick')
  enew
  call assert_equal([], simpletreesitter#BreadcrumbParts(), 'same window, new file')
  call setline(1, ['struct User;', 'impl User {', '    fn greet(&self) {', '    }', '}'])
  call cursor(4, 1)
  setfiletype rust
  call s:Expect(['User', 'greet'])
  enew
  let g:simpletreesitter_symbols_view_margin = 5
  call setline(1, ['fn first() {} fn second() {}'] + repeat([''], 1000)
        \ + ['fn distant() {}'])
  call cursor(1, 4)
  setfiletype rust
  call s:Expect(['first'])
  call assert_true(simpletreesitter#SymbolSnapshot(bufnr()).partial, 'viewport is not the whole file')
  call cursor(1, 20)
  call assert_equal([], simpletreesitter#BreadcrumbParts(), 'horizontal movement left first()')
  doautocmd CursorMoved
  call s:Expect(['second'])
  let s:req = s:State().s_next_symbol_request_id
  call cursor(1002, 4)
  let s:before = [win_getid(), getcurpos(), getloclist(0), getqflist()]
  for i in range(50)
    call assert_equal([], simpletreesitter#BreadcrumbParts())
    call assert_true(simpletreesitter#SymbolSnapshot(bufnr()).partial)
  endfor
  call assert_equal(s:before, [win_getid(), getcurpos(), getloclist(0), getqflist()])
  call assert_equal(s:req, s:State().s_next_symbol_request_id, 'cache reads never request symbols')
  doautocmd CursorMoved
  call s:Expect(['distant'])
  call assert_equal('distant', simpletreesitter#SymbolSnapshot(bufnr()).items[-1].name)
  call assert_true(s:State().s_next_symbol_request_id > s:req)
  " A dense file must not exhaust the scan cap before reaching the cursor.
  enew
  let g:simpletreesitter_symbols_view_margin = 10000
  let g:simpletreesitter_outline_scan_max_items = 40
  let g:simpletreesitter_outline_max_items = 20
  call setline(1, map(range(1, 1000), {_, n -> 'fn method_' .. n .. '() {}'}))
  call cursor(800, 4)
  setfiletype rust
  call s:Expect(['method_800'])
  call cursor(900, 4)
  doautocmd CursorMoved
  call s:Expect(['method_900'])

  " Focus the inspector before sync has acknowledged the edit. The original
  " source viewport stays eligible, even when the panel is on its first row.
  let s:buf = bufnr()
  call setline(900, 'fn updated() {}')
  doautocmd TextChanged
  botright vnew
  setlocal buftype=nofile bufhidden=wipe filetype=vimrcinspector
  let t:vimrc_inspector = {'win': win_getid(), 'buf': bufnr(), 'source': s:source}
  for i in range(250)
    if simpletreesitter#SymbolSnapshot(s:buf).available
      break
    endif
    sleep 10m
  endfor
  call assert_equal(t:vimrc_inspector.win, win_getid())
  call assert_true(index(map(simpletreesitter#SymbolSnapshot(s:buf).items, 'v:val.name'), 'updated') >= 0)
  call assert_false(simpletreesitter#SymbolSnapshot(bufnr()).available)
  let g:simpletreesitter_breadcrumb = 0
  let s:req = s:State().s_next_symbol_request_id
  call setbufline(s:buf, 900, 'fn disabled() {}')
  call simpletreesitter#OnBufEvent(s:buf)
  sleep 180m
  call assert_equal(s:req, s:State().s_next_symbol_request_id, 'inspector does not enable breadcrumbs')
  unlet t:vimrc_inspector
  close
  TsHlDisable
  call assert_false(simpletreesitter#SymbolSnapshot(bufnr()).available)
  call assert_equal([], simpletreesitter#BreadcrumbParts())
  if s:with_line
    call assert_notmatch('SimpleLineBreadcrumb', simpleline#ActiveStatusline())
  endif
finally
  call simpletreesitter#Disable()
  if s:with_line
    SimpleLineDisable
  endif
endtry
if !empty(v:errors)
  for error in v:errors
    echomsg error
  endfor
  cquit
endif
qall!
