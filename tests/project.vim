vim9script

# Every session runs a real local Vim job. Only the workspace identities and
# source-root hook are fixtures. No credentials or network services required.
set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simpleterminal.vim

const TMP = tempname()
const A = TMP .. '/甲 same'
const B = TMP .. '/甲 same two'
const REMOTE = {id: 3, kind: 'ssh', target: 'build', root: '/srv/repo'}
mkdir(A, 'p')
mkdir(B, 'p')
var source = A
var identity: dict<any> = {}
var launched = 0
var root_error = false

# The host happens to use a directory that exists on this machine.
def g:SimpleRemoteProjectRoot(): string
  return B
enddef

def g:VimrcProjectRoot(_path: string = '', local_only: bool = false): string
  if root_error
    throw 'root discovery failed'
  endif
  return local_only ? source : g:SimpleRemoteProjectRoot()
enddef

def g:VimrcSourceWorkspace(): dict<any>
  return copy(identity)
enddef

def Provider(_cmd: string): dict<any>
  launched += 1
  return {command: ['sh', '-c', 'exec cat'], cwd: source, name: 'shell',
    remote: !empty(identity), workspace: copy(identity)}
enddef
g:SimpleTerminalSpecProvider = Provider

def Start(alias: string): number
  var buf = simpleterminal#Run('')
  assert_true(buf > 0, alias)
  simpleterminal#SetAlias(alias)
  SimpleTerminalHide
  return buf
enddef

def CheckPopup(expected: number)
  var popup = simpleterminal#State().popup
  assert_equal(expected, popup > 0 ? winbufnr(popup) : 0)
  SimpleTerminalHide
enddef

const REAL = $SIMPLETERMINAL_TEST_FINDER ==# '1'
if REAL
  execute 'set runtimepath^=' .. fnameescape(ROOT .. '/../simplefinder')
  runtime plugin/simplefinder.vim
else
  mkdir(TMP .. '/autoload', 'p')
  writefile(['function! simplefinder#Pick(spec) abort',
    'let g:picked = deepcopy(a:spec)', 'endfunction'], TMP .. '/autoload/simplefinder.vim')
  execute 'source ' .. fnameescape(TMP .. '/autoload/simplefinder.vim')
endif

def Choose()
  if REAL
    feedkeys("\<CR>", 'xt')
  else
    g:picked.Accept(g:picked.items[0], 'edit')
  endif
enddef

try
  assert_false(simpleterminal#Project())
  assert_false(simpleterminal#HasProject(A, {}))
  assert_equal(0, launched)
  SimpleTerminalNew! exec cat
  assert_equal(A, simpleterminal#State().sessions[0].cwd)
  SimpleTerminalKill
  var first = Start('@a')
  var second = Start('@b')
  SimpleTerminalProject
  CheckPopup(second)
  SimpleTerminalProject @a
  CheckPopup(first)
  source = B
  var other = Start('@other')
  source = A
  var before = simpleterminal#State()
  assert_true(simpleterminal#HasProject(A, {}))
  assert_true(simpleterminal#HasProject(B, {}))
  assert_false(simpleterminal#HasProject(TMP, {}))
  assert_equal({}, simpleterminal#WorkbenchTarget(A, {}), 'lookup must not change send target')
  assert_equal(['@a', '@b'], getcompletion('SimpleTerminalProject @', 'cmdline'))
  assert_equal(before, simpleterminal#State())
  assert_false(simpleterminal#Project('@other'))
  assert_false(simpleterminal#Project('shell'))
  CheckPopup(0)
  SimpleTerminalProject
  CheckPopup(first)
  assert_equal({buffer: first}, simpleterminal#WorkbenchTarget(A, {}))
  source = B
  SimpleTerminalProject
  CheckPopup(other)

  # Only matching rows can reach Finder. If the source changes while the
  # picker is open, accepting the old list must not switch sessions.
  source = A
  SimpleTerminalProject!
  if REAL
    assert_match('@a', join(getline(4, '$')))
    assert_match('@b', join(getline(4, '$')))
    assert_notmatch('@other', join(getline(4, '$')))
  else
    assert_equal([first, second], mapnew(g:picked.items, (_, item) => item.terminal))
  endif
  source = B
  Choose()
  CheckPopup(0)
  source = A
  SimpleTerminalProject! @a
  Choose()
  CheckPopup(first)
  SimpleTerminalProject! @a
  SimpleTerminalAlias @renamed
  Choose()
  CheckPopup(0)
  assert_equal(['@renamed'], getcompletion('SimpleTerminalProject @r', 'cmdline'))

  # Project or terminal identity must never fall back to an unrelated cwd.
  root_error = true
  assert_false(simpleterminal#Project())
  root_error = false
  setlocal buftype=nofile
  assert_false(simpleterminal#Project())
  setlocal buftype=
  file remote:///srv/repo/test.py
  setlocal buftype=acwrite
  assert_false(simpleterminal#Project())
  identity = copy(REMOTE)
  var remote = Start('@ssh')
  assert_true(simpleterminal#HasProject('', REMOTE))
  assert_false(simpleterminal#HasProject(A, {invalid: true}))
  assert_false(simpleterminal#Project('@b'))
  SimpleTerminalProject
  CheckPopup(remote)
  for change in [{id: 4}, {kind: 'docker'}, {root: '/srv'}, {target: 'test'}, {invalid: true}]
    identity = extend(copy(REMOTE), change)
    assert_false(simpleterminal#HasProject('', identity))
    assert_false(simpleterminal#Project())
  endfor
  identity = copy(REMOTE)
  SimpleTerminalProject! @ssh
  g:simpleremote_event = {event: 'SimpleRemoteDisconnected', workspace: REMOTE}
  doautocmd <nomodeline> User SimpleRemoteDisconnected
  assert_false(simpleterminal#HasProject('', identity))
  Choose()
  CheckPopup(0)
  assert_false(simpleterminal#Project())
  identity.id = 4
  g:simpleremote_workspace = copy(identity)
  doautocmd <nomodeline> User SimpleRemoteConnected
  assert_false(simpleterminal#HasProject('', REMOTE))
  SimpleTerminalProject @ssh
  CheckPopup(remote)

  enew
  source = A
  SimpleTerminalProject
  CheckPopup(first)
  var job = term_getjob(first)
  job_stop(job, 'kill')
  for _ in range(100)
    if job_status(job) ==# 'dead'
      break
    endif
    sleep 10m
  endfor
  assert_equal('dead', job_status(job))
  assert_false(simpleterminal#Project('@renamed'))
  CheckPopup(0)
  SimpleTerminalProject
  CheckPopup(second)
  assert_equal(4, launched, 'no extra shell was created')
finally
  SimpleTerminalHide
  for session in simpleterminal#State().sessions
    job_stop(term_getjob(session.bufnr), 'kill')
  endfor
  delete(TMP, 'rf')
endtry

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
