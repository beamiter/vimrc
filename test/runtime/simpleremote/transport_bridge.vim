vim9script

# The Rust runtime's JSON bridge and the self-installing agent, driven through
# the stub ssh under tests/fixtures.  Everything here also runs against the
# legacy transport at the end, so both protocols keep the same contract.

set nocompatible
set nomore

const REPO = $SIMPLEREMOTE_TEST_ROOT
const TARGET = $SIMPLEREMOTE_TEST_TARGET
const BASE = tempname()
const AGENT_DIR = BASE .. '-agents'
mkdir(BASE .. '/dir/inner', 'p')
mkdir(BASE .. '/local', 'p')
writefile(['plain', 'text ✓'], BASE .. '/utf8.txt')
writefile(0zC3A9FFFE0A, BASE .. '/latin.bin')
writefile(['inner'], BASE .. '/dir/inner/deep.txt')
writefile(['top'], BASE .. '/dir/top.txt')
writefile(['tab'], BASE .. "/dir/tab\tname.txt")
writefile(['newline'], BASE .. "/dir/line\nname.txt")
writefile(['local file'], BASE .. '/local/up.txt')
writefile([repeat('L', 500)], BASE .. '/large.txt')
mkdir(BASE .. '/local/tree/sub', 'p')
writefile(['one'], BASE .. '/local/tree/one.txt')
writefile(['two'], BASE .. '/local/tree/sub/two.txt')

g:simpleremote_use_daemon = 1
g:simpleremote_use_sshfs = 'never'
g:simpleremote_workspace_mode = 'virtual'
g:simpleremote_open_tree_on_connect = 0
g:simpleremote_change_directory = 'none'
# Not installed yet: the first connection must bootstrap it.
g:simpleremote_agent = AGENT_DIR .. '/json/simpleremote-agent.sh'
execute 'set runtimepath^=' .. fnameescape(REPO)
runtime plugin/simpleremote.vim

def WaitFor(Condition: func(): bool, timeout: float = 6.0): bool
  var started = reltime()
  while reltimefloat(reltime(started)) < timeout
    if Condition()
      return true
    endif
    sleep 10m
  endwhile
  return Condition()
enddef

def Ready(): bool
  return get(get(g:, 'simpleremote_workspace', {}), 'root', '') ==# BASE
    && get(g:, 'simpleremote_status', '') ==# 'ssh:' .. TARGET
enddef

var events: list<string> = []
augroup TransportBridgeTest
  autocmd!
  autocmd User SimpleRemoteFileCopied add(events, 'copied:' .. g:simpleremote_event.local)
  autocmd User SimpleRemoteFileUploaded add(events, 'uploaded:' .. g:simpleremote_event.remote)
augroup END

def Exercise(protocol: string, agent: string)
  execute 'SimpleRemoteConnect ssh ' .. TARGET .. ' ' .. fnameescape(BASE)
  assert_true(WaitFor(Ready), protocol .. ': workspace did not become ready')
  assert_equal(protocol, get(g:simpleremote_workspace, 'protocol', ''),
    'workspace does not report the transport protocol')
  assert_true(filereadable(agent), protocol .. ': agent was not bootstrapped')
  assert_equal(readfile(REPO .. '/bin/simpleremote-agent.sh'), readfile(agent),
    protocol .. ': bootstrapped agent differs from the bundled one')
  assert_equal('rwx------', getfperm(agent))

  # Byte-exact reads: UTF-8 travels as JSON text, anything else as base64.
  var done = false
  var body = ''
  g:SimpleRemoteReadFile('utf8.txt', (ok, content) => {
    body = ok ? content : 'ERR ' .. content
    done = true
  })
  assert_true(WaitFor(() => done), protocol .. ': utf8 read did not finish')
  assert_equal("plain\ntext ✓\n", body)
  done = false
  g:SimpleRemoteReadFile('latin.bin', (ok, content) => {
    body = ok ? content : 'ERR ' .. content
    done = true
  })
  assert_true(WaitFor(() => done), protocol .. ': binary read did not finish')
  assert_equal(readfile(BASE .. '/latin.bin', 'b')[0] .. "\n", body)

  # Conditional snapshots preserve bytes across both protocol paths.
  for [name, bytes] in items({
    'snapshot-nul.bin': 0z00FF0A80,
    'snapshot-crlf.txt': 0z610D0A620D0A,
    'snapshot-noeol.txt': 0z616263,
    'snapshot-empty.txt': 0z,
  })
    writefile(bytes, BASE .. '/' .. name)
    g:VimrcRemoteOpen(BASE .. '/' .. name)
    assert_true(WaitFor(() => get(get(b:, 'vimrc_remote', {}), 'path', '') ==# BASE .. '/' .. name))
    var snapshot_lines = getline(1, '$')
    var snapshot_eol = &endofline
    SimpleRemoteCompare
    assert_true(WaitFor(() => get(b:, 'simpleremote_compare_status', '') ==# 'ready'))
    assert_equal(snapshot_lines, getline(1, '$'), protocol .. ': comparison bytes ' .. name)
    assert_equal(snapshot_eol, &endofline)
    tabclose
    setlocal nofixendofline
    write
    assert_true(WaitFor(() => get(g:SimpleRemoteWriteState(), 'status', '') ==# 'success'))
    assert_equal(bytes, readblob(BASE .. '/' .. name), protocol .. ': snapshot byte round trip ' .. name)
    silent! bwipeout!
  endfor

  # Buffer round trip through :w, including a final newline and non-ASCII.
  g:VimrcRemoteOpen(BASE .. '/utf8.txt')
  assert_true(WaitFor(() => get(get(b:, 'vimrc_remote', {}), 'path', '')
    ==# BASE .. '/utf8.txt' && getline(1) ==# 'plain'),
    protocol .. ': remote buffer did not load')
  setline(2, 'edited ✓ é')
  write
  assert_equal('pending', g:SimpleRemoteWriteState().status, protocol .. ': write must await its ACK')
  assert_true(WaitFor(() => readfile(BASE .. '/utf8.txt') ==# ['plain', 'edited ✓ é']),
    protocol .. ': remote write did not land')
  assert_true(WaitFor(() => !&modified), protocol .. ': buffer stayed modified')
  assert_equal('success', g:SimpleRemoteWriteState().status, protocol .. ': write ACK was not recorded')

  # Same-size edits (including unchanged mtime) must not silently overwrite.
  var stamp = BASE .. '/mtime-reference'
  system('touch -r ' .. shellescape(BASE .. '/utf8.txt') .. ' ' .. shellescape(stamp))
  writefile(['other', 'edited ✓ é'], BASE .. '/utf8.txt')
  system('touch -r ' .. shellescape(stamp) .. ' ' .. shellescape(BASE .. '/utf8.txt'))
  setline(1, 'local')
  write!
  assert_true(WaitFor(() => get(g:SimpleRemoteWriteState(), 'status', '') ==# 'error'))
  assert_true(&modified, protocol .. ': conflict keeps local edits')
  assert_equal(['other', 'edited ✓ é'], readfile(BASE .. '/utf8.txt'))
  assert_equal('local', getline(1))
  assert_match('changed or disappeared', g:SimpleRemoteWriteState().message)
  var original = bufnr()
  var baseline = deepcopy(b:vimrc_remote)
  var tick = b:changedtick
  SimpleRemoteCompare
  assert_true(WaitFor(() => get(b:, 'simpleremote_compare_status', '') !=# 'pending'))
  assert_equal('ready', get(b:, 'simpleremote_compare_status', ''))
  assert_equal(['other', 'edited ✓ é'], getline(1, '$'))
  assert_false(&modifiable)
  assert_equal('nofile', &buftype)
  assert_equal(baseline, getbufvar(original, 'vimrc_remote'))
  assert_equal(tick, getbufvar(original, 'changedtick'))
  assert_true(getbufvar(original, '&modified'))
  wincmd p
  assert_equal(['local', 'edited ✓ é'], getline(1, '$'))
  assert_false(&modifiable)
  tabclose
  assert_equal(original, bufnr())
  assert_equal('local', getline(1))
  g:simpleremote_large_file_bytes = 1
  SimpleRemoteCompare
  assert_true(WaitFor(() => get(b:, 'simpleremote_compare_status', '') ==# 'error'))
  assert_match('large-file limit', getline(2))
  tabclose
  SimpleRemoteCompare!
  assert_true(WaitFor(() => get(b:, 'simpleremote_compare_status', '') ==# 'ready'))
  tabclose
  unlet g:simpleremote_large_file_bytes
  delete(stamp)

  # Reopening deliberately after discarding local edits establishes a new baseline.
  setlocal nomodified
  g:VimrcRemoteOpen(BASE .. '/utf8.txt')
  assert_true(WaitFor(() => getline(1) ==# 'other'))
  delete(BASE .. '/utf8.txt')
  setline(1, 'keep local after remote deletion')
  write
  assert_true(WaitFor(() => get(g:SimpleRemoteWriteState(), 'status', '') ==# 'error'))
  assert_false(filereadable(BASE .. '/utf8.txt'), protocol .. ': save must not recreate deleted file')
  SimpleRemoteCompare
  assert_true(WaitFor(() => get(b:, 'simpleremote_compare_status', '') ==# 'error'))
  assert_match('not a file', getline(2))
  tabclose
  assert_equal('keep local after remote deletion', getline(1))
  assert_true(&modified)
  writefile(['plain', 'edited ✓ é'], BASE .. '/utf8.txt')
  setlocal nomodified

  # Public helpers over the persistent agent connection.
  done = false
  var output = ''
  g:SimpleRemoteExecute('printf "%s" "$PWD"', (ok, text) => {
    output = ok ? text : 'ERR ' .. text
    done = true
  })
  assert_true(WaitFor(() => done), protocol .. ': execute did not finish')
  assert_equal(BASE, output)

  done = false
  g:SimpleRemoteWriteFile('written.txt', "from api\n", (ok, text) => {
    output = ok ? text : 'ERR ' .. text
    done = true
  })
  assert_true(WaitFor(() => done), protocol .. ': write did not finish')
  assert_equal(BASE .. '/written.txt', output)
  assert_equal(['from api'], readfile(BASE .. '/written.txt'))

  done = false
  var listing: any = []
  g:SimpleRemoteListDirectory('dir', (ok, entries) => {
    listing = ok ? entries : 'ERR ' .. string(entries)
    done = true
  })
  assert_true(WaitFor(() => done), protocol .. ': list did not finish')
  assert_equal(v:t_list, type(listing))
  var names = mapnew(listing, (_, entry) => entry.name .. ':' .. entry.type)
  sort(names)
  assert_equal(['inner:d', "line\nname.txt:f", "tab\tname.txt:f", 'top.txt:f'],
    names, protocol .. ': legal tab/newline filename was split into listing rows')
  assert_true(listing[0].size >= 0 && listing[0].mtime > 0,
    protocol .. ': list-meta fields are missing')

  # Transfers: file and directory in both directions, force semantics.
  var result: dict<any> = {}
  done = false
  assert_true(g:SimpleRemoteDownload('dir/top.txt', BASE .. '/local/top.txt', {},
    (ok, info) => {
      result = extend({ok: ok}, info)
      done = true
    }))
  assert_true(WaitFor(() => done), protocol .. ': download did not finish')
  assert_true(result.ok, protocol .. ': download failed: ' .. string(result))
  assert_equal(['top'], readfile(BASE .. '/local/top.txt'))
  assert_true(WaitFor(() => index(events, 'copied:' .. BASE .. '/local/top.txt') >= 0),
    protocol .. ': SimpleRemoteFileCopied did not fire')

  done = false
  assert_true(g:SimpleRemoteDownload('dir', BASE .. '/local/dircopy',
    {recursive: true}, (ok, info) => {
      result = extend({ok: ok}, info)
      done = true
    }))
  assert_true(WaitFor(() => done), protocol .. ': recursive download did not finish')
  assert_true(result.ok, protocol .. ': recursive download failed: ' .. string(result))
  assert_equal(['inner'], readfile(BASE .. '/local/dircopy/inner/deep.txt'))

  done = false
  assert_true(g:SimpleRemoteUpload(BASE .. '/local/up.txt', 'dir/up.txt', {},
    (ok, info) => {
      result = extend({ok: ok}, info)
      done = true
    }))
  assert_true(WaitFor(() => done), protocol .. ': upload did not finish')
  assert_true(result.ok, protocol .. ': upload failed: ' .. string(result))
  assert_equal(['local file'], readfile(BASE .. '/dir/up.txt'))
  assert_true(WaitFor(() => index(events, 'uploaded:' .. BASE .. '/dir/up.txt') >= 0),
    protocol .. ': SimpleRemoteFileUploaded did not fire')

  done = false
  assert_true(g:SimpleRemoteUpload(BASE .. '/local/tree', 'dir/tree', {},
    (ok, info) => {
      result = extend({ok: ok}, info)
      done = true
    }))
  assert_true(WaitFor(() => done), protocol .. ': directory upload did not finish')
  assert_true(result.ok, protocol .. ': directory upload failed: ' .. string(result))
  assert_equal(['two'], readfile(BASE .. '/dir/tree/sub/two.txt'))

  # A second upload onto an existing destination is refused without force.
  done = false
  assert_true(g:SimpleRemoteUpload(BASE .. '/local/up.txt', 'dir/up.txt', {},
    (ok, info) => {
      result = extend({ok: ok}, info)
      done = true
    }))
  assert_true(WaitFor(() => done), protocol .. ': refused upload did not finish')
  assert_false(result.ok, protocol .. ': upload replaced an existing file silently')

  # Clean up for the next protocol run.
  silent! bwipeout!
  delete(BASE .. '/local/top.txt')
  delete(BASE .. '/local/dircopy', 'rf')
  delete(BASE .. '/dir/up.txt')
  delete(BASE .. '/dir/tree', 'rf')
  delete(BASE .. '/written.txt')
  writefile(['plain', 'text ✓'], BASE .. '/utf8.txt')
  events = []
  SimpleRemoteDisconnect
  assert_true(WaitFor(() => get(g:, 'simpleremote_status', '') ==# 'disconnected'))
enddef

def MessagesMatch(pattern: string): bool
  return execute('messages') =~# pattern
enddef

# A request that fails has to reach its callback in the shape that callback
# was declared for.  The buffer read types its payload list<string>, so a bare
# message aborted the timeout timer with E1013 and hid the timeout itself.
# Nothing here is protocol specific, so one transport proves it.
def MetadataProbeSafety()
  var prior_agent = g:simpleremote_agent
  var path = BASE .. '/probe-safety.txt'
  var no_stat = BASE .. '/no-stat'
  var wc_called = BASE .. '/wc-called'
  var custom = BASE .. '/metadata-agent.sh'
  var source = readfile(REPO .. '/bin/simpleremote-agent.sh')
  var hook = '      sleep 0.2; if [ -f ' .. shellescape(no_stat) .. ' ]; then command=' .. shellescape('stat() { return 1; }; wc() { printf called > ' .. shellescape(wc_called) .. '; return 99; }; ') .. '"$command"; fi'
  insert(source, hook, index(source, '      run_command "$id" "$command"'))
  insert(source, '      sleep 0.3', index(source, '    read-snapshot|read-snapshot-limited)') + 1)
  writefile(source, custom)
  g:simpleremote_agent_source = custom
  g:simpleremote_agent = AGENT_DIR .. '/metadata/simpleremote-agent.sh'
  g:simpleremote_large_file_bytes = 64
  execute 'SimpleRemoteConnect ssh ' .. TARGET .. ' ' .. fnameescape(BASE)
  assert_true(WaitFor(Ready))
  writefile([repeat('P', 500)], path)
  for clean in [false, true]
    g:VimrcRemoteOpen(path)
    setline(1, 'typed while stat pending')
    if clean
      setlocal nomodified
    endif
    assert_true(WaitFor(() => empty(get(b:, 'vimrc_remote_read', {}))))
    assert_equal('typed while stat pending', getline(1))
    assert_true(&modifiable)
    assert_equal(!clean, &modified)
    assert_true(empty(get(b:, 'vimrc_remote_deferred', {})))
    silent! bwipeout!
  endfor
  # No metadata tool: do not scan the file using wc; bounded read still works.
  writefile(['no stat'], no_stat)
  writefile(['small'], path)
  g:VimrcRemoteOpen(path)
  assert_true(WaitFor(() => getline(1) ==# 'small'))
  assert_false(filereadable(wc_called))
  SimpleRemoteCompare
  assert_true(WaitFor(() => get(b:, 'simpleremote_compare_status', '') ==# 'ready'))
  assert_equal('small', getline(1))
  tabclose
  silent! bwipeout!
  writefile([repeat('P', 500)], path)
  g:VimrcRemoteOpen(path)
  assert_true(WaitFor(() => !empty(get(b:, 'vimrc_remote_deferred', {}))))
  assert_false(filereadable(wc_called))
  SimpleRemoteLoad
  assert_true(WaitFor(() => getline(1) ==# repeat('P', 500)))
  silent! bwipeout!
  # An over-limit reply cannot replace edits made after the size probe either.
  g:VimrcRemoteOpen(path)
  var probe_id = b:vimrc_remote_read.request_id
  assert_true(WaitFor(() => get(get(b:, 'vimrc_remote_read', {}), 'request_id', probe_id) != probe_id))
  setline(1, 'typed while bounded read pending')
  assert_true(WaitFor(() => empty(get(b:, 'vimrc_remote_read', {}))))
  assert_equal('typed while bounded read pending', getline(1))
  assert_true(&modified)
  assert_true(&modifiable)
  assert_true(empty(get(b:, 'vimrc_remote_deferred', {})))
  silent! bwipeout!
  SimpleRemoteDisconnect
  unlet g:simpleremote_agent_source g:simpleremote_large_file_bytes
  g:simpleremote_agent = prior_agent
  delete(no_stat)
  delete(wc_called)
enddef

def GrowthAfterProbeIsBounded()
  var prior_agent = g:simpleremote_agent
  var path = BASE .. '/growing.txt'
  var flag = BASE .. '/grow-now'
  var custom = BASE .. '/growth-agent.sh'
  writefile(['small'], path)
  var source = readfile(REPO .. '/bin/simpleremote-agent.sh')
  insert(source, '      if [ -f ' .. shellescape(flag) .. ' ]; then printf %s ' .. shellescape(repeat('G', 500)) .. ' > ' .. shellescape(path) .. '; fi',
    index(source, '    read-snapshot|read-snapshot-limited)') + 1)
  writefile(source, custom)
  g:simpleremote_agent_source = custom
  g:simpleremote_agent = AGENT_DIR .. '/growth/simpleremote-agent.sh'
  g:simpleremote_large_file_bytes = 64
  execute 'SimpleRemoteConnect ssh ' .. TARGET .. ' ' .. fnameescape(BASE)
  assert_true(WaitFor(Ready))
  writefile(['grow'], flag)
  messages clear
  g:VimrcRemoteOpen(path)
  assert_true(WaitFor(() => MessagesMatch('snapshot exceeds byte limit')))
  assert_notequal(repeat('G', 500), getline(1), 'must not load an over-limit prefix/file')
  assert_true(empty(get(b:, 'vimrc_remote', {})), 'failed snapshot cannot establish save baseline')
  assert_false(empty(get(b:, 'vimrc_remote_deferred', {})), 'growth refusal offers explicit Load immediately')
  SimpleRemoteLoad
  assert_true(WaitFor(() => getline(1) ==# repeat('G', 500)))
  delete(flag)
  writefile(['small'], path)
  g:VimrcRemoteOpen(path)
  assert_true(WaitFor(() => getline(1) ==# 'small'))
  setline(1, 'local edits')
  var original = bufnr()
  var baseline = deepcopy(b:vimrc_remote)
  writefile(['grow'], flag)
  SimpleRemoteCompare
  assert_true(WaitFor(() => get(b:, 'simpleremote_compare_status', '') ==# 'error'))
  assert_match('snapshot exceeds byte limit', getline(2))
  tabclose
  assert_true(&modified)
  assert_equal('local edits', getline(1))
  assert_equal(baseline, b:vimrc_remote)
  SimpleRemoteCompare!
  assert_true(WaitFor(() => get(b:, 'simpleremote_compare_status', '') ==# 'ready'))
  assert_equal(repeat('G', 500), getline(1))
  tabclose
  assert_equal(original, bufnr())
  setlocal nomodified
  silent! bwipeout!
  SimpleRemoteDisconnect
  unlet g:simpleremote_agent_source g:simpleremote_large_file_bytes
  g:simpleremote_agent = prior_agent
  delete(flag)
enddef

def ReadTimeoutIsReported()
  # Inject delay into the read operation itself: user commands now run on an
  # isolated transport and must no longer hold up the agent's file requests.
  var prior_agent = g:simpleremote_agent
  var slow_agent = BASE .. '/slow-agent.sh'
  var source = readfile(REPO .. '/bin/simpleremote-agent.sh')
  insert(source, '      sleep 2', index(source, '    read-snapshot|read-snapshot-limited)') + 1)
  writefile(source, slow_agent)
  g:simpleremote_agent_source = slow_agent
  g:simpleremote_agent = AGENT_DIR .. '/slow/simpleremote-agent.sh'
  execute 'SimpleRemoteConnect ssh ' .. TARGET .. ' ' .. fnameescape(BASE)
  assert_true(WaitFor(Ready), 'timeout: workspace did not become ready')

  g:simpleremote_request_timeout = 200
  messages clear
  g:VimrcRemoteOpen(BASE .. '/utf8.txt')
  assert_true(WaitFor(() => MessagesMatch('request timed out: read'), 3.0),
    'timed-out read did not report the timeout: ' .. execute('messages'))
  assert_false(MessagesMatch('E1013'),
    'timed-out read aborted with a type error: ' .. execute('messages'))

  unlet g:simpleremote_request_timeout
  sleep 2200m
  g:VimrcRemoteOpen(BASE .. '/utf8.txt')
  assert_true(WaitFor(() => !empty(get(b:, 'vimrc_remote', {}))))
  setline(1, 'preserve through disconnect')
  var original = bufnr()
  var baseline = deepcopy(b:vimrc_remote)
  SimpleRemoteCompare
  var closing_target = bufnr()
  sleep 100m
  setbufline(original, 1, 'new edit during comparison')
  tabclose
  sleep 2200m
  assert_false(bufexists(closing_target))
  assert_equal(original, bufnr(), 'late reply must not reopen or steal focus')
  assert_equal('new edit during comparison', getline(1))
  assert_equal(baseline, b:vimrc_remote)
  setline(1, 'preserve through disconnect')
  SimpleRemoteCompare
  var target = bufnr()
  SimpleRemoteDisconnect
  assert_true(WaitFor(() => getbufvar(target, 'simpleremote_compare_status', '') ==# 'error'))
  assert_equal(baseline, getbufvar(original, 'vimrc_remote'))
  assert_true(getbufvar(original, '&modified'))
  assert_equal('preserve through disconnect', getbufline(original, 1)[0])
  tabclose
  setlocal nomodified
  unlet g:simpleremote_agent_source
  g:simpleremote_agent = prior_agent
  silent! bwipeout!
  SimpleRemoteDisconnect
  assert_true(WaitFor(() => get(g:, 'simpleremote_status', '') ==# 'disconnected'))
enddef

# A file past g:simpleremote_large_file_bytes is not read on sight: the buffer
# holds a hint, nothing has crossed the transport, and the read happens only
# once the user confirms it.
def LargeFileWaitsForConfirmation()
  execute 'SimpleRemoteConnect ssh ' .. TARGET .. ' ' .. fnameescape(BASE)
  assert_true(WaitFor(Ready), 'deferred: workspace did not become ready')

  g:simpleremote_large_file_bytes = 64
  g:VimrcRemoteOpen(BASE .. '/large.txt')
  assert_true(WaitFor(() => getline(1) =~# 'has not been read'),
    'the oversized file was not deferred')
  assert_match('501 B, over the 64 B', join(getline(1, '$'), "\n"),
    'the hint does not say what it measured')
  assert_true(empty(get(b:, 'vimrc_remote', {})),
    'a deferred buffer must not claim to be backed by the file')
  assert_false(&modifiable, 'a deferred buffer is not editable')
  assert_equal('', &filetype, 'a deferred buffer must not detect a filetype')
  assert_match('SimpleRemoteLoad', maparg('<CR>', 'n'),
    'the hint does not offer its confirmation')

  # Saving the hint over the file it stands for is the one mistake that would
  # cost data, so the write is refused instead.
  silent! write
  assert_equal([repeat('L', 500)], readfile(BASE .. '/large.txt'),
    'writing a deferred buffer replaced the remote file')

  # A failed explicit load retains its hint and can be retried without reopen.
  var deferred_buf = bufnr()
  delete(BASE .. '/large.txt')
  SimpleRemoteLoad
  var first_request = b:vimrc_remote_read.request_id
  SimpleRemoteLoad
  assert_equal(first_request, b:vimrc_remote_read.request_id, 'duplicate Load replaced the active request')
  assert_true(WaitFor(() => empty(get(b:, 'vimrc_remote_read', {}))))
  assert_false(empty(get(b:, 'vimrc_remote_deferred', {})))
  assert_false(&modifiable)
  assert_match('SimpleRemoteLoad', maparg('<CR>', 'n'))
  writefile([repeat('L', 500)], BASE .. '/large.txt')
  SimpleRemoteLoad
  hide enew
  assert_true(WaitFor(() => getbufline(deferred_buf, 1) ==# [repeat('L', 500)]),
    'hidden deferred load failed')
  execute 'buffer ' .. deferred_buf
  assert_true(WaitFor(() => getline(1) ==# repeat('L', 500)),
    'the confirmed read did not land')
  assert_equal(BASE .. '/large.txt', get(get(b:, 'vimrc_remote', {}), 'path', ''))
  assert_true(&modifiable, 'the loaded buffer stayed read-only')
  assert_equal('', maparg('<CR>', 'n'), 'the confirmation mapping outlived it')
  assert_true(empty(get(b:, 'vimrc_remote_deferred', {})))

  # Reopening a deferred hint after shrink must recover without manual Load.
  silent! bwipeout!
  g:VimrcRemoteOpen(BASE .. '/large.txt')
  assert_true(WaitFor(() => !empty(get(b:, 'vimrc_remote_deferred', {}))))
  writefile(['shrunk'], BASE .. '/large.txt')
  g:VimrcRemoteOpen(BASE .. '/large.txt')
  assert_true(WaitFor(() => getline(1) ==# 'shrunk'), 'deferred reopen could not replace readonly hint')
  assert_true(&modifiable)
  assert_equal('', maparg('<CR>', 'n'))
  assert_true(empty(get(b:, 'vimrc_remote_deferred', {})))
  writefile([repeat('L', 500)], BASE .. '/large.txt')

  # Under the limit nothing changes: the file is simply there.
  g:simpleremote_large_file_bytes = 1048576
  g:VimrcRemoteOpen(BASE .. '/utf8.txt')
  assert_true(WaitFor(() => getline(1) ==# 'plain'),
    'a small file did not open directly')
  assert_true(empty(get(b:, 'vimrc_remote_deferred', {})))

  unlet g:simpleremote_large_file_bytes
  silent! bwipeout!
  silent! bwipeout!
  SimpleRemoteDisconnect
  assert_true(WaitFor(() => get(g:, 'simpleremote_status', '') ==# 'disconnected'))
enddef

# A request line the bridge cannot parse used to be reported on stderr and
# nothing else, so Vim's pending entry for it was resolved only by the request
# timeout — a write that neither succeeded nor failed.  The id is in the line;
# the reply has to come back carrying it.  Driven against the binary directly,
# because the plugin itself only ever sends lines json_encode() produced.
def MalformedRequestsAreAnswered()
  var replies: list<string> = []
  var job = job_start([g:jvide_daemon_path, 'simpleremote',
    'agent', '--kind', 'ssh', '--target', TARGET,
    '--agent', REPO .. '/bin/simpleremote-agent.sh', '--protocol', 'json'], {
      in_io: 'pipe', out_io: 'pipe', err_io: 'pipe',
      out_mode: 'nl', err_mode: 'nl',
      out_cb: (_, line) => add(replies, line),
    })
  assert_equal('run', job_status(job), 'the bridge did not start')
  var channel = job_getchannel(job)

  # A valid request first, so a reply proves the bridge is up and talking.
  ch_sendraw(channel, '{"id":16,"op":"ping"}' .. "\n")
  assert_true(WaitFor(() => len(replies) >= 1), 'the bridge answered no ping')

  # `content` typed wrong: serde refuses the request, the id is still readable.
  ch_sendraw(channel,
    json_encode({id: 17, op: 'write', path: BASE .. '/invalid.txt', content: ['a']}) .. "\n")
  assert_true(WaitFor(() => len(replies) >= 2),
    'a malformed request line was never answered: ' .. string(replies))
  var answer = json_decode(replies[1])
  assert_equal(17, answer.id, 'the reply did not carry the id from the line')
  assert_false(answer.ok, 'a malformed request was answered with success')
  assert_match('invalid request', answer.data)

  # And the bridge is still serving after refusing that line.
  ch_sendraw(channel, '{"id":18,"op":"ping"}' .. "\n")
  assert_true(WaitFor(() => len(replies) >= 3),
    'the bridge stopped serving after a malformed line')
  assert_equal(18, json_decode(replies[2]).id)

  job_stop(job, 'kill')
  assert_true(WaitFor(() => job_status(job) !=# 'run'), 'the bridge did not exit')
enddef

# A new agent must still serve the operation names an old Vim side sends.
def BundledAgentKeepsLegacyListingOperations()
  var replies: list<string> = []
  var job = job_start([REPO .. '/bin/simpleremote-agent.sh'], {
    in_io: 'pipe', out_io: 'pipe', err_io: 'pipe', out_mode: 'nl', err_mode: 'nl',
    out_cb: (_, line) => add(replies, line),
  })
  assert_equal('run', job_status(job), 'bundled agent did not start directly')
  var payload = system('base64', BASE .. '/dir')->substitute('\n', '', 'g')
  ch_sendraw(job_getchannel(job), "71\tlist-meta\t" .. payload .. "\n")
  assert_true(WaitFor(() => !empty(replies)), 'legacy list-meta was not answered')
  var fields = split(replies[0], "\t", 1)
  assert_equal(3, len(fields), 'legacy list-meta reply framing changed')
  assert_equal('ok', fields[1])
  var listing = system('base64 -d', fields[2])
  assert_match('top\.txt\tf\t', listing,
    'new bundled agent no longer serves an old client list-meta request')
  job_stop(job, 'kill')
  assert_true(WaitFor(() => job_status(job) !=# 'run'))
enddef

# A write to a FIFO must be refused, not cp'ed: cp waits for a writer and
# freezes this serial agent, including every later ping/read/save request.
def AgentRefusesSpecialWriteTargets()
  if !has('unix') || !executable('mkfifo')
    return
  endif
  var fifo = BASE .. '/write-target.fifo'
  system('mkfifo ' .. shellescape(fifo))
  assert_equal(0, v:shell_error)
  var replies: list<string> = []
  var job = job_start([REPO .. '/bin/simpleremote-agent.sh'], {
    in_io: 'pipe', out_io: 'pipe', err_io: 'pipe', out_mode: 'nl', err_mode: 'nl',
    out_cb: (_, line) => add(replies, line),
  })
  var data = system('base64', 'replacement')->substitute('\n', '', 'g')
  var payload = system('base64', fifo .. "\t" .. data)->substitute('\n', '', 'g')
  ch_sendraw(job_getchannel(job), "72\twrite\t" .. payload .. "\n73\tping\t\n")
  var responsive = WaitFor(() => len(replies) >= 2, 1.0)
  assert_true(responsive, 'FIFO write blocked the agent and its following ping')
  if !responsive
    # Unblock the old implementation's cp so a failing regression leaks no
    # child process. This fixture is ours; no user FIFO is touched.
    var writer = job_start(['sh', '-c', 'printf x > ' .. shellescape(fifo)])
    WaitFor(() => job_status(writer) !=# 'run')
    WaitFor(() => len(replies) >= 2)
    job_stop(writer, 'kill')
  endif
  if len(replies) >= 2
    assert_equal('error', split(replies[0], "\t", 1)[1],
      'a non-regular write target was reported as saved')
    assert_equal('73', split(replies[1], "\t", 1)[0])
    assert_equal('ok', split(replies[1], "\t", 1)[1])
  endif
  assert_equal('fifo', getftype(fifo), 'write replaced a special file')
  job_stop(job, 'kill')
  assert_true(WaitFor(() => job_status(job) !=# 'run'))
enddef

# The inverse upgrade order: an old agent rejects the encoded operation, and
# the new Vim side retries list-meta without losing metadata.
def OldAgentListingFallbackWorks()
  var prior_agent = g:simpleremote_agent
  var prior_daemon = g:simpleremote_use_daemon
  var prior_op_log = $SIMPLEREMOTE_TEST_LEGACY_OP_LOG
  var op_log = tempname()
  $SIMPLEREMOTE_TEST_LEGACY_OP_LOG = op_log
  var old_agent = REPO .. '/tests/fixtures/legacy-list-agent.sh'
  setfperm(old_agent, 'rwxr-xr-x')
  try
    g:simpleremote_use_daemon = 0
    g:simpleremote_agent = old_agent
    g:simpleremote_agent_source = BASE .. '/missing-agent-source'
    execute 'SimpleRemoteConnect ssh ' .. TARGET .. ' ' .. fnameescape(BASE)
    assert_true(WaitFor(Ready), 'old-agent fallback workspace did not become ready')

    var done = false
    var listing: any = []
    g:SimpleRemoteListDirectory('dir', (ok, entries) => {
      listing = ok ? entries : 'ERR ' .. string(entries)
      done = true
    })
    assert_true(WaitFor(() => done), 'old-agent listing fallback did not finish')
    assert_equal(v:t_list, type(listing), string(listing))
    assert_equal('legacy.txt', listing[0].name)
    assert_equal(6, listing[0].size)
    assert_equal(123, listing[0].mtime)

    done = false
    g:SimpleRemoteListDirectory('dir', (ok, entries) => {
      listing = ok ? entries : 'ERR ' .. string(entries)
      done = true
    })
    assert_true(WaitFor(() => done), 'cached old-agent listing did not finish')
    assert_equal(1, count(readfile(op_log), 'list-meta-encoded'),
      'encoded-list support was probed again after the old agent rejected it')
    assert_equal(2, count(readfile(op_log), 'list-meta'),
      'the cached fallback did not use list-meta directly')
  finally
    silent! SimpleRemoteDisconnect
    unlet! g:simpleremote_agent_source
    g:simpleremote_agent = prior_agent
    g:simpleremote_use_daemon = prior_daemon
    $SIMPLEREMOTE_TEST_LEGACY_OP_LOG = prior_op_log
    delete(op_log)
  endtry
enddef

def Run()
  var capabilities = g:SimpleRemoteRuntimeCapabilities()
  assert_equal(3, get(capabilities, 'bridge_protocol', 0),
    'runtime does not advertise the bridge protocol')
  assert_true(index(get(capabilities, 'actions', []), 'upload') >= 0)

  MalformedRequestsAreAnswered()
  BundledAgentKeepsLegacyListingOperations()
  AgentRefusesSpecialWriteTargets()
  Exercise('json', AGENT_DIR .. '/json/simpleremote-agent.sh')
  MetadataProbeSafety()
  GrowthAfterProbeIsBounded()
  ReadTimeoutIsReported()
  LargeFileWaitsForConfirmation()

  # The same contract without any runtime: Vim drives ssh and base64 itself,
  # and bootstraps the agent through the same heredoc launcher.
  g:simpleremote_use_daemon = 0
  g:simpleremote_agent = AGENT_DIR .. '/legacy/simpleremote-agent.sh'
  Exercise('legacy', AGENT_DIR .. '/legacy/simpleremote-agent.sh')
  LargeFileWaitsForConfirmation()
  MetadataProbeSafety()
  GrowthAfterProbeIsBounded()
  OldAgentListingFallbackWorks()

  # An installed agent that drifted is replaced on the next connection.
  writefile(['#!/bin/sh', 'exit 9'], AGENT_DIR .. '/legacy/simpleremote-agent.sh')
  execute 'SimpleRemoteConnect ssh ' .. TARGET .. ' ' .. fnameescape(BASE)
  assert_true(WaitFor(Ready), 'reconnect over a drifted agent failed')
  assert_equal(readfile(REPO .. '/bin/simpleremote-agent.sh'),
    readfile(AGENT_DIR .. '/legacy/simpleremote-agent.sh'),
    'drifted agent was not replaced')
enddef

var failure = ''
try
  Run()
catch
  failure = v:exception .. ' @ ' .. v:throwpoint
finally
  silent! SimpleRemoteDisconnect
  delete(BASE, 'rf')
  delete(AGENT_DIR, 'rf')
endtry
if !empty(failure)
  add(v:errors, failure)
endif
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
