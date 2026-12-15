vim9script

set nocompatible nomore
const ROOT = fnamemodify(expand('<sfile>'), ':p:h:h')
const HOME = tempname()
mkdir(HOME, 'p')
execute 'set runtimepath^=' .. fnameescape(ROOT)
g:simpleplug_auto_install = 0
g:simpleplug_activate_on_install = 0
g:simpleplug_daemon_path = ROOT .. '/tests/fake_plug_daemon.py'
g:simpleplug_sync_timeout = 10
runtime plugin/simpleplug.vim

def Run()
  var origin = win_getid()
  setqflist([], ' ', {title: 'keep quickfix', items: [{text: 'build failure'}]})
  var quickfix = getqflist({all: 1})
  setloclist(0, [], ' ', {title: 'first', items: [{text: 'one'}]})
  setloclist(0, [], ' ', {title: 'second', items: [{text: 'two'}]})
  silent lolder
  var first = getloclist(0, {all: 1})
  assert_equal(0, simpleplug#FailureCount())
  assert_match('no failures', execute('PlugFailures'))
  assert_equal(first, getloclist(0, {all: 1}))
  assert_false(simpleplug#core#IsRunning())

  simpleplug#Begin(HOME)
  var url = 'https://user:private@example.invalid/project?token=private'
  simpleplug#Plug(url, {as: 'network'})
  simpleplug#Plug('fixture/build', {do: 'echo private'})
  simpleplug#Plug('fixture/good')
  simpleplug#End()
  $FAKE_PLUG_FAIL = 'network,build'
  $FAKE_PLUG_ERRORS = json_encode({network: 'Could not resolve host: ' .. url,
    build: "hook failed: secret\nAuthorization: private"})
  $FAKE_PLUG_DELAY_MS = '100'
  PlugInstall
  assert_match('still running', execute('PlugFailures'))
  assert_equal(first, getloclist(origin, {all: 1}))
  simpleplug#Await(10)
  assert_equal(2, simpleplug#FailureCount())
  assert_true(simpleplug#CanRetry())
  g:simpleplug_last_result = {mode: url, failed: [{name: url, message: 'private'}]}
  var manager = win_getid()
  var manager_list = getloclist(0, {all: 1})
  PlugFailures!
  assert_equal(manager, win_getid())
  assert_equal(manager_list, getloclist(0, {all: 1}))
  var report = getloclist(origin, {all: 1})
  assert_equal(0, report.winid)
  assert_equal(3, report.nr)
  assert_equal('SimplePlug failures (install)', report.title)
  assert_equal(2, report.size)
  assert_match('^build: hook failed.*:PlugHook', report.items[0].text)
  assert_match('^network: network error', report.items[1].text)
  assert_notmatch('private\|secret\|https:\|Authorization', string(report))
  assert_true(simpleplug#CanRetry())
  execute 'normal F'
  assert_true(getloclist(origin, {winid: 0}).winid > 0)
  assert_equal(report.id, getloclist(origin, {id: 0}).id)
  simpleplug#UIClose()
  simpleplug#Stop()
  for _ in range(200)
    if !simpleplug#core#IsRunning()
      break
    endif
    sleep 10m
  endfor
  assert_false(simpleplug#core#IsRunning())
  lclose
  assert_equal(origin, win_getid())
  PlugFailures!
  assert_false(simpleplug#core#IsRunning())
  assert_equal(report.id, getloclist(0, {id: 0}).id)
  setloclist(0, [], 'r', {title: 'consumer', items: [{text: 'edited'}]})
  PlugFailures!
  assert_equal(4, getloclist(0, {nr: 0}).nr)
  silent lolder
  assert_equal('edited', getloclist(0)[0].text)
  silent lolder
  assert_equal('two', getloclist(0)[0].text)
  silent lolder
  assert_equal('one', getloclist(0)[0].text)

  $FAKE_PLUG_FAIL = ''
  PlugRetry
  assert_equal(0, simpleplug#FailureCount())
  simpleplug#Await(10)
  simpleplug#UIClose()
  assert_equal(0, simpleplug#FailureCount())
  assert_match('no failures', execute('PlugFailures'))
  assert_equal(first.id, getloclist(0, {id: 0}).id)
  assert_equal(quickfix, getqflist({all: 1}))
enddef

try
  Run()
catch
  add(v:errors, v:exception .. ' at ' .. v:throwpoint)
finally
  simpleplug#Stop()
  delete(HOME, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
