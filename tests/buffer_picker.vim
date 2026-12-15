vim9script

set nocompatible nomore hidden
const REPO = $SIMPLEREMOTE_TEST_ROOT
const TARGET = $SIMPLEREMOTE_TEST_TARGET
const REAL = $SIMPLEREMOTE_TEST_FINDER ==# '1'
const BASE = tempname()
mkdir(BASE .. '/src', 'p')
mkdir(BASE .. '/lib', 'p')
writefile(['private-one'], BASE .. '/src/item1.txt')
writefile(['private-brackets'], BASE .. '/src/item[1].txt')
writefile(['private-library'], BASE .. '/lib/item1.txt')
writefile([repeat('large', 100)], BASE .. '/large.txt')
g:simpleremote_use_daemon = 0
g:simpleremote_use_sshfs = 'never'
g:simpleremote_workspace_mode = 'virtual'
g:simpleremote_open_tree_on_connect = 0
g:simpleremote_change_directory = 'none'
g:simpleremote_agent = REPO .. '/bin/simpleremote-agent.sh'
g:simpleremote_history_file = BASE .. '/recent.json'
g:simpleremote_large_file_bytes = 100
g:simplefinder_panel_width = 42
g:simplefinder_preview = 1
execute 'set runtimepath^=' .. fnameescape(REPO)
runtime plugin/simpleremote.vim
g:reads = 0
autocmd User SimpleRemoteBufferRead g:reads += 1

def WaitFor(Condition: func(): bool): bool
  for _ in range(500)
    if Condition()
      return true
    endif
    sleep 10m
  endfor
  return Condition()
enddef

def Connect()
  execute 'SimpleRemoteConnect ssh ' .. TARGET .. ' ' .. fnameescape(BASE)
  assert_true(WaitFor(() => get(get(g:, 'simpleremote_workspace', {}), 'root', '') ==# BASE
    && get(g:, 'simpleremote_status', '') ==# 'ssh:' .. TARGET))
enddef

def Open(name: string): number
  var path = BASE .. '/' .. name
  g:VimrcRemoteOpen(path)
  assert_true(WaitFor(() => get(get(b:, 'vimrc_remote', {}), 'path', '') ==# path), name)
  return bufnr()
enddef

def Pick(query: string, buf: number, label: string)
  g:SimpleRemotePickBuffers(query)
  if REAL
    assert_match(label, getline(4))
    var preview = join(getbufline(winbufnr(popup_list()[0]), 1, '$'))
    assert_match(TARGET, preview)
    assert_notmatch('private-', preview)
  else
    assert_equal(query, g:received.query)
    assert_notmatch('private-', string(g:received.items))
    var rows = filter(copy(g:received.items), (_, item) => item.remote_buf == buf)
    assert_equal(1, len(rows))
    assert_match(label, rows[0].display)
    g:chosen = rows[0]
  endif
enddef

def Choose(vertical: bool = false)
  if REAL
    feedkeys(vertical ? "\<C-v>" : "\<CR>", 'xt')
  else
    g:received.Accept(g:chosen, vertical ? 'vsplit' : 'edit')
  endif
enddef

def Run()
  assert_match('no active connection', execute('SimpleRemoteBuffers'))
  Connect()
  assert_match('SimpleFinder', execute('SimpleRemoteBuffers'))
  if REAL
    execute 'set runtimepath^=' .. fnameescape(REPO .. '/../simplefinder')
    runtime plugin/simplefinder.vim
  else
    mkdir(BASE .. '/autoload')
    writefile(['function! simplefinder#Pick(spec) abort',
      '  let g:received = deepcopy(a:spec)', 'endfunction'], BASE .. '/autoload/simplefinder.vim')
    execute 'source ' .. fnameescape(BASE .. '/autoload/simplefinder.vim')
  endif
  var first = Open('src/item1.txt')
  setline(1, 'private-edit')
  var literal = Open('src/item[1].txt')
  assert_notequal(first, literal)
  assert_equal('private-brackets', getline(1))
  assert_equal(['private-edit'], getbufline(first, 1))
  var other = Open('lib/item1.txt')
  var reads = g:reads
  assert_equal(3, reads, 'brackets are literal filename characters')
  Pick('modified', first, 'modified.*src/item1')
  Choose(true)
  assert_equal(2, winnr('$'))
  assert_equal(first, bufnr())
  assert_true(&modified)
  assert_equal('private-edit', getline(1))
  close
  assert_equal(other, bufnr())

  # A clean buffer with an outstanding write is still pending.
  g:SimpleRemoteExecute('sleep 0.25', (_, _) => 0)
  write
  Pick('pending', other, 'pending.*lib/item1')
  Choose()
  assert_true(WaitFor(() => get(g:SimpleRemoteWriteState(other), 'status', '') ==# 'success'))
  assert_equal(reads, g:reads)
  assert_equal(['private-one'], readfile(BASE .. '/src/item1.txt'))

  setline(1, 'draft')
  SimpleRemoteReload
  assert_equal({}, get(b:, 'vimrc_remote_read', {}))
  assert_true(&modified)
  var old_snapshot = b:vimrc_remote.snapshot
  SimpleRemoteReload!
  assert_match('pending read', execute('SimpleRemoteReload!'))
  SimpleRemoteCancelReload
  assert_equal({}, b:vimrc_remote_read)
  assert_match('no pending reload', execute('SimpleRemoteCancelReload'))
  # A second request acts as a barrier for the canceled reply.
  b:simpleeditorconfig = {end_of_line: 'lf'}
  SimpleRemoteReload!
  setlocal fileformat=dos
  assert_true(WaitFor(() => empty(b:vimrc_remote_read)))
  assert_equal('draft', getline(1))
  assert_equal(old_snapshot, b:vimrc_remote.snapshot)
  assert_true(&modified)
  assert_equal(reads, g:reads)
  setlocal fileformat=unix
  unlet b:simpleeditorconfig
  SimpleRemoteReload!
  setline(1, 'newer draft')
  assert_true(WaitFor(() => empty(get(b:, 'vimrc_remote_read', {}))))
  assert_equal('newer draft', getline(1))
  assert_true(&modified)
  writefile([repeat('x', 500)], BASE .. '/lib/item1.txt')
  SimpleRemoteReload!
  assert_true(WaitFor(() => empty(get(b:, 'vimrc_remote_read', {}))))
  assert_true(&modified && &modifiable)
  assert_equal('newer draft', getline(1))
  writefile(['updated'], BASE .. '/lib/item1.txt')
  SimpleRemoteReload!
  b:vimrc_remote.path = BASE .. '/lib/renamed.txt'
  assert_true(WaitFor(() => empty(b:vimrc_remote_read)))
  assert_equal('newer draft', getline(1), 'retargeted buffer keeps its text')
  b:vimrc_remote.path = BASE .. '/lib/item1.txt'
  SimpleRemoteReload!
  assert_true(WaitFor(() => getline(1) ==# 'updated'))
  assert_false(&modified)
  # Returning to a clean-looking buffer must not bless a newer changedtick.
  SimpleRemoteReload
  setline(1, 'edited after request')
  setlocal nomodified
  doautocmd <nomodeline> BufEnter
  assert_true(WaitFor(() => empty(b:vimrc_remote_read)))
  assert_equal('edited after request', getline(1))
  SimpleRemoteReload
  assert_true(WaitFor(() => getline(1) ==# 'updated'))
  reads = g:reads

  # The hint is navigable, but selecting it must never accept the large read.
  g:VimrcRemoteOpen(BASE .. '/large.txt')
  assert_true(WaitFor(() => !empty(get(b:, 'vimrc_remote_deferred', {}))))
  var hint = bufnr()
  execute 'buffer ' .. other
  Pick('deferred', hint, 'deferred.*large')
  Choose()
  assert_equal(hint, bufnr())
  assert_false(&modifiable)
  assert_equal(reads, g:reads)
  execute 'buffer ' .. other
  Pick('src/item[1]', literal, 'clean.*src/item\[1\]')
  execute 'bwipeout ' .. literal
  Choose()
  assert_equal(other, bufnr(), 'a wiped buffer stays closed')

  Pick('modified', first, 'modified.*src/item1')
  if !REAL
    SimpleRemoteReload
    assert_true(b:vimrc_remote_read.reload)
  endif
  SimpleRemoteDisconnect
  assert_equal({}, getbufvar(other, 'vimrc_remote_read', {}))
  Connect()
  Choose()
  assert_equal(other, bufnr(), 'no switching to a previous connection')
  assert_equal(['private-edit'], getbufline(first, 1))
  assert_equal(reads, g:reads)
enddef

try
  Run()
catch
  add(v:errors, v:exception .. ' at ' .. v:throwpoint)
finally
  SimpleRemoteDisconnect
  delete(BASE, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
