vim9script

# Exercise the installed runtime and real Rust daemon without a network or
# project-specific executables. Ex mode skips VimEnter, so explicitly start
# each service through its public entry point.
set nomore columns=120 lines=45
g:simpleminimap_debounce = 0
enew!
setline(1, ['fn main() {', '    println!("JVide 中文");', '}'])

def WaitFor(Ready: func(): bool, label: string)
  var started = reltime()
  while !Ready() && reltimefloat(reltime(started)) < 5.0
    sleep 10m
  endwhile
  if !Ready()
    writefile([label, string(jvide#daemon#Status()),
      string(simplefinder#core#Health()), string(simplemarkdown#core#Health()),
      string(simpleminimap#DebugStatus())], '/dev/stderr')
    cquit 1
  endif
enddef

def Rendered(): bool
  var state = simpleminimap#DebugStatus()
  return state.backend_ready && len(state.sessions) == 1
    && len(values(state.sessions)[0].rows) == 3
enddef

simplefinder#Restart()
assert_true(simplemarkdown#EnsureDaemon())
SimpleMinimapOpen
WaitFor(() => simplefinder#core#Negotiated() && simplemarkdown#core#Negotiated(),
  'Finder and Markdown handshakes')
WaitFor(Rendered, 'Minimap greeting and multiline frame')

var host = jvide#daemon#Status()
assert_true(host.running && host.pid > 0)
for service in ['simplefinder', 'simplemarkdown', 'simpleminimap']
  assert_equal(1, count(host.services, service), service)
endfor
assert_equal(host.path, simpleminimap#DebugStatus().backend_path)
assert_equal(host.path, simplemarkdown#core#ExePath())
assert_equal(host.path, simplefinder#core#ExePath())

# Reuse the same request ID across services. A reply routed by ID alone would
# attribute the wrong capabilities, or lose one callback entirely.
var responses: dict<any> = {}
var ping = {type: 'ping', id: 711}
def Receive(name: string, reply: dict<any>)
  responses[name] = reply
enddef
assert_equal(711, simplefinder#core#Request(ping, function(Receive, ['finder']), 3000))
assert_equal(711, simplemarkdown#core#Request(ping, function(Receive, ['markdown']), 3000))
WaitFor(() => len(responses) == 2, 'Concurrent requests')
assert_true(get(get(responses.finder, 'capabilities', {}), 'files', false))
assert_true(get(get(responses.markdown, 'capabilities', {}), 'render', false))

# A logical restart must not tear down the other channels.
var first = simplefinder#core#Health().session
var markdown = simplemarkdown#core#Health().session
assert_notequal('', first)
assert_notequal(first, markdown)
simplefinder#Restart()
WaitFor(() => simplefinder#core#Negotiated() && simplefinder#core#Health().session !=# first,
  'Finder restart')
assert_equal(host.pid, jvide#daemon#Status().pid)
assert_equal(markdown, simplemarkdown#core#Health().session)
assert_true(simplemarkdown#core#Ready())
assert_true(Rendered())
# Terminate only the job this test Vim owns. Both supervisors must reconnect
# to one replacement, even when their restart timers fire in the same tick.
var owned = filter(job_info(), (_, j) => get(job_info(j), 'process', 0) == host.pid)
assert_equal(1, len(owned))
if !empty(owned)
  assert_true(job_stop(owned[0], 'kill'))
  WaitFor(() => jvide#daemon#Status().pid != host.pid
    && simplefinder#core#Negotiated() && simplemarkdown#core#Negotiated(),
    'Shared process recovery')
  WaitFor(Rendered, 'Minimap recovery')
  host = jvide#daemon#Status()
  assert_true(host.pid > 0)
  assert_notequal(markdown, simplemarkdown#core#Health().session)
  assert_equal(1, count(host.services, 'simplefinder'))
  assert_equal(1, count(host.services, 'simplemarkdown'))
endif
simplefinder#Stop()
assert_equal(0, count(jvide#daemon#Status().services, 'simplefinder'))
assert_equal(host.pid, jvide#daemon#Status().pid)
SimpleMinimapClose
simplemarkdown#Stop()

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
