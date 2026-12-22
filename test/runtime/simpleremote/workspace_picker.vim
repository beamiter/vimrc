vim9script

set nocompatible
set nomore

const REPO = $SIMPLEREMOTE_TEST_ROOT
const BASE = tempname()
mkdir(BASE, 'p', 0o700)
$SIMPLEREMOTE_PICKER_FIXTURE = BASE
$SIMPLEREMOTE_TEST_TARGET = "fixture-alias"
$PATH = BASE .. ':' .. REPO .. '/tests/fixtures:' .. $PATH
writefile([
  '#!/bin/sh',
  'set -eu',
  'if [ "$1" = exec ]; then',
  '  [ "$#" = 6 ] && [ "$2" = -i ] && [ "$3" = live ] && [ "$4" = sh ] && [ "$5" = -c ]',
  '  exec sh -c "$6"',
  'fi',
  '[ "$#" = 3 ] && [ "$1" = ps ] && [ "$2" = --format ]',
  '[ "$3" = ''{{.Names}}\t{{.Image}}'' ]',
  'cd "$SIMPLEREMOTE_PICKER_FIXTURE"',
  'echo started > started',
  'if [ -f slow ]; then exec sleep 2; fi',
  'if [ -f fail ]; then printf "partial\timage\n"; exit 1; fi',
  'i=0; while [ ! -f release ]; do sleep 0.02; i=$((i + 1)); [ "$i" -lt 100 ] || exit 2; done',
  'printf "known\tignored\n"',
  'printf "live\timage:stable\n"',
], BASE .. '/docker')
setfperm(BASE .. '/docker', 'rwx------')
writefile(['Host fixture-alias'], BASE .. '/ssh_config')
g:simpleremote_ssh_config_files = [BASE .. '/ssh_config']
g:simpleremote_history_file = BASE .. '/recent.json'
g:simpleremote_profiles = {existing: {kind: 'docker', target: 'known'}}
g:simpleremote_container_discovery_timeout_ms = 2000
g:simpleremote_use_daemon = 0
g:simpleremote_use_sshfs = 'never'
g:simpleremote_change_directory = 'none'
g:simpleremote_workspace_mode = 'virtual'
g:simpleremote_open_tree_on_connect = 0
g:simpleremote_agent = REPO .. '/bin/simpleremote-agent.sh'
execute 'set runtimepath^=' .. fnameescape(REPO)
runtime plugin/simpleremote.vim

def WaitFor(Predicate: func(): bool): bool
  var start = reltime()
  while reltimefloat(reltime(start)) < 3.0
    if Predicate()
      return true
    endif
    sleep 10m
  endwhile
  return false
enddef

def Picker(): number
  return get(popup_list(), 0, -1)
enddef

def Rows(popup: number): list<string>
  return getbufline(winbufnr(popup), 1, '$')
enddef

def Run()
  const initial = ['[docker] existing  known', '[ssh] fixture-alias',
    'Enter SSH target…', 'Enter Docker container…']
  # A blocked Docker process cannot hold up the Vim command. Its result is
  # released only after the picker is visible and the cursor has moved.
  SimpleRemoteConnect
  var popup = Picker()
  assert_true(popup > 0)
  if assert_equal(initial, Rows(popup), 'local entries must precede Docker discovery') != 0
    return
  endif
  assert_true(WaitFor(() => filereadable(BASE .. '/started')))
  win_execute(popup, 'call cursor(3, 1)')
  writefile([], BASE .. '/release')
  assert_true(WaitFor(() => index(Rows(popup), '[docker] live  image:stable') >= 0))
  assert_equal(initial + ['[docker] live  image:stable'], Rows(popup))
  assert_equal(3, getcurpos(popup)[1])
  popup_close(popup, -1)
  # The same fixture also verifies the Docker file read path without a daemon.
  writefile(['Docker picker regression'], BASE .. '/docker-note.txt')
  execute 'SimpleRemoteConnect docker live ' .. fnameescape(BASE)
  assert_true(WaitFor(() => get(g:, 'simpleremote_status', '') ==# 'docker:live'))
  g:VimrcRemoteOpen(BASE .. '/docker-note.txt')
  assert_true(WaitFor(() => getline(1) ==# 'Docker picker regression'))
  SimpleRemoteDisconnect
  delete(g:simpleremote_history_file)

  delete(BASE .. '/release')
  delete(BASE .. '/started')
  writefile([], BASE .. '/slow')
  g:simpleremote_container_discovery_timeout_ms = 150
  SimpleRemoteConnect
  popup = Picker()
  assert_true(WaitFor(() => get(popup_getoptions(popup), 'title', '') =~# 'timed out'))
  assert_equal(initial, Rows(popup))
  popup_close(popup, -1)

  # Dismiss/reopen while listing; the replacement keeps its own state.
  delete(BASE .. '/started')
  g:simpleremote_container_discovery_timeout_ms = 2000
  SimpleRemoteConnect
  popup = Picker()
  assert_true(WaitFor(() => filereadable(BASE .. '/started')))
  popup_close(popup, -1)
  assert_equal([], popup_list())
  delete(BASE .. '/slow')
  writefile([], BASE .. '/fail')
  SimpleRemoteConnect
  popup = Picker()
  assert_true(WaitFor(() => get(popup_getoptions(popup), 'title', '') =~# 'Docker unavailable'))
  assert_equal(initial, Rows(popup), 'partial output from a failed listing leaked')
  popup_close(popup, -1)

  # Choosing a saved SSH workspace cancels discovery and follows the normal
  # connect/read path. The SSH fixture runs the bundled agent locally.
  delete(BASE .. '/fail')
  delete(BASE .. '/started')
  writefile([], BASE .. '/slow')
  g:simpleremote_profiles = [{kind: 'ssh', target: 'fixture-alias', root: BASE}]
  writefile(['remote picker regression'], BASE .. '/note.txt')
  SimpleRemoteConnect
  popup = Picker()
  assert_true(WaitFor(() => filereadable(BASE .. '/started')))
  popup_close(popup, 1)
  assert_true(WaitFor(() => get(g:, 'simpleremote_status', '') ==# 'ssh:fixture-alias'))
  g:VimrcRemoteOpen(BASE .. '/note.txt')
  assert_true(WaitFor(() => getline(1) ==# 'remote picker regression'))
  SimpleRemoteDisconnect
enddef

try
  Run()
catch
  add(v:errors, v:exception .. ' at ' .. v:throwpoint)
finally
  popup_clear()
  delete(BASE, 'rf')
endtry
if !empty(v:errors)
  for error in v:errors
    echomsg error
  endfor
  cquit
endif
qa!
