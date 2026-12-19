" SimpleRemote integration: virtual workspaces search without a local mount or
" a second simplefinder-daemon on the target.
"
" SimpleRemote itself is never on the runtimepath here.  Its public surface --
" g:simpleremote_workspace, g:simpleremote_event, the User events and the
" g:SimpleRemote* functions -- is faked below, so what is on trial is what
" SimpleFinder does with that contract.
"
" Run: vim -Nu NONE -n -i NONE -es -S tests/vim_remote.vim

set nocompatible
set nomore
set columns=160 lines=50

let s:repo = fnamemodify(expand('<sfile>'), ':p:h:h')
call delete('/tmp/simplefinder-remote-errors.log')
let s:first = tempname()
let s:second = tempname()
let s:grep_shim_dir = tempname()
call mkdir(s:first .. '/src', 'p')
call mkdir(s:second, 'p')
call mkdir(s:grep_shim_dir, 'p')
let s:real_grep = exepath('grep')
call writefile([
      \ '#!/bin/sh',
      \ 'for arg do',
      \ '  [ "$arg" != "-Z" ] || exit 91',
      \ 'done',
      \ 'exec ' .. shellescape(s:real_grep) .. ' "$@"',
      \ ], s:grep_shim_dir .. '/grep')
call setfperm(s:grep_shim_dir .. '/grep', 'rwxr-xr-x')
call writefile(['fn alpha() {}', 'needle remote'], s:first .. '/src/alpha.rs')
call writefile(repeat(['padding'], 36) + ['甲乙 finder-jump-target'], s:first .. '/src/cold.txt')
call writefile(['project one'], s:first .. '/README.md')
call writefile(['beta workspace'], s:second .. '/beta.txt')
let s:unicode_name = "\u540d\u5b57.txt"
let s:newline_name = "line\nbreak.txt"
let s:colon_name = 'foo:123:bar.txt'
call writefile(['unicode remote path'], s:first .. '/' .. s:unicode_name)
call writefile(['special-newline-token'], s:first .. '/' .. s:newline_name)
call writefile(['special-colon-token'], s:first .. '/' .. s:colon_name)
" Two remote CSVs for the bounded-preview section: one past any preview limit
" the test sets, one inside it.
call writefile([repeat('x', 400), repeat('y', 400)], s:first .. '/big.csv')
call writefile(['small remote csv'], s:first .. '/small.csv')

let g:simpleremote_workspace = {
      \ 'id': 1, 'kind': 'ssh', 'target': 'fixture-target',
      \ 'root': s:first, 'tree_root': s:first, 'local_root': '', 'mode': 'virtual'}
let g:simpleremote_status = 'ssh:fixture-target'
let g:remote_preview_reads = 0
let g:remote_shell_calls = 0
let g:remote_grep_shim = ''

" The workspace root, or its projection when there is one: the fixture has no
" real remote host, so the "remote" scripts run in the local directory that
" plays that part.
function! s:ShellRoot() abort
  let l:ws = g:simpleremote_workspace
  return empty(get(l:ws, 'local_root', '')) ? l:ws.root : l:ws.local_root
endfunction

" Like the real thing, an empty argv when no workspace is ready.
function! g:SimpleRemoteShellCommand(command) abort
  if !exists('g:simpleremote_workspace')
    return []
  endif
  if get(g:, 'remote_slow_grep', 0)
        \ && a:command =~# 'SIMPLEFINDER_RG_JSON\|SIMPLEFINDER_GREP'
    let l:late = '{"type":"match","data":{"path":{"text":"zzz.txt"},"lines":{"text":"late needle"},"line_number":"1","submatches":[]}}'
    let l:early = '{"type":"match","data":{"path":{"text":"aaa.txt"},"lines":{"text":"early needle"},"line_number":1,"submatches":[]}}'
    return ['sh', '-c', "printf '%s\\n' SIMPLEFINDER_RG_JSON; printf '%s\\n' "
          \ .. shellescape(l:late) .. '; sleep 0.35; printf ''%s\n'' '
          \ .. shellescape(l:early)]
  endif
  let g:remote_shell_calls += 1
  let g:remote_last_script = a:command
  let l:command = get(g:, 'remote_force_no_rg', 0)
        \ ? substitute(a:command, 'command -v rg >/dev/null 2>&1', 'false', 'g')
        \ : a:command
  let l:prefix = empty(g:remote_grep_shim) ? ''
        \ : 'export PATH=' .. shellescape(g:remote_grep_shim) .. ':"$PATH"; '
  return ['sh', '-c', 'cd ' .. shellescape(s:ShellRoot()) .. ' && '
        \ .. l:prefix .. l:command]
endfunction

function! s:DeliverRead(Callback, ok, body, timer) abort
  call call(a:Callback, [a:ok, a:body])
endfunction

function! g:SimpleRemoteReadFile(path, Callback) abort
  let g:remote_preview_reads += 1
  let l:path = substitute(a:path, '^remote://', '', '')
  let l:root = g:simpleremote_workspace.root
  if l:path !~# '^' .. escape(l:root, '\') .. '\%(/\|$\)'
    call timer_start(0, function('s:DeliverRead', [a:Callback, 0, 'outside workspace']))
    return -1
  endif
  let l:body = join(readfile(l:path, 'b'), "\n") .. "\n"
  call timer_start(0, function('s:DeliverRead', [a:Callback, 1, l:body]))
  return 1
endfunction

function! g:SimpleRemoteRemotePath(local) abort
  return a:local
endfunction

" What SimpleRemote does with a tree root, in both of its configurations.
"
" With g:simpleremote_sync_tree_root on, the workspace itself moves: the
" switch is queued, and then Disconnected (reason 'reconnect'), Connecting and
" Connected fire with g:simpleremote_workspace unlet in between.  The switch
" stays parked in g:remote_switch_pending until the test finishes it with
" s:FinishSwitch(), so the gap can be observed.  With sync off, only tree_root
" moves and SimpleRemoteTreeRootChanged fires.
function! g:SimpleRemoteTreeSetRoot(path) abort
  if !exists('g:simpleremote_workspace')
    return 0
  endif
  if !get(g:, 'simpleremote_sync_tree_root', 1)
    let g:simpleremote_workspace.tree_root = a:path
    let g:simpleremote_event = {'event': 'SimpleRemoteTreeRootChanged',
          \ 'root': a:path, 'workspace': g:simpleremote_workspace.root,
          \ 'mode': g:simpleremote_workspace.mode, 'status': 'ssh:fixture-target',
          \ 'time': localtime()}
    doautocmd <nomodeline> User SimpleRemoteTreeRootChanged
    return 1
  endif
  let g:remote_switch_pending = a:path
  call timer_start(0, function('s:BeginSwitch'))
  return 1
endfunction

" SimpleRemote clears its globals -- g:simpleremote_status included -- before
" it emits Disconnected, and only then sets 'connecting kind:target' and emits
" Connecting.  The fixture reproduces that order, because the status is how
" SimpleFinder tells a switch in flight from one that was abandoned.
function! s:BeginSwitch(timer) abort
  let s:switch_saved = copy(g:simpleremote_workspace)
  unlet g:simpleremote_workspace
  let g:simpleremote_status = 'disconnected'
  let g:simpleremote_event = {'event': 'SimpleRemoteDisconnected',
        \ 'reason': 'reconnect', 'status': 'disconnected', 'time': localtime()}
  doautocmd <nomodeline> User SimpleRemoteDisconnected
  let g:simpleremote_status = 'connecting ssh:fixture-target'
  let g:simpleremote_event = {'event': 'SimpleRemoteConnecting',
        \ 'kind': s:switch_saved.kind, 'target': s:switch_saved.target,
        \ 'root': g:remote_switch_pending, 'status': 'connecting ssh:fixture-target',
        \ 'time': localtime()}
  doautocmd <nomodeline> User SimpleRemoteConnecting
  let g:remote_switch_connecting = 1
endfunction

function! s:FinishSwitch() abort
  let l:ws = s:switch_saved
  let l:ws.root = g:remote_switch_pending
  let l:ws.tree_root = g:remote_switch_pending
  let l:ws.id += 1
  let g:simpleremote_workspace = l:ws
  let g:simpleremote_status = 'ssh:fixture-target'
  let g:simpleremote_event = {'event': 'SimpleRemoteConnected',
        \ 'status': 'ssh:fixture-target', 'time': localtime()}
  doautocmd <nomodeline> User SimpleRemoteConnected
  unlet g:remote_switch_pending
  let g:remote_switch_connecting = 0
endfunction

function! s:ReadRemoteBuffer() abort
  let l:path = substitute(expand('<amatch>'), '^remote://', '', '')
  setlocal buftype=acwrite bufhidden=hide noswapfile
  if l:path =~# '/cold.txt$' && get(g:, 'remote_defer_cold_read', 0)
    let b:vimrc_remote_read = {'generation': g:simpleremote_workspace.id}
    return
  endif
  silent %delete _
  call setline(1, readfile(l:path))
  setlocal nomodified
endfunction

function! s:FinishColdRead(buf, snapshot) abort
  let l:path = s:first .. '/src/cold.txt'
  call setbufline(a:buf, 1, readfile(l:path))
  call setbufvar(a:buf, 'vimrc_remote_read', {})
  call setbufvar(a:buf, '&modified', 0)
  let g:simpleremote_event = {'type': 'buffer-read', 'bufnr': a:buf,
        \ 'path': l:path, 'workspace': a:snapshot}
  doautocmd <nomodeline> User SimpleRemoteBufferRead
endfunction

augroup SimpleFinderRemoteFixture
  autocmd!
  autocmd BufReadCmd remote://* call s:ReadRemoteBuffer()
augroup END

let g:simplefinder_preview = 0
let g:simplefinder_position = 'left'
let g:simplefinder_close_on_select = 1
let g:simplefinder_debounce_ms = 0
let g:simplefinder_panel_width = 90
execute 'set runtimepath^=' .. fnameescape(s:repo)
runtime plugin/simplefinder.vim

function! s:Panel() abort
  let l:buf = bufnr('SimpleFinder')
  return l:buf > 0 ? join(getbufline(l:buf, 1, '$'), "\n") : ''
endfunction

function! s:WaitFor(Condition, label) abort
  for l:attempt in range(300)
    if call(a:Condition, [])
      return 1
    endif
    sleep 10m
  endfor
  call assert_true(0, 'timeout: ' .. a:label .. ' panel=' .. s:Panel())
  return 0
endfunction

function! s:SearchDone(needle) abort
  let l:text = s:Panel()
  return l:text =~# a:needle && l:text !~# 'searching…'
endfunction

function! s:CursorRow() abort
  for l:line in getbufline(bufnr('SimpleFinder'), 4, '$')
    if l:line =~# '^▸'
      return l:line
    endif
  endfor
  return ''
endfunction

" The health report, read from its buffer and closed again.
function! s:HealthLines() abort
  SimpleFinderHealth
  let l:lines = getline(1, '$')
  bwipeout!
  return l:lines
endfunction

" File enumeration crosses the transport and keeps fuzzy matching local.
call simplefinder#Files('remote://' .. s:first .. '/src/alpha.rs')
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'remote file search')
call assert_match('src/alpha.rs', s:CursorRow())
call assert_match('\[ssh:fixture-target\]', s:Panel())
call assert_false(simplefinder#core#IsRunning(),
      \ 'a virtual remote search must not start the local finder daemon')
call feedkeys("\<Esc>", 'xt')

" A virtual result previews through SimpleRemoteReadFile and opens through the
" remote:// BufReadCmd boundary.
let g:simplefinder_preview = 1
call simplefinder#Files(s:first .. '/src/alpha.rs:2:4')
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'preview file search')
call s:WaitFor({-> g:remote_preview_reads > 0}, 'remote preview read')
call s:WaitFor({-> !empty(popup_list())
      \ && join(getbufline(winbufnr(popup_list()[0]), 1, '$'), "\n") =~# 'fn alpha'},
      \ 'remote preview contents')
call feedkeys("\<CR>", 'xt')
call assert_equal('remote://' .. s:first .. '/src/alpha.rs', bufname())
call assert_equal('needle remote', getline(2))
call assert_equal('acwrite', &buftype, 'the fixture opens remote files like SimpleRemote does')
call assert_equal([2, 4], getcurpos()[1:2], "remote file query retained its location")

" A second host can have exactly the same absolute path. Its results must
" not open or preview the previous connection's buffer or export its number.
let b:vimrc_remote = {'generation': 0, 'path': s:first .. '/src/alpha.rs'}
call setline(1, 'private-other-host')
let s:before_qf = getqflist()
SimpleFinderFiles alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'same name on another connection')
call s:WaitFor({-> !empty(popup_list())
      \ && join(getbufline(winbufnr(popup_list()[0]), 1, '$'), "\n") =~# 'fn alpha'},
      \ 'preview ignores the older connection')
call feedkeys("\<C-q>", 'xt')
call assert_equal('SimpleFinder', bufname())
call assert_equal(s:before_qf, getqflist())
call feedkeys("\<CR>", 'xt')
call assert_equal('SimpleFinder', bufname())
call feedkeys("\<Esc>", 'xt')
call assert_equal('private-other-host', getline(1))
call setline(1, 'fn alpha() {}')
setlocal nomodified
unlet b:vimrc_remote

" ── Bounded preview: a remote file is never pulled whole to be refused ──
"
" The preview limit is enforced after the body arrives, and a remote file has
" no size to measure beforehand.  A 150MB CSV in the workspace therefore
" crossed the transport in full only to be answered with "file too large",
" and the read timed out first.  With a remote exec available the body is
" fetched one byte past the limit instead; the read API stays the fallback
" for a SimpleRemote too old to have one, which is what the preview above
" exercised.
let g:remote_exec_calls = []
function! g:SimpleRemoteExecute(command, Callback) abort
  call add(g:remote_exec_calls, a:command)
  let l:root = g:simpleremote_workspace.root
  let l:output = system('cd ' .. shellescape(l:root) .. ' && ' .. a:command)
  call timer_start(0, function('s:DeliverRead',
        \ [a:Callback, v:shell_error == 0, l:output]))
  return 1
endfunction

let s:reads_before = g:remote_preview_reads
let g:simplefinder_preview_max_bytes = 512
SimpleFinderFiles big.csv
call s:WaitFor({-> s:SearchDone('big.csv')}, 'oversized preview search')
call s:WaitFor({-> !empty(popup_list())
      \ && join(getbufline(winbufnr(popup_list()[0]), 1, '$'), "\n")
      \   =~# 'file too large to preview'},
      \ 'oversized remote preview refused')
call assert_equal(s:reads_before, g:remote_preview_reads,
      \ 'the whole file was pulled across to be refused')
call assert_true(!empty(g:remote_exec_calls)
      \ && g:remote_exec_calls[-1] =~# 'head -c 513 ',
      \ 'preview did not bound its fetch: ' .. string(g:remote_exec_calls))
call feedkeys("\<Esc>", 'xt')

" A file inside the limit still previews its contents through the same fetch.
SimpleFinderFiles small.csv
call s:WaitFor({-> s:SearchDone('small.csv')}, 'bounded preview search')
call s:WaitFor({-> !empty(popup_list())
      \ && join(getbufline(winbufnr(popup_list()[0]), 1, '$'), "\n")
      \   =~# 'small remote csv'}, 'bounded remote preview contents')
call assert_equal(s:reads_before, g:remote_preview_reads,
      \ 'a bounded preview must not fall back to the whole-file read')
call feedkeys("\<Esc>", 'xt')
unlet g:simplefinder_preview_max_bytes
delfunction g:SimpleRemoteExecute

" ── Buffers: the remote file just opened is a buffer like any other ──
"
" SimpleRemote gives remote:// buffers 'buftype' acwrite so saves go through
" its BufWriteCmd; the buffers source used to drop every buffer with a
" 'buftype', and with it every open remote file.
let g:simplefinder_preview = 0
let s:remote_alpha = bufnr('%')
SimpleFinderBuffers
call assert_match('remote://' .. s:first .. '/src/alpha.rs',
      \ s:Panel(), 'an open remote:// buffer is listed by name')
call assert_match('src/alpha\.rs \[remote\]', s:Panel(), 'and marked as remote')
call feedkeys('alpha', 'xt')
call s:WaitFor({-> s:Panel() =~# 'src/alpha.rs'}, 'buffers filter keeps the remote row')
call feedkeys("\<CR>", 'xt')
call assert_equal(s:remote_alpha, bufnr('%'), '<CR> switches to the remote buffer')

" ── Recent files: remote:// buffers count as visited ──
"
" The remote buffer entered above was tracked on BufEnter (the fixture sets
" 'buftype' acwrite synchronously; SimpleRemote sets it when the asynchronous
" fill lands, and announces that with SimpleRemoteBufferRead, which is the
" other way in).  README.md is "read" through the event alone, without a
" window ever showing it.
let g:simpleremote_event = {'event': 'SimpleRemoteBufferRead', 'type': 'buffer-read',
      \ 'bufnr': 0, 'path': s:first .. '/README.md',
      \ 'workspace': copy(g:simpleremote_workspace),
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteBufferRead
" A local file visited afterwards is the most recent thing of all -- and still
" sorts after the workspace's own files while the workspace is active.
execute 'edit ' .. fnameescape(s:second .. '/beta.txt')
SimpleFinderRecent
let s:recent_rows = filter(split(s:Panel(), "\n"), 'v:val =~# "remote://\\|beta.txt"')
call assert_equal(3, len(s:recent_rows), 'two remote entries and one local: ' .. string(s:recent_rows))
call assert_match('remote://' .. s:first .. '/README.md', s:recent_rows[0],
      \ 'the file read most recently through the event leads')
call assert_match('remote://' .. s:first .. '/src/alpha.rs', s:recent_rows[1],
      \ 'the buffer entered before it follows')
call assert_match('beta.txt', s:recent_rows[2],
      \ 'a local file sorts after the workspace files while a workspace is active')
call feedkeys("\<CR>", 'xt')
call assert_equal('remote://' .. s:first .. '/README.md', bufname(),
      \ 'a recent remote entry opens through the remote:// boundary')
call assert_equal('project one', getline(1))

" Without a workspace the same list keeps its remote entries, in plain
" recency order.
let s:saved_workspace = copy(g:simpleremote_workspace)
unlet g:simpleremote_workspace
execute 'edit ' .. fnameescape(s:second .. '/beta.txt')
SimpleFinderRecent
let s:recent_rows = filter(split(s:Panel(), "\n"), 'v:val =~# "remote://\\|beta.txt"')
call assert_match('beta.txt', s:recent_rows[0], 'no workspace: plain recency order')
call assert_match('remote://' .. s:first .. '/README.md', s:recent_rows[1],
      \ 'remote:// entries are kept without a filereadable() check')
call feedkeys("\<Esc>", 'xt')
let g:simpleremote_workspace = s:saved_workspace

" The no-rg file fallback is NUL-framed before it crosses Vim's line-oriented
" channel. UTF-8 and an embedded newline must both remain the actual filename,
" not Git C quoting or two unrelated result rows. Keep this after the recent-
" files assertions above: opening these fixtures intentionally adds them to
" the editor's recent list.
if executable('git')
  " Make Files take its Git fallback, whose default C quoting used to expose
  " the literal octal spelling of this Unicode name. On a host without Git the
  " same assertions cover find -print0 instead.
  call system('git -C ' .. shellescape(s:first) .. ' init -q')
endif
let g:remote_force_no_rg = 1
let g:simplefinder_hidden = 1
execute 'SimpleFinderFiles ' .. s:unicode_name
call s:WaitFor({-> s:SearchDone(s:unicode_name)}, 'remote fallback Unicode file')
call feedkeys("\<CR>", 'xt')
call assert_equal('remote://' .. s:first .. '/' .. s:unicode_name, bufname())
call assert_equal('unicode remote path', getline(1))

SimpleFinderFiles break.txt
call s:WaitFor({-> s:SearchDone('break.txt')}, 'remote fallback newline file')
call feedkeys("\<CR>", 'xt')
call assert_equal('remote://' .. s:first .. '/' .. s:newline_name, bufname())
call assert_equal('special-newline-token', getline(1))
let g:remote_force_no_rg = 0
let g:simplefinder_hidden = 0

" Grep-derived entry points share the same transport and path resolution.
SimpleFinderIGrep needle
call s:WaitFor({-> s:SearchDone('src/alpha.rs:2:')}, 'remote interactive grep')
call feedkeys("\<C-q>", 'xt')
let s:qf = getqflist()
call assert_equal(1, len(s:qf))
call assert_equal('remote://' .. s:first .. '/src/alpha.rs',
      \ bufname(s:qf[0].bufnr), 'remote grep exports a remote:// quickfix item')
cclose

" A cold remote grep hit must not clamp its requested jump to the empty
" placeholder. An explicit fixture barrier separates Return from file read.
if executable('rg')
  let g:remote_defer_cold_read = 1
  let s:cold_uri = 'remote://' .. s:first .. '/src/cold.txt'
  SimpleFinderIGrep finder-jump-target
  call s:WaitFor({-> s:SearchDone('src/cold.txt:37:')}, 'cold remote grep')
  call feedkeys("\<CR>", 'xt')
  call assert_equal(s:cold_uri, bufname())
  call assert_equal(1, line('$'), 'cold file has not arrived')
  call s:FinishColdRead(bufnr(), copy(g:simpleremote_workspace))
  call assert_equal([37, 8], [line('.'), col('.')], 'cold remote grep byte position')

  " A previously filled buffer still jumps synchronously, without a read event.
  let g:remote_defer_cold_read = 0
  normal! gg
  SimpleFinderIGrep finder-jump-target
  call s:WaitFor({-> s:SearchDone('src/cold.txt:37:')}, 'loaded remote grep')
  call feedkeys("\<CR>", 'xt')
  call assert_equal([37, 8], [line('.'), col('.')], 'already loaded remote result')

  " The same cold-read guard applies to ranges handed to SimpleMulti.
  let s:multi = tempname()
  call mkdir(s:multi .. '/autoload', 'p')
  call writefile(['function! simplemulti#SelectRanges(rows) abort',
        \ '  let g:selected = deepcopy(a:rows)', '  return v:true', 'endfunction'],
        \ s:multi .. '/autoload/simplemulti.vim')
  execute 'source ' .. fnameescape(s:multi .. '/autoload/simplemulti.vim')
  call delete(s:multi, 'rf')
  let g:selected = []
  let g:remote_defer_cold_read = 1
  bwipeout!
  SimpleFinderIGrep finder-jump-target
  call s:WaitFor({-> s:SearchDone('src/cold.txt:37:')}, 'cold selection')
  call feedkeys("\<C-b>", 'xt')
  call assert_equal(s:cold_uri, bufname())
  call assert_equal([], g:selected)
  call s:FinishColdRead(bufnr(), copy(g:simpleremote_workspace))
  call assert_equal([{'lnum': 37, 'col': 8, 'length': 18}], g:selected)

  " Even identical matching bytes cannot validate a retargeted or stale URI.
  for s:binding in [{'generation': 0, 'path': s:first .. '/src/cold.txt'},
        \ {'generation': g:simpleremote_workspace.id, 'path': s:first .. '/src/other.txt'}]
    let b:vimrc_remote = s:binding
    let g:selected = []
    SimpleFinderIGrep finder-jump-target
    call s:WaitFor({-> s:SearchDone('src/cold.txt:37:')}, 'stale remote selection')
    call feedkeys("\<C-b>", 'xt')
    call assert_equal([], g:selected, 'a stale remote match is not selectable')
    call assert_equal('SimpleFinder', bufname())
    call feedkeys("\<Esc>", 'xt')
    unlet b:vimrc_remote
  endfor

  " An old read must not move the cursor or switch focus after the user leaves
  " the destination window. Returning later does not replay that old jump.
  let g:remote_defer_cold_read = 1
  bwipeout!
  SimpleFinderIGrep finder-jump-target
  call s:WaitFor({-> s:SearchDone('src/cold.txt:37:')}, 'remote grep window guard')
  call feedkeys("\<CR>", 'xt')
  let s:landing_win = win_getid()
  let s:cold_buf = bufnr()
  new
  let s:other_win = win_getid()
  call s:FinishColdRead(s:cold_buf, copy(g:simpleremote_workspace))
  call assert_equal(s:other_win, win_getid(), 'late read must not steal focus')
  call win_gotoid(s:landing_win)
  call assert_equal(1, line('.'), 'late read must not jump a different window')
  call s:FinishColdRead(s:cold_buf, copy(g:simpleremote_workspace))
  call assert_equal(1, line('.'), 'leaving cancels the pending jump permanently')
  bwipeout!
  let g:remote_defer_cold_read = 0
endif

" Targets without ripgrep still retain a functional grep path.
let g:remote_force_no_rg = 1
let g:remote_grep_shim = s:grep_shim_dir
SimpleFinderGrep remote
call s:WaitFor({-> s:SearchDone('src/alpha.rs:2:')}, 'remote grep fallback')
if exists('*simplemulti#SelectRanges')
  let g:selected = []
  call feedkeys("\<C-b>", 'xt')
  call assert_equal('SimpleFinder', bufname())
  call assert_equal([], g:selected, 'a grep without positions cannot offer a selection')
endif
call feedkeys("\<Esc>", 'xt')

" The per-file fallback wrapper separates the filename from line:text with a
" NUL before the whole stream is hex encoded. A `:digits:` segment and a
" newline in a filename therefore remain paths rather than becoming a fake
" line number or a second record. The PATH shim above rejects GNU grep -Z, so
" this also pins the BusyBox/BSD-compatible path.
SimpleFinderGrep special-colon-token
call s:WaitFor({-> s:SearchDone('foo:123:bar.txt:1:')},
      \ 'remote grep fallback colon path')
call feedkeys("\<C-q>", 'xt')
let s:qf = getqflist()
call assert_equal(1, len(s:qf))
call assert_equal('remote://' .. s:first .. '/' .. s:colon_name,
      \ bufname(s:qf[0].bufnr), 'fallback grep keeps :digits: in the path')
cclose

SimpleFinderGrep special-newline-token
call s:WaitFor({-> s:SearchDone('break.txt:1:')},
      \ 'remote grep fallback newline path')
call feedkeys("\<C-q>", 'xt')
let s:qf = getqflist()
call assert_equal(1, len(s:qf))
call assert_equal('remote://' .. s:first .. '/' .. s:newline_name,
      \ bufname(s:qf[0].bufnr), 'fallback grep keeps newline in the path')
cclose
let g:remote_force_no_rg = 0
let g:remote_grep_shim = ''

setfiletype rust
SimpleFinderSymbols alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs:1:')}, 'remote symbol search')
call feedkeys("\<Esc>", 'xt')

" Git files also execute on the target rather than inspecting the local cwd.
if executable('git')
  call system('git -C ' .. shellescape(s:first) .. ' init -q')
  call system('git -C ' .. shellescape(s:first) .. ' add -A')
  SimpleFinderGitFiles
  call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'remote git files')
  call assert_match(s:unicode_name, s:Panel(),
        \ 'remote git files keeps a Unicode path readable')
  call assert_match('break.txt', s:Panel(),
        \ 'remote git files keeps an embedded-newline path in one item')
  call feedkeys("\<Esc>", 'xt')
  call simplefinder#GitFiles('remote://' .. s:first .. '/src/alpha.rs:2:4')
  call s:WaitFor({-> s:SearchDone('1 result\>')}, 'remote Git path and position')
  call assert_match('src/alpha.rs:2:4', s:CursorRow())
  call feedkeys("\<Esc>", 'xt')
endif

" ── The transport kind is not an allowlist ──
"
" Everything crosses through g:SimpleRemoteShellCommand(), so a kind this
" plugin has never heard of works like ssh; only an empty one is refused.
let g:simpleremote_workspace.kind = 'podman'
SimpleFinderFiles alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'unknown transport kind still searches')
call assert_match('\[podman:fixture-target\]', s:Panel())
call feedkeys("\<Esc>", 'xt')
let g:simpleremote_workspace.kind = 'ssh'

" ── Health names the workspace, the engine, the runtime and the API ──
let g:simpleremote_workspace.runtime = '/opt/simpleremote/lib/simpleremote-daemon'
let g:simpleremote_workspace.protocol = 'json'
let s:health = join(s:HealthLines(), "\n")
call assert_match('\[INFO\] remote workspace: ssh:fixture-target:' .. s:first .. ' (mode virtual)',
      \ s:health)
call assert_match('\[INFO\] remote search: through the SimpleRemote transport in ' .. s:first,
      \ s:health)
call assert_match('\[INFO\] remote transport: /opt/simpleremote/lib/simpleremote-daemon (protocol json)',
      \ s:health)
call assert_match('\[OK\] SimpleRemote API: .*g:SimpleRemoteShellCommand.*present', s:health)
call assert_match('\[INFO\] remote workspace picker: unavailable, missing g:SimpleRemoteRecentWorkspaces',
      \ s:health, 'the picker API is reported on its own, not as a fault of the workspace')
unlet g:simpleremote_workspace.runtime
unlet g:simpleremote_workspace.protocol
let s:health = join(s:HealthLines(), "\n")
call assert_match('\[INFO\] remote transport: ssh/docker fallback', s:health)

" ── Health does not name an API that was never installed ──
"
" With no workspace and not one of the picker functions defined, SimpleRemote
" is simply absent -- which is the case for most users -- and three unfamiliar
" function names in a report meant to be pasted into a bug report send its
" reader down a blind alley.  A partially present API is a different thing:
" something is installed and the missing half is worth naming.
let s:saved_workspace = copy(g:simpleremote_workspace)
let s:saved_status = g:simpleremote_status
unlet g:simpleremote_workspace
unlet g:simpleremote_status
let s:health = join(s:HealthLines(), "\n")
call assert_match('remote workspace: inactive (no SimpleRemote workspace)', s:health)
call assert_notmatch('remote workspace picker', s:health,
      \ 'no workspace and no picker API at all: SimpleRemote is not installed')
function! g:SimpleRemoteRecentWorkspaces(...) abort
  return []
endfunction
let s:health = join(s:HealthLines(), "\n")
call assert_match('remote workspace picker: unavailable, missing '
      \ .. 'g:SimpleRemoteProfiles, g:SimpleRemoteOpenWorkspace', s:health,
      \ 'half an API is an installed SimpleRemote with the rest missing')
delfunction g:SimpleRemoteRecentWorkspaces
let g:simpleremote_workspace = s:saved_workspace
let g:simpleremote_status = s:saved_status

" ── Tree root without workspace sync: the finder follows the tree ──
"
" With g:simpleremote_sync_tree_root = 0 re-rooting the tree does not
" reconnect; only tree_root moves and SimpleRemoteTreeRootChanged fires.
" Searches then run there: the script enters the subdirectory, results are
" relative to it and resolve back to absolute remote paths.
let g:simpleremote_sync_tree_root = 0
SimpleFinderFiles
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'workspace-wide listing before re-root')
let s:said = execute('call simplefinder#ProjectRoot(s:first .. "/src")')
call assert_match('remote search root: ' .. s:first .. '/src (workspace root ' .. s:first .. ')',
      \ s:said, 'the message says which root moved')
call assert_equal(s:first, g:simpleremote_workspace.root, 'the workspace root did not move')
call s:WaitFor({-> s:SearchDone('alpha.rs') && s:Panel() !~# 'src/alpha.rs'},
      \ 'the live panel follows the tree root')
call assert_match("cd 'src' && ", g:remote_last_script, 'the script enters the subdirectory')
call assert_notmatch('README.md', s:Panel(), 'files above the tree root are not listed')
call feedkeys("\<CR>", 'xt')
call assert_equal('remote://' .. s:first .. '/src/alpha.rs', bufname(),
      \ 'a result relative to the tree root resolves against it')
let s:health = join(s:HealthLines(), "\n")
call assert_match('\[INFO\] remote tree root: ' .. s:first .. '/src (searches run there',
      \ s:health)
call assert_match('remote search: through the SimpleRemote transport in ' .. s:first .. '/src',
      \ s:health)

" A tree root outside the workspace is not followed, and says so.
let s:said = execute('call simplefinder#ProjectRoot(s:second)')
call assert_match('outside the workspace root', s:said)
call assert_match('searches stay in ' .. s:first, s:said)
SimpleFinderFiles
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'an outside tree root falls back to the workspace')
call feedkeys("\<Esc>", 'xt')

" Back to the root: the same event, the whole workspace again.
call simplefinder#ProjectRoot(s:first)
call assert_equal(s:first, g:simpleremote_workspace.tree_root)
unlet g:simpleremote_sync_tree_root

" With sync on, tree_root only ever differs during a view-only reveal, and a
" reveal must not narrow the search: the panel keeps its listing and does not
" restart it.
SimpleFinderFiles
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'listing before a reveal')
let s:calls = g:remote_shell_calls
let g:simpleremote_workspace.tree_root = s:first .. '/src'
let g:simpleremote_event = {'event': 'SimpleRemoteTreeRootChanged',
      \ 'root': s:first .. '/src', 'workspace': s:first, 'mode': 'virtual',
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteTreeRootChanged
sleep 50m
call assert_equal(s:calls, g:remote_shell_calls, 'a view-only reveal does not restart the search')
call assert_match('src/alpha.rs', s:Panel())
call feedkeys("\<Esc>", 'xt')
let g:simpleremote_workspace.tree_root = s:first

" ── Pinning the finder root is a workspace switch ──
"
" With tree-root sync on, :SimpleFinderRoot {dir} asks SimpleRemote to move
" the workspace, which reconnects: Disconnected (reason 'reconnect'),
" Connecting, Connected, with no workspace published in between.  The panel
" must read that as a switch in progress, not as a disconnection.
SimpleFinderFiles
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'first workspace listing')
let g:remote_switch_connecting = 0
call simplefinder#ProjectRoot(s:second)
call s:WaitFor({-> g:remote_switch_connecting}, 'the switch reaches Connecting')
call assert_false(exists('g:simpleremote_workspace'), 'no workspace is published mid-switch')
call assert_match('searching…', s:Panel(), 'the panel waits for the new root')
call assert_notmatch('disconnected', s:Panel(), 'a switch is not a disconnection')
call assert_match('\[ssh:fixture-target\]', s:Panel(), 'the host stays in the title')
" Typing during the gap: SimpleRemote has no argv to give yet, and the panel
" still says searching rather than "transport unavailable".
call feedkeys('alp', 'xt')
sleep 50m
call assert_match('searching…', s:Panel(), 'a search raised mid-switch waits too')
call assert_notmatch('unavailable', s:Panel())
" A panel opened during the gap follows the connection being replaced too,
" instead of searching whatever the local cwd happens to be; and the root
" cannot be pinned locally while there is no workspace to re-root.
call feedkeys("\<Esc>", 'xt')
SimpleFinderFiles
sleep 50m
call assert_match('Searching…', s:Panel(), 'a panel opened mid-switch waits for the new root')
call assert_match('\[ssh:fixture-target\]', s:Panel())
call assert_false(simplefinder#core#IsRunning(),
      \ 'no local search is started during a workspace switch')
let s:said = execute('call simplefinder#ProjectRoot()')
call assert_match('root: ' .. s:first, s:said,
      \ 'mid-switch the project root is still the workspace being replaced, '
      \ .. 'not the local cwd')
let s:said = execute('call simplefinder#ProjectRoot(s:first)')
call assert_match('switching workspaces', s:said)
call assert_equal('', get(g:, 'simplefinder_root', ''), 'no local root is pinned mid-switch')
call s:FinishSwitch()
call assert_equal(s:second, g:simpleremote_workspace.root)
call s:WaitFor({-> s:SearchDone('beta.txt')}, 'finder follows remote root switch')
call assert_notmatch('src/alpha.rs', s:Panel())

" A real disconnect (any reason but 'reconnect') is still reported, and the
" panel resumes when the workspace comes back.
let s:saved_workspace = copy(g:simpleremote_workspace)
unlet g:simpleremote_workspace
let g:simpleremote_status = 'disconnected'
let g:simpleremote_event = {'event': 'SimpleRemoteDisconnected', 'reason': 'disconnect',
      \ 'status': 'disconnected', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteDisconnected
call assert_match('remote workspace disconnected', s:Panel())
let g:simpleremote_workspace = s:saved_workspace
let g:simpleremote_status = 'ssh:fixture-target'
let g:simpleremote_event = {'event': 'SimpleRemoteConnected',
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteConnected
call s:WaitFor({-> s:SearchDone('beta.txt')}, 'finder resumes after reconnect')
call feedkeys("\<Esc>", 'xt')

" ── A switch that never completes must not wedge the finder ──
"
" SimpleRemote emits Disconnected(reason 'reconnect') *before* it starts the
" new transport.  When job_start fails -- no ssh or docker binary, a target
" the transport refuses -- it clears its globals and returns without another
" event, so the Connecting and Connected that would end the switch never
" arrive.  Its status is back to 'disconnected' (an in-flight switch says
" 'connecting kind:target'), and that is what ends the switch here; otherwise
" every search for the rest of the session waits on `searching…`.
SimpleFinderFiles beta
call s:WaitFor({-> s:SearchDone('beta.txt')}, 'listing before the abandoned switch')
let s:saved_workspace = copy(g:simpleremote_workspace)
unlet g:simpleremote_workspace
let g:simpleremote_status = 'disconnected'
let g:simpleremote_event = {'event': 'SimpleRemoteDisconnected',
      \ 'reason': 'reconnect', 'status': 'disconnected', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteDisconnected
call assert_match('searching…', s:Panel(), 'a reconnect starts like any other switch')
call assert_notmatch('disconnected', s:Panel())
" No Connecting follows, and the transport is gone: the open panel gives up
" instead of waiting for a connection that is not coming.
call feedkeys('bet', 'xt')
call s:WaitFor({-> s:Panel() =~# 'remote workspace disconnected'},
      \ 'an abandoned switch ends on the panel that was waiting for it')
call feedkeys("\<Esc>", 'xt')
" And the next panel is a plain local search rather than another wait.
let g:simplefinder_root = s:second
SimpleFinderFiles beta
call s:WaitFor({-> s:SearchDone('beta.txt')}, 'a local search after an abandoned switch')
call assert_true(simplefinder#core#IsRunning(),
      \ 'the local daemon serves searches once the switch is abandoned')
call assert_notmatch('\[ssh:fixture-target\]', s:Panel(),
      \ 'the dead host is gone from the title')
call feedkeys("\<Esc>", 'xt')
" :SimpleFinderRoot pins a local root again instead of refusing for ever.
let s:said = execute('call simplefinder#ProjectRoot(s:first)')
call assert_notmatch('switching workspaces', s:said)
call assert_equal(s:first, get(g:, 'simplefinder_root', ''),
      \ 'a local root can be pinned again once the switch is over')
let g:simplefinder_root = ''
call simplefinder#Stop()
let g:simpleremote_workspace = s:saved_workspace
let g:simpleremote_status = 'ssh:fixture-target'
let g:simpleremote_event = {'event': 'SimpleRemoteConnected',
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteConnected

" ── The workspace picker ──
function! g:SimpleRemoteRecentWorkspaces(...) abort
  return [
        \ {'name': '', 'kind': 'ssh', 'target': 'fixture-target', 'root': s:second, 'local_root': ''},
        \ {'name': 'build box', 'kind': 'docker', 'target': 'builder', 'root': '/work', 'local_root': '/mnt/work'},
        \ ]
endfunction
function! g:SimpleRemoteProfiles() abort
  return [
        \ {'name': 'build box', 'kind': 'docker', 'target': 'builder', 'root': '/work', 'local_root': '/mnt/work', 'source': 'profile'},
        \ {'name': 'lab', 'kind': 'ssh', 'target': 'lab.example', 'root': '', 'local_root': '', 'source': 'profile'},
        \ ]
endfunction
let g:remote_opened = {}
function! g:SimpleRemoteOpenWorkspace(workspace) abort
  let g:remote_opened = a:workspace
endfunction

SimpleFinderRemoteWorkspaces
let s:rows = filter(split(s:Panel(), "\n"), 'v:val !~# "^ >" && v:val =~# "ssh:\\|docker:"')
call assert_equal(3, len(s:rows), 'recent + profiles, deduplicated: ' .. string(s:rows))
call assert_match('^.\{-}\* ssh:fixture-target ' .. s:second, s:rows[0],
      \ 'the connected workspace leads the recents and is marked')
call assert_match('build box  docker:builder /work -> /mnt/work$', s:rows[1],
      \ 'a recent workspace that is also a profile is listed once, as the recent')
call assert_match('lab  ssh:lab.example (choose a root) (profile)$', s:rows[2],
      \ 'a profile without a root is offered and labelled')
call feedkeys('lab', 'xt')
call s:WaitFor({-> s:Panel() =~# 'lab.example' && s:Panel() !~# 'builder'}, 'picker filters')
call feedkeys("\<CR>", 'xt')
call assert_equal('lab.example', get(g:remote_opened, 'target', ''),
      \ '<CR> hands the workspace to g:SimpleRemoteOpenWorkspace')
call assert_equal('profile', get(g:remote_opened, 'source', ''))
let s:health = join(s:HealthLines(), "\n")
call assert_match('remote workspace picker: :SimpleFinderRemoteWorkspaces available', s:health)

" ── An sshfs projection searches through the transport ──
"
" The FUSE mount is real enough to open files from, but walking it with the
" local daemon reads every file over SSH.  The workspace is searched on the
" host and results resolve to local paths under the mount.
call simplefinder#Stop()
let g:simpleremote_workspace = {
      \ 'id': 50, 'kind': 'ssh', 'target': 'fixture-target',
      \ 'root': '/remote/project', 'tree_root': '/remote/project',
      \ 'local_root': s:first, 'mode': 'sshfs'}
let g:simpleremote_event = {'event': 'SimpleRemoteConnected',
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteConnected
let s:calls = g:remote_shell_calls
SimpleFinderFiles alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'sshfs file search')
call assert_equal(s:calls + 1, g:remote_shell_calls, 'the listing crossed the transport')
call assert_false(simplefinder#core#IsRunning(),
      \ 'an sshfs projection does not walk the mount with the local daemon')
call assert_match('\[ssh:fixture-target\]', s:Panel())
call feedkeys("\<CR>", 'xt')
call assert_equal(s:first .. '/src/alpha.rs', bufname(),
      \ 'a transport result under a projection opens as a local file')
call assert_equal('', &buftype)
let s:health = join(s:HealthLines(), "\n")
call assert_match('remote workspace: ssh:fixture-target:/remote/project (mode sshfs, projected to '
      \ .. s:first .. ')', s:health)
call assert_match('remote search: through the SimpleRemote transport in /remote/project '
      \ .. '(g:simplefinder_remote_search_projected = 1)', s:health)

" Grep on the same projection: local paths in the quickfix list.
SimpleFinderIGrep needle
call s:WaitFor({-> s:SearchDone('src/alpha.rs:2:')}, 'sshfs grep')
call feedkeys("\<C-q>", 'xt')
let s:qf = getqflist()
call assert_equal(1, len(s:qf))
call assert_equal(s:first .. '/src/alpha.rs', bufname(s:qf[0].bufnr),
      \ 'sshfs grep exports a local quickfix item')
cclose

" The setting hands the mount back to the local daemon.
let g:simplefinder_remote_search_projected = 0
SimpleFinderFiles alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'sshfs search with projected search off')
call assert_true(simplefinder#core#IsRunning(), 'off: the local daemon walks the mount')
call assert_notmatch('\[ssh:fixture-target\]', s:Panel())
call feedkeys("\<CR>", 'xt')
call assert_equal(s:first .. '/src/alpha.rs', bufname())
let s:health = join(s:HealthLines(), "\n")
call assert_match('remote search: local daemon on ' .. s:first
      \ .. ' (g:simplefinder_remote_search_projected = 0)', s:health)
let g:simplefinder_remote_search_projected = 1
call simplefinder#Stop()

" ── A mount coming up does not restart the search that is already running ──
"
" SimpleRemote publishes mode 'mounting' with no local_root until the FUSE
" mount is ready, then WorkspaceChanged with local_root and mode 'sshfs'.
" Same connection, same root, same engine: the listing in flight is kept and
" its results simply resolve to the mount from then on.
let g:simpleremote_workspace = {
      \ 'id': 51, 'kind': 'ssh', 'target': 'fixture-target',
      \ 'root': s:first, 'tree_root': s:first, 'local_root': '', 'mode': 'mounting'}
let g:simpleremote_event = {'event': 'SimpleRemoteConnected',
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteConnected
SimpleFinderFiles alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'listing while mounting')
let s:calls = g:remote_shell_calls
let g:simpleremote_workspace.local_root = s:first
let g:simpleremote_workspace.mode = 'sshfs'
let g:simpleremote_event = {'event': 'SimpleRemoteWorkspaceChanged',
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteWorkspaceChanged
sleep 50m
call assert_equal(s:calls, g:remote_shell_calls,
      \ 'the projection coming up does not re-list the same workspace')
call assert_match('src/alpha.rs', s:Panel())
call feedkeys("\<CR>", 'xt')
call assert_equal(s:first .. '/src/alpha.rs', bufname(),
      \ 'results listed while mounting open under the mount once it is up')

" SimpleRemote has published the generation as a string.  Vim9 `id == id`
" threw E1030 and the WorkspaceChanged handler aborted, so the listing was
" cancelled as if this were a different connection.
SimpleFinderFiles alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'listing before string-id event')
let s:calls = g:remote_shell_calls
let g:simpleremote_workspace.id = string(g:simpleremote_workspace.id)
let g:simpleremote_event = {'event': 'SimpleRemoteWorkspaceChanged',
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
try
  doautocmd <nomodeline> User SimpleRemoteWorkspaceChanged
  call assert_true(1)
catch
  call assert_true(0, 'string workspace id must not throw: ' .. v:exception)
endtry
sleep 50m
call assert_equal(s:calls, g:remote_shell_calls,
      \ 'a string generation of the same connection does not re-list')
call feedkeys("\<Esc>", 'xt')

" A projected workspace of another mode takes the other branch: the ordinary
" daemon searches local_root and results remain normal filesystem buffers.
let g:simpleremote_workspace = {
      \ 'id': 99, 'kind': 'ssh', 'target': 'fixture-target',
      \ 'root': '/remote/project', 'local_root': s:first, 'mode': 'local-map'}
let g:simpleremote_event = {'event': 'SimpleRemoteWorkspaceChanged',
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteWorkspaceChanged
SimpleFinderFiles alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'projected remote file search')
call assert_true(simplefinder#core#IsRunning(),
      \ 'a projected workspace keeps the local finder daemon')
call feedkeys("\<CR>", 'xt')
call assert_equal(s:first .. '/src/alpha.rs', bufname())

" ── Switching the integration off at runtime also stops the following ──
"
" The finder keeps a snapshot of the workspace it was following while the flag
" was still on.  A reconnect arriving after the flag is switched off must not
" revive that snapshot through the mid-switch fallback: following a remote
" workspace is exactly what the flag turns off.
call feedkeys("\<Esc>", 'xt')
let s:saved_workspace = copy(g:simpleremote_workspace)
let g:simpleremote_workspace = {
      \ 'id': 120, 'kind': 'ssh', 'target': 'fixture-target',
      \ 'root': s:first, 'tree_root': s:first, 'local_root': '', 'mode': 'virtual'}
let g:simpleremote_event = {'event': 'SimpleRemoteWorkspaceChanged',
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteWorkspaceChanged
call simplefinder#Stop()
SimpleFinderFiles alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'virtual listing while the flag is on')
call assert_false(simplefinder#core#IsRunning())
call feedkeys("\<Esc>", 'xt')
let g:simplefinder_remote = 0
let g:simplefinder_root = s:first
unlet g:simpleremote_workspace
let g:simpleremote_status = 'connecting ssh:fixture-target'
let g:simpleremote_event = {'event': 'SimpleRemoteConnecting',
      \ 'kind': 'ssh', 'target': 'fixture-target', 'root': s:second,
      \ 'status': 'connecting ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteConnecting
SimpleFinderFiles alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs')},
      \ 'a reconnect with the integration off does not make the finder wait')
call assert_true(simplefinder#core#IsRunning(),
      \ 'the local daemon searches g:simplefinder_root, not the workspace')
call assert_notmatch('\[ssh:fixture-target\]', s:Panel())
let s:said = execute('call simplefinder#ProjectRoot()')
call assert_match('root: ' .. s:first, s:said,
      \ 'the pinned local root wins over the workspace being reconnected')
call feedkeys("\<Esc>", 'xt')
let g:simpleremote_workspace = s:saved_workspace
let g:simpleremote_status = 'ssh:fixture-target'

" A SimpleRemote event about a workspace the finder is not following (the
" integration switched off) must not touch a local search.
SimpleFinderFiles alpha
call s:WaitFor({-> s:SearchDone('src/alpha.rs')}, 'local search with the integration off')
let g:simpleremote_event = {'event': 'SimpleRemoteWorkspaceChanged',
      \ 'status': 'ssh:fixture-target', 'time': localtime()}
doautocmd <nomodeline> User SimpleRemoteWorkspaceChanged
call assert_match('src/alpha.rs', s:Panel(), 'the local listing is untouched')
call assert_notmatch('Searching…', s:Panel())
call feedkeys("\<Esc>", 'xt')
let s:health = join(s:HealthLines(), "\n")
call assert_match('\[INFO\] remote workspace: inactive (g:simplefinder_remote = 0)', s:health,
      \ 'health says why the workspace is not followed')
call assert_match('remote workspace picker: :SimpleFinderRemoteWorkspaces available', s:health,
      \ 'the picker is reported without a workspace too: it is how you get one')
let g:simplefinder_remote = 1
let g:simplefinder_root = ''

call simplefinder#Stop()
call delete(s:first, 'rf')
call delete(s:second, 'rf')
call delete(s:grep_shim_dir, 'rf')

if !empty(v:errors)
  call writefile(v:errors, '/tmp/simplefinder-remote-errors.log')
  for s:error in v:errors
    echomsg s:error
  endfor
  cquit
endif
qall!
