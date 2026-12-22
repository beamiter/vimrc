vim9script

# Use only Ping, never Get or Set. Ask the OS for an unused loopback port
# and read it from our daemon's readiness message before loading the plugin.
set nocompatible nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
const PID_FILE = tempname()
const TOKEN = trim(system('python3 -c "import secrets; print(secrets.token_hex(24))"'))
var logs: list<string> = []

def WaitForAddress(server: job): string
  var started = reltime()
  while job_status(server) ==# 'run' && reltimefloat(reltime(started)) < 5.0
    var address = matchstr(join(logs, "\n"), 'Listening on \zs127\.0\.0\.1:[1-9]\d*')
    if !empty(address)
      return address
    endif
    sleep 10m
  endwhile
  throw 'SimpleClipboard failed to listen: ' .. string(logs)
enddef

def Run()
  if v:shell_error || len(TOKEN) != 48
    throw 'Could not generate a private test token'
  endif
  var server = job_start([g:jvide_daemon_path, 'simpleclipboard'], {
    in_io: 'null', out_mode: 'nl', err_io: 'out', stoponexit: 'term',
    out_cb: (_, line) => add(logs, line),
    env: {SIMPLECLIPBOARD_ADDR: '127.0.0.1:0', SIMPLECLIPBOARD_TOKEN: TOKEN,
      SIMPLECLIPBOARD_PID_FILE: PID_FILE, RUST_LOG: 'info'},
  })
  try
    var address = WaitForAddress(server)
    g:simpleclipboard_address = address
    g:simpleclipboard_token = TOKEN
    g:simpleclipboard_daemon_enabled = 1
    g:simpleclipboard_daemon_autostart = 0
    g:simpleclipboard_daemon_autostop = 0
    g:simpleclipboard_auto_copy = 0
    g:simpleclipboard_disable_osc52 = 1
    runtime plugin/simpleclipboard.vim

    # SimpleCopyHealth invokes the simpleclipboard-client CLI using our token.
    var health = execute('SimpleCopyHealth')
    assert_true(stridx(health, 'daemon: reachable; address=' .. address .. '; token=configured') >= 0, health)
    assert_true(stridx(health, 'daemon executable: ' .. g:jvide_daemon_path) >= 0, health)
    assert_equal(-1, stridx(health, TOKEN))
    assert_equal('none', simpleclipboard#LastCopy().outcome)
  finally
    if job_status(server) ==# 'run'
      job_stop(server, 'term')
      var started = reltime()
      while job_status(server) ==# 'run' && reltimefloat(reltime(started)) < 2.0
        sleep 10m
      endwhile
      if job_status(server) ==# 'run'
        job_stop(server, 'kill')
        add(v:errors, 'SimpleClipboard ignored SIGTERM')
      endif
    endif
    assert_false(filereadable(PID_FILE), 'SimpleClipboard left a stale PID file')
  endtry
enddef

try
  Run()
catch
  add(v:errors, v:exception .. ' @ ' .. v:throwpoint)
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
