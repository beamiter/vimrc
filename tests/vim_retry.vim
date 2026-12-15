vim9script

set nocompatible nomore
const ROOT = fnamemodify(expand('<sfile>'), ':p:h:h')
const HOME = tempname()
mkdir(HOME, 'p')
execute 'set runtimepath^=' .. fnameescape(ROOT)
g:simpleplug_auto_install = 0
g:simpleplug_daemon_path = ROOT .. '/tests/fake_plug_daemon.py'
g:simpleplug_sync_timeout = 10
runtime plugin/simpleplug.vim
$FAKE_PLUG_DUMP = HOME .. '/requests'

def Register(second: string = 'local/base')
  simpleplug#Begin(HOME)
  simpleplug#Plug('local/app', {dependencies: ['library']})
  simpleplug#Plug('local/library', {dependencies: ['base']})
  simpleplug#Plug(second, {as: 'base'})
  simpleplug#Plug('local/independent')
  simpleplug#End()
enddef

def Batches(): list<any>
  return filter(mapnew(readfile($FAKE_PLUG_DUMP), (_, line) => json_decode(line)),
    (_, request) => index(['install', 'update'], request.type) >= 0)
enddef

def Run()
  assert_false(simpleplug#CanRetry())
  assert_match('nothing to retry', execute('PlugRetry!'))
  assert_false(simpleplug#core#IsRunning())
  g:activation = []
  for name in ['base', 'library', 'app', 'independent']
    var dir = HOME .. '/' .. name .. '.src/plugin'
    mkdir(dir, 'p')
    writefile(["call add(g:activation, '" .. name .. "')"], dir .. '/entry.vim')
  endfor
  Register()
  $FAKE_PLUG_FAIL = 'base,library'
  $FAKE_PLUG_DELAY_MS = '100'
  PlugInstall
  assert_false(simpleplug#CanRetry())
  assert_match('still running', execute('PlugRetry'))
  simpleplug#Await(10)
  assert_equal(['independent'], g:activation)
  assert_true(simpleplug#CanRetry())
  simpleplug#UIClose()
  simpleplug#Stop()
  # The public report can be edited by another plugin. It cannot determine
  # the request sent by Retry, even after the UI has closed.
  g:simpleplug_last_result.failed = [{name: 'independent'}]
  $FAKE_PLUG_FAIL = ''
  PlugRetry!
  var batches = Batches()
  assert_equal(2, len(batches))
  assert_equal('install', batches[-1].type)
  assert_equal(['base', 'library'], mapnew(batches[-1].plugins, (_, plug) => plug.name))
  assert_equal(['independent', 'base', 'library', 'app'], g:activation)
  assert_equal(2, simpleplug#LastResult().total)
  assert_equal(0, simpleplug#LastResult().errors)
  assert_false(simpleplug#CanRetry())
  assert_match('nothing to retry', execute('PlugRetry!'))

  simpleplug#Stop()
  $FAKE_PLUG_FAIL = 'base'
  PlugUpdate! base independent
  simpleplug#UIClose()
  simpleplug#Stop()
  assert_true(simpleplug#CanRetry())
  Register('local/new-base')
  assert_false(simpleplug#CanRetry())
  assert_match('registration changed', execute('PlugRetry!'))
  assert_false(simpleplug#core#IsRunning())
  Register()
  assert_true(simpleplug#CanRetry())
  $FAKE_PLUG_FAIL = ''
  PlugRetry
  simpleplug#Await(10)
  batches = Batches()
  assert_equal(4, len(batches))
  assert_equal('update', batches[-1].type)
  assert_equal(['base'], mapnew(batches[-1].plugins, (_, plug) => plug.name))
  assert_false(simpleplug#CanRetry())

  # Restores and rollbacks use modified pins. Never reinterpret them as a
  # normal update or silently remove the pin when R is pressed.
  simpleplug#Stop()
  $FAKE_PLUG_FAIL = 'base'
  var snap = HOME .. '/snapshot.json'
  writefile([json_encode({base: repeat('a', 40)})], snap)
  simpleplug#Restore(snap)
  simpleplug#Await(10)
  assert_equal(1, simpleplug#LastResult().errors)
  assert_false(simpleplug#CanRetry())
  assert_match('nothing to retry', execute('call simpleplug#UIRetry()'))
  assert_equal(5, len(Batches()))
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
