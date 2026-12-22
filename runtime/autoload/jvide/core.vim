vim9script

# Each service keeps its own request IDs, callbacks, timers and breaker.
# The transport owns the shared process and routes complete protocol lines.
import './daemon.vim' as daemon

# Set by Setup().  Recognised keys, all optional unless marked required:
#
#   name              (required) display name used in messages, e.g. 'SimpleFinder'
#   exe               legacy standalone daemon name for diagnostics
#   path_var          g: variable holding an explicit daemon path
#   debug_var         g: variable gating debug logging (truthy = log)
#   args              list<string> extra argv appended after the executable
#   env               dict<string> environment for the daemon process
#   codec             'json' (default) or 'raw' — 'raw' passes lines through
#                     verbatim and lets the plugin parse them itself
#   cwd               working directory for the daemon
#   auto_restart      bool, default true
#   max_restarts      crash-loop threshold, default 5
#   restart_window_ms window the threshold applies over, default 60000
#   backoff_min_ms    first restart delay, default 100
#   backoff_max_ms    backoff ceiling, default 5000
#   stable_ms         uptime after which backoff resets, default 10000
#   kill_after_ms     SIGTERM→SIGKILL escalation delay on Stop, default 2000
#   request_timeout_ms default timeout for Request(), default 0 (disabled)
#   handshake         dict — see below; omit to skip the built-in handshake
#   quiet             bool, suppress user-visible error messages
#   OnEvent           func(dict<any>)  decoded message ('json' codec)
#   OnLine            func(string)     raw line ('raw' codec)
#   OnStderr          func(string)     daemon stderr line
#   OnReady           func(number, dict<any>)  protocol version, capabilities
#   OnExit            func(number, bool)       exit code, restart pending
#   OnStart           func()                   daemon accepted, before handshake
#
# The callbacks are invoked from Vim9 context, where an unqualified name
# resolves against the script scope.  A legacy global function must therefore
# be passed as function('g:Name') or funcref('Name'); a bare function('Name')
# compiles fine and then fails at call time with E117.  Vim9 `def` functions
# and lambdas need no special treatment.
#
# handshake = {
#   request:   dict<any> sent verbatim once the daemon starts (an id is added)
#   reply_type: string   value of the reply's 'type' field, e.g. 'pong'
#   proto_key:  string   default 'protocol_version'
#   caps_key:   string   default 'capabilities'
#   timeout_ms: number   deadline for the reply, default 5000; 0 disables it.
#                        A missed handshake is a failed start, not a warning:
#                        the daemon is killed and its exit travels the crash
#                        path, so auto_restart, the backoff and the crash-loop
#                        breaker apply exactly as they do to a daemon that
#                        died on its own.  Configure no handshake at all if
#                        the plugin negotiates its own protocol.  The deadline
#                        counts time Vim could actually listen: an expiry
#                        observed only because Vim was blocked is extended
#                        rather than believed — see HandshakeDeadline().
#   forward:    bool     default true — also hand the reply to OnEvent
# }
export def New(service: string): dict<any>
  return {
    service: service,
    cfg: {},
    session: {},
    generation: 0,
    stopping: false,
    exe_path: '',
    started_ms: 0,
    ready: false,
    negotiated: false,
    proto: 0,
    caps: {},
    handshake_id: 0,
    handshake_timer: 0,
    handshake_expected: false,
    handshake_config: {},
    handshake_failed: false,
    next_id: 0,
    pending: {},
    backoff_ms: 0,
    restart_timer: 0,
    kill_timer: 0,
    restart_after_exit_generation: 0,
    crash_times: [],
    tripped: false,
    last_error: '',
    start_count: 0,
    crash_count: 0,
    restart_count: 0,
    log: [],
  }
enddef

# ─────────────────────────── small helpers ───────────────────────────

def NowMs(): number
  return float2nr(reltimefloat(reltime()) * 1000.0)
enddef

def Cfg(s: dict<any>, key: string, fallback: any): any
  return get(s.cfg, key, fallback)
enddef

def Name(s: dict<any>): string
  return Cfg(s, 'name', 'simple')
enddef

# A handshake is configured only when there is something to send.  `handshake:
# {}` and a missing key both mean the same thing: this plugin negotiates its
# own protocol, or none, and the core must not claim to have negotiated one.
def HandshakeConfigured(s: dict<any>): bool
  var hs = Cfg(s, 'handshake', {})
  return type(hs) == v:t_dict && has_key(hs, 'request')
enddef

def Debugging(s: dict<any>): bool
  var v = Cfg(s, 'debug_var', '')
  if v ==# ''
    return false
  endif
  return !!get(g:, v, 0)
enddef

export def Log(s: dict<any>, msg: string)
  add(s.log, strftime('%H:%M:%S') .. ' ' .. msg)
  if len(s.log) > 500
    s.log = s.log[-300 : ]
  endif
  if Debugging(s)
    echom printf('[%s] %s', Name(s), msg)
  endif
enddef

export def LogLines(s: dict<any>): list<string>
  return copy(s.log)
enddef

export def ShowLog(s: dict<any>)
  new
  setlocal buftype=nofile bufhidden=wipe noswapfile
  setline(1, empty(s.log) ? ['(no log entries)'] : s.log)
  setlocal nomodifiable
  normal! G
enddef

def Notify(s: dict<any>, msg: string, hl: string = 'ErrorMsg')
  s.last_error = msg
  Log(s, '! ' .. msg)
  if Cfg(s, 'quiet', false)
    return
  endif
  echohl {hl}
  echom printf('[%s] %s', Name(s), msg)
  echohl None
enddef

# Invoke a configured callback without letting a plugin-side error tear down
# the supervisor: a throwing OnEvent must not leave the job unmanaged.
def Fire(s: dict<any>, key: string, args: list<any> = [])
  var Cb = get(s.cfg, key, null_function)
  if Cb == null_function
    return
  endif
  try
    call(Cb, args)
  catch
    Log(s, printf('%s threw: %s', key, v:exception))
  endtry
enddef

# ─────────────────────────── executable lookup ───────────────────────────

def ExeName(s: dict<any>): string
  return Cfg(s, 'exe', 'jvide-daemon')
enddef

# One missing build can affect many services on the first BufEnter. Retain
# diagnostics per service but show each actionable warning only once.
var missing: dict<bool> = {}

def MissingExecutable(s: dict<any>)
  var option = Cfg(s, 'path_var', s.service .. '_daemon_path')
  var message = !empty(get(g:, option, '')) ? 'Check g:' .. option
    : !empty(get(g:, 'jvide_daemon_path', '')) ? 'Check g:jvide_daemon_path'
    : ExeName(s) .. ' not found. Run :JVideBuild.'
  if s.last_error !=# message
    s.last_error = message
    Log(s, '! ' .. message)
  endif
  if !Cfg(s, 'quiet', false) && !has_key(missing, message)
    missing[message] = true
    echohl WarningMsg
    echom '[JVide] ' .. message
    echohl None
  endif
enddef

export def FindExe(s: dict<any>): string
  var pathvar = Cfg(s, 'path_var', s.service .. '_daemon_path')
  if pathvar !=# s.service .. '_daemon_path'
    var custom = get(g:, pathvar, '')
    if type(custom) == v:t_string && custom !=# ''
      return executable(custom) ? custom : ''
    endif
    # A caller explicitly configuring a standalone executable keeps its
    # original search path. JVide's own services never search old checkouts.
    if !has_key(s.cfg, 'exe') || empty(s.cfg.exe)
      return ''
    endif
    for sub in ['/lib/', '/target/release/', '/target/debug/']
      for dir in split(&runtimepath, ',')
        var path = dir .. sub .. s.cfg.exe
        if executable(path)
          return path
        endif
      endfor
    endfor
    return exepath(s.cfg.exe)
  endif
  return daemon.Find(s.service)
enddef

export def ExePath(s: dict<any>): string
  return s.exe_path
enddef

# ─────────────────────────── liveness ───────────────────────────

# The only honest liveness test.  job_start() returns a job object even when
# the exec failed, in which case job_status() is 'fail' and every write to the
# channel is silently dropped.
export def IsRunning(s: dict<any>): bool
  return daemon.Running(s.session)
enddef

# Usable — which is not the same as negotiated.  True when the daemon is
# running and, if a handshake was configured, that handshake completed.  A
# plugin that configures none has nothing to wait for, so its daemon is usable
# the moment it runs; ask Negotiated() when the question is whether a protocol
# was actually agreed.
export def Ready(s: dict<any>): bool
  return !s.stopping && IsRunning(s) && s.ready
enddef

# Did a configured handshake actually complete?  False while one is in flight,
# and false for a plugin that configures none and negotiates by hand — the
# distinction Ready() cannot express, and the one the health report used to
# paper over by printing "ready" for a protocol nobody ever exchanged.
export def Negotiated(s: dict<any>): bool
  return Ready(s) && s.negotiated
enddef

export def Protocol(s: dict<any>): number
  return s.proto
enddef

export def Caps(s: dict<any>): dict<any>
  return copy(s.caps)
enddef

export def HasCap(s: dict<any>, name: string): bool
  return !!get(s.caps, name, false)
enddef

# ─────────────────────────── setup ───────────────────────────

export def Setup(s: dict<any>, cfg: dict<any>)
  s.cfg = cfg
enddef

export def Configure(s: dict<any>, key: string, value: any)
  s.cfg[key] = value
enddef

# ─────────────────────────── message plumbing ───────────────────────────

def ClearPending(s: dict<any>, reason: string)
  var pending = s.pending
  s.pending = {}
  for [id, entry] in items(pending)
    if get(entry, 'timer', 0) > 0
      timer_stop(entry.timer)
    endif
    var Cb = get(entry, 'Cb', null_function)
    if Cb != null_function
      try
        call(Cb, [{type: 'error', message: reason, id: str2nr(id), _failed: true}])
      catch
        Log(s, 'pending callback threw: ' .. v:exception)
      endtry
    endif
  endfor
enddef

def ResolvePending(s: dict<any>, id: number, msg: dict<any>): bool
  var key = string(id)
  if !has_key(s.pending, key)
    return false
  endif
  var entry = s.pending[key]
  remove(s.pending, key)
  if get(entry, 'timer', 0) > 0
    timer_stop(entry.timer)
  endif
  var Cb = get(entry, 'Cb', null_function)
  if Cb != null_function
    try
      call(Cb, [msg])
    catch
      Log(s, 'request callback threw: ' .. v:exception)
    endtry
  endif
  return true
enddef

def OnHandshakeReply(s: dict<any>, msg: dict<any>): bool
  if s.handshake_failed
    return false
  endif
  var hs = s.handshake_config
  var proto = get(msg, get(hs, 'proto_key', 'protocol_version'), 0)
  if type(proto) != v:t_number || proto <= 0
    FailStart(s, 'daemon returned an invalid handshake protocol version')
    return false
  endif
  var caps = get(msg, get(hs, 'caps_key', 'capabilities'), {})
  if type(caps) != v:t_dict
    FailStart(s, 'daemon returned invalid handshake capabilities')
    return false
  endif
  s.proto = proto
  s.caps = caps
  s.ready = true
  s.negotiated = true
  s.handshake_id = 0
  if s.handshake_timer > 0
    timer_stop(s.handshake_timer)
    s.handshake_timer = 0
  endif
  Log(s, printf('handshake ok: protocol v%d, %d capabilities', s.proto, len(s.caps)))
  Fire(s, 'OnReady', [s.proto, copy(s.caps)])
  return true
enddef

def Dispatch(s: dict<any>, generation: number, line: string)
  if line ==# ''
    return
  endif

  if Cfg(s, 'codec', 'json') ==# 'raw'
    Fire(s, 'OnLine', [line])
    return
  endif

  var msg: any
  try
    msg = json_decode(line)
  catch
    Log(s, 'decode error: ' .. line)
    return
  endtry
  if type(msg) != v:t_dict
    return
  endif

  var id = get(msg, 'id', 0)

  # Handshake reply: consume it, then forward unless told not to, so a plugin
  # that already understood its own pong keeps seeing it.
  if s.handshake_id > 0 && type(id) == v:t_number && id == s.handshake_id
    var hs = s.handshake_config
    var want = get(hs, 'reply_type', '')
    var reply_type = get(msg, 'type', '')
    if type(want) != v:t_string || type(reply_type) != v:t_string
      FailStart(s, 'daemon returned an invalid handshake message type')
      return
    endif
    if want ==# '' || reply_type ==# want
      if !OnHandshakeReply(s, msg)
        return
      endif
      # OnReady is plugin code and may synchronously Stop(), Restart(), or even
      # reset the supervisor.  The out_cb fence was checked before Dispatch,
      # so re-check it after that callback before an old pong can leak into the
      # new/stopping generation's OnEvent handler.
      if generation != s.generation || s.stopping || s.handshake_failed || !IsRunning(s)
        return
      endif
      if !get(hs, 'forward', true)
        return
      endif
    endif
  endif

  if type(id) == v:t_number && id > 0 && ResolvePending(s, id, msg)
    return
  endif

  Fire(s, 'OnEvent', [msg])
enddef

# ─────────────────────────── sending ───────────────────────────

# Accepts a dict (encoded as a JSON line) or a pre-formatted string.  Returns
# false when the daemon is not writable, so callers can fail fast instead of
# waiting on a reply that will never come.
export def Send(s: dict<any>, payload: any): bool
  if s.stopping || s.handshake_failed || !IsRunning(s)
    var reason = s.stopping ? 'daemon stopping' :
      s.handshake_failed ? 'daemon failed its handshake' : 'daemon not running'
    Log(s, 'send dropped: ' .. reason)
    return false
  endif
  var wire: string
  if type(payload) == v:t_string
    wire = payload =~# "\n$" ? payload : payload .. "\n"
  else
    try
      wire = json_encode(payload) .. "\n"
    catch
      Log(s, 'encode error: ' .. v:exception)
      return false
    endtry
  endif
  try
    daemon.Write(s.session, wire)
  catch
    Log(s, 'send error: ' .. v:exception)
    return false
  endtry
  return true
enddef

def IdInUse(s: dict<any>, id: number): bool
  return id == s.handshake_id || has_key(s.pending, string(id))
enddef

export def NextId(s: dict<any>): number
  while true
    s.next_id += 1
    if !IdInUse(s, s.next_id)
      return s.next_id
    endif
  endwhile
  return 0
enddef

# Send a request and route exactly one reply back to Cb.  A timeout of 0 uses
# cfg.request_timeout_ms; pass -1 to disable the timeout for this call.
# Returns the request id, or 0 if the send failed.
export def Request(s: dict<any>, req: dict<any>, Cb: func, timeout_ms: number = 0): number
  var msg = copy(req)
  var id: number
  var given = get(msg, 'id', 0)
  if type(given) == v:t_number && given > 0 && !IdInUse(s, given)
    id = given
  else
    id = NextId(s)
    msg.id = id
  endif

  var limit = timeout_ms
  if limit == 0
    limit = Cfg(s, 'request_timeout_ms', 0)
  endif

  var entry = {Cb: Cb, timer: 0, sent_ms: NowMs()}
  s.pending[string(id)] = entry

  if !Send(s, msg)
    ResolvePending(s, id, {type: 'error', message: 'daemon not running', id: id, _failed: true})
    return 0
  endif

  if limit > 0
    entry.timer = timer_start(limit, (_) => ExpireRequest(s, id, limit))
  endif
  return id
enddef

# Kept out of the timer lambda on purpose: a multi-line dictionary literal
# nested inside a Vim9 lambda block body trips the parser with E723.
def ExpireRequest(s: dict<any>, id: number, limit: number)
  var key = string(id)
  if !has_key(s.pending, key)
    return
  endif
  Log(s, printf('request %d timed out after %dms', id, limit))
  s.pending[key].timer = 0
  var failure = {
    type: 'error',
    message: printf('request timed out after %dms', limit),
    id: id,
    _timeout: true,
    _failed: true,
  }
  ResolvePending(s, id, failure)
enddef

# Drop a still-pending request without firing its callback (used when a UI
# closes and no longer cares about the answer).
export def Cancel(s: dict<any>, id: number)
  var key = string(id)
  if !has_key(s.pending, key)
    return
  endif
  var entry = remove(s.pending, key)
  if get(entry, 'timer', 0) > 0
    timer_stop(entry.timer)
  endif
enddef

export def PendingCount(s: dict<any>): number
  return len(s.pending)
enddef

# ─────────────────────────── restart policy ───────────────────────────

def ResetBackoff(s: dict<any>)
  s.backoff_ms = 0
  s.crash_times = []
  s.tripped = false
enddef

def NoteCrash(s: dict<any>): bool
  # Returns true when the breaker should stay closed (restart allowed).
  var now = NowMs()
  var window = Cfg(s, 'restart_window_ms', 60000)
  add(s.crash_times, now)
  s.crash_times = filter(s.crash_times, (_, t) => now - t <= window)
  var limit = Cfg(s, 'max_restarts', 5)
  return len(s.crash_times) <= limit
enddef

def NextBackoff(s: dict<any>): number
  var lo = Cfg(s, 'backoff_min_ms', 100)
  var hi = Cfg(s, 'backoff_max_ms', 5000)
  s.backoff_ms = s.backoff_ms <= 0 ? lo : min([s.backoff_ms * 2, hi])
  return s.backoff_ms
enddef

def ScheduleRestart(s: dict<any>)
  if s.restart_timer > 0
    timer_stop(s.restart_timer)
  endif
  var delay = NextBackoff(s)
  var generation = s.generation
  s.restart_count += 1
  Log(s, printf('restarting daemon in %dms (attempt %d)', delay, s.restart_count))
  s.restart_timer = timer_start(delay, (_) => {
    s.restart_timer = 0
    if generation == s.generation && !s.stopping && !IsRunning(s)
      Ensure(s)
    endif
  })
enddef

# ─────────────────────────── lifecycle ───────────────────────────

def OnExit(s: dict<any>, generation: number, code: number)
  # A stopped daemon can exit after its replacement has already started; that
  # stale callback must not touch the live job's state.
  if generation != s.generation
    if s.restart_after_exit_generation == generation
      s.restart_after_exit_generation = 0
    endif
    Log(s, printf('stale generation %d exited with code %d', generation, code))
    return
  endif

  var was_expected = s.stopping
  var was_ready = s.ready
  var handshake_failed = s.handshake_failed
  var manual_restart = s.restart_after_exit_generation == generation
  if manual_restart
    s.restart_after_exit_generation = 0
  endif
  var uptime = s.started_ms > 0 ? NowMs() - s.started_ms : 0

  s.session = {}
  s.ready = false
  s.negotiated = false
  s.proto = 0
  s.caps = {}
  s.handshake_id = 0
  s.handshake_expected = false
  s.handshake_config = {}
  s.handshake_failed = false
  s.stopping = false
  s.started_ms = 0
  if s.handshake_timer > 0
    timer_stop(s.handshake_timer)
    s.handshake_timer = 0
  endif
  if s.kill_timer > 0
    timer_stop(s.kill_timer)
    s.kill_timer = 0
  endif

  var restarting = false
  if was_expected
    Log(s, 'daemon stopped')
    ResetBackoff(s)
  else
    s.crash_count += 1
    var crash_message = printf(
      'daemon exited unexpectedly with code %d after %dms', code, uptime)
    Log(s, crash_message)
    # A handshake failure already recorded a more specific reason. Every other
    # asynchronous exit still needs a durable explanation in Health().
    if s.last_error ==# ''
      s.last_error = crash_message
    endif
    # A daemon that stayed up a good while is not crash-looping; forgive the
    # accumulated history so a long-lived session does not slowly trip.  A
    # start killed for missing its handshake never counts as stable however
    # long it sat there: it never became usable, and forgiving it would let a
    # timeout_ms above stable_ms respawn a mute daemon forever.
    if uptime >= Cfg(s, 'stable_ms', 10000) && was_ready && !handshake_failed
      ResetBackoff(s)
    endif
    if Cfg(s, 'auto_restart', true)
      if NoteCrash(s)
        restarting = true
      elseif !s.tripped
        s.tripped = true
        Notify(s, printf(
          'daemon crashed %d times in %ds — giving up. Run :%sRestart after fixing it (:%sLog for details).',
          len(s.crash_times), Cfg(s, 'restart_window_ms', 60000) / 1000, Name(s), Name(s)))
      endif
    endif
  endif

  # Finish crash/breaker accounting before invoking any user callback.  A
  # failed pending request is allowed to call Ensure(), and it must see the
  # breaker produced by this very exit rather than sneak in a replacement.
  var restart_pending = restarting || manual_restart
  s.restart_after_exit_generation = restart_pending ? generation : 0
  ClearPending(s, was_expected ? 'daemon stopped' : printf('daemon exited (code %d)', code))

  # ClearPending callbacks may already have started a replacement or cancelled
  # the staged intent.  Report the state as it stands when OnExit runs, then let
  # OnExit cancel it too by calling Stop().
  restart_pending = s.restart_after_exit_generation == generation && generation == s.generation
  Fire(s, 'OnExit', [code, restart_pending])

  if s.restart_after_exit_generation != generation || generation != s.generation
    return
  endif
  s.restart_after_exit_generation = 0
  if manual_restart
    s.restart_timer = timer_start(0, (_) => {
      s.restart_timer = 0
      if generation == s.generation && !s.stopping && !IsRunning(s)
        Ensure(s)
      endif
    })
  elseif restarting
    ScheduleRestart(s)
  endif
enddef

# A start that timed out or returned an invalid handshake is a failed start,
# not a running daemon. Stop() is deliberately not reused: it marks the exit
# expected, which would suppress the restart and leave the failure invisible.
# The kill is ungraceful on purpose — an unresponsive or incompatible process
# has not earned a SIGTERM grace period.
def FailStart(s: dict<any>, reason: string)
  if s.handshake_failed
    return
  endif
  s.handshake_failed = true
  s.ready = false
  s.negotiated = false
  s.handshake_id = 0
  if s.handshake_timer > 0
    timer_stop(s.handshake_timer)
    s.handshake_timer = 0
  endif
  Notify(s, reason)
  if empty(s.session)
    return
  endif
  try
    daemon.Stop(s.session, true)
  catch
    Log(s, 'job_stop failed after a missed handshake: ' .. v:exception)
  endtry
enddef

def SendHandshake(s: dict<any>)
  var configured = Cfg(s, 'handshake', {})
  s.handshake_expected = HandshakeConfigured(s)
  s.handshake_config = s.handshake_expected ? deepcopy(configured) : {}
  if !s.handshake_expected
    # Nothing to negotiate: the daemon is usable as soon as it is running, and
    # OnReady still fires so a plugin that negotiates its own protocol has its
    # cue.  Negotiated() stays false — nothing was agreed here.
    s.ready = true
    Fire(s, 'OnReady', [0, {}])
    return
  endif
  var hs = s.handshake_config

  var req = copy(hs.request)
  s.handshake_id = NextId(s)
  req.id = s.handshake_id
  if !Send(s, req)
    return
  endif

  var limit = get(hs, 'timeout_ms', 5000)
  if limit > 0
    ArmHandshakeDeadline(s, s.generation, limit, NowMs() + limit, 0)
  endif
enddef

# A deadline timer that runs no later than this past its due time was serviced
# while Vim was listening: had a reply been sitting on the channel, the same
# idle moment would have delivered it.  Anything later measured Vim, not the
# daemon.
const HANDSHAKE_SLACK_MS = 50
# How many times a blocked Vim may push the deadline out.  Bounded, so a plugin
# that blocks over and over cannot keep a genuinely mute daemon alive for ever.
const HANDSHAKE_MAX_EXTENSIONS = 4

def ArmHandshakeDeadline(s: dict<any>, generation: number, limit: number, due_ms: number, extensions: number)
  var delay = due_ms - NowMs()
  s.handshake_timer = timer_start(delay > 0 ? delay : 0,
    (_) => HandshakeDeadline(s, generation, limit, due_ms, extensions))
enddef

# The deadline is a claim about the daemon, and it can only measure the daemon
# while Vim is listening.  Timers and channel callbacks are serviced at the same
# idle points, so any synchronous stretch longer than timeout_ms — a plugin
# scanning a large buffer, a user leaning on a key — leaves an already-delivered
# reply queued behind an already-expired timer, and whichever of the two Vim
# happens to run first decides whether a healthy daemon is killed.  Measured on
# Vim 9.2: a 700ms busy loop against a 200ms deadline killed a daemon that had
# answered in single-digit milliseconds, wrote 'daemon did not answer the
# handshake within 200ms' into Health(), and — because the !s.handshake_failed
# fence then drops the pong that was there all along — could not recover.
#
# ch_canread() cannot arbitrate this, though it looks like the obvious test:
# measured false in exactly that window, because the reply is still in the
# kernel pipe that Vim never got round to reading.  The timer's own lateness
# can.  A timer that runs far past its due time is proof that Vim was blocked,
# which is the one case in which the elapsed time says nothing about the daemon.
# Hand back the time it was denied and re-check; fail only from a deadline that
# expired while Vim could actually have heard an answer.
def HandshakeDeadline(s: dict<any>, generation: number, limit: number, due_ms: number, extensions: number)
  s.handshake_timer = 0
  if generation != s.generation || s.ready || !IsRunning(s)
    return
  endif
  var late = NowMs() - due_ms
  if late > HANDSHAKE_SLACK_MS && extensions < HANDSHAKE_MAX_EXTENSIONS
    var grace = max([HANDSHAKE_SLACK_MS, min([late, limit])])
    Log(s, printf(
      'handshake deadline ran %dms late — Vim was blocked, not the daemon; extending %dms',
      late, grace))
    ArmHandshakeDeadline(s, generation, limit, NowMs() + grace, extensions + 1)
    return
  endif
  FailStart(s, printf(
    'daemon did not answer the handshake within %dms; the start failed', limit))
enddef

export def Ensure(s: dict<any>): bool
  if IsRunning(s)
    # A start that missed or failed its handshake is being killed; this
    # generation will never serve anyone, and the exit travels the crash path
    # where auto_restart decides what happens next.  That is a real refusal.
    if s.handshake_failed
      return false
    endif
    if !s.stopping
      return true
    endif
    # A Stop() in flight is not a refusal.  The job is kept until its exit
    # callback runs, so there is a window in which the daemon is alive and
    # winding down — and callers across the family are written
    # `if !EnsureDaemon() | return | endif`, so answering false there turned a
    # disable-then-enable in one tick into a plugin that stayed off, with no
    # message and no daemon.  Answering true and doing nothing would be worse:
    # an unkept promise.  Stage the replacement on the exit that is already
    # coming, exactly as Restart() does; a later Stop() still vetoes it by
    # clearing the same field.
    if s.tripped
      Log(s, 'start refused: circuit breaker open')
      return false
    endif
    s.restart_after_exit_generation = s.generation
    Log(s, 'start requested while stopping; staged for the pending exit')
    return true
  endif
  if s.tripped
    Log(s, 'start refused: circuit breaker open')
    return false
  endif

  var exe = FindExe(s)
  if exe ==# ''
    MissingExecutable(s)
    return false
  endif
  s.exe_path = exe

  var argv = [exe] + Cfg(s, 'args', [])
  var opts: dict<any> = {
    in_io: 'pipe',
    out_mode: 'nl',
    err_mode: 'nl',
    stoponexit: 'term',
  }

  var env = Cfg(s, 'env', {})
  if !empty(env)
    opts.env = env
  endif
  var cwd = Cfg(s, 'cwd', '')
  if cwd !=# ''
    opts.cwd = cwd
  endif

  s.generation += 1
  var generation = s.generation

  # Two fences, not one.  The generation check drops output from a superseded
  # job; the s.stopping check drops output that was already queued when the
  # caller asked this job to stop, which would otherwise keep mutating plugin
  # state after an explicit :Stop or :Disable.
  #
  # The first fence long read as untestable — Ensure() short-circuits while the
  # old job is alive, so how is a superseded job still writing?  Like this: the
  # daemon dies while Vim is inside a synchronous stretch, IsRunning() answers
  # false the moment anyone asks (it re-queries job_status rather than watching
  # a flag), Ensure() starts the replacement, and only afterwards does Vim idle
  # and read the lines the dead job had already written.  Without the
  # generation check those land in the replacement's OnEvent, and s.stopping is
  # false throughout, so the second fence never sees them.  tests/vim_core.vim
  # builds exactly that state.
  opts.out_cb = (_, line) => {
    if generation == s.generation && !s.stopping && !s.handshake_failed
      Dispatch(s, generation, line)
    endif
  }
  opts.err_cb = (_, line) => {
    if generation == s.generation && !s.stopping && !s.handshake_failed
      Log(s, 'stderr: ' .. line)
      Fire(s, 'OnStderr', [line])
    endif
  }
  opts.exit_cb = (_, code) => {
    OnExit(s, generation, code)
  }

  var started: dict<any>
  try
    started = daemon.Start(s.service, argv, opts)
  catch
    s.session = {}
    Notify(s, 'job_start failed: ' .. v:exception)
    return false
  endtry

  # job_start() succeeds even when the spawn did not, and only job_status()
  # knows.  This catches a synchronous spawn failure — a CreateProcess error on
  # Windows, a failed fork() anywhere.  It cannot catch a failed *exec* on
  # Unix: the child does not reach execvp() until after job_start() has
  # returned, so job_status() answers 'run' here for a missing binary or a bad
  # interpreter line, and that failure arrives later through exit_cb like any
  # other death.  IsRunning() is what stays honest in the meantime, because it
  # re-queries job_status() on every call instead of caching a flag.
  if !daemon.Running(started)
    s.session = {}
    Notify(s, printf('daemon failed to start (%s)', exe))
    return false
  endif

  s.session = started
  s.stopping = false
  s.restart_after_exit_generation = 0
  s.ready = false
  s.negotiated = false
  s.handshake_expected = false
  s.handshake_config = {}
  s.handshake_failed = false
  s.started_ms = NowMs()
  s.start_count += 1
  s.last_error = ''
  Log(s, printf('daemon started: %s', exe))

  Fire(s, 'OnStart', [])
  SendHandshake(s)
  return true
enddef

# Stop the daemon.  Graceful by default: SIGTERM, then SIGKILL after
# cfg.kill_after_ms if it is still alive.
def StopInternal(s: dict<any>, force: bool, restart_after_exit: bool)
  s.restart_after_exit_generation = restart_after_exit ? s.generation : 0
  if s.restart_timer > 0
    timer_stop(s.restart_timer)
    s.restart_timer = 0
  endif
  if s.handshake_timer > 0
    timer_stop(s.handshake_timer)
    s.handshake_timer = 0
  endif

  if empty(s.session)
    ClearPending(s, 'daemon stopped')
    s.restart_after_exit_generation = 0
    return
  endif

  s.stopping = true
  ClearPending(s, restart_after_exit ? 'daemon restarting' : 'daemon stopping')
  var doomed = s.session
  var generation = s.generation

  try
    daemon.Stop(doomed, force)
  catch
    Log(s, 'job_stop failed: ' .. v:exception)
  endtry

  if force || doomed.id !=# ''
    return
  endif

  var grace = Cfg(s, 'kill_after_ms', 2000)
  if grace > 0
    if s.kill_timer > 0
      timer_stop(s.kill_timer)
    endif
    s.kill_timer = timer_start(grace, (_) => {
      s.kill_timer = 0
      if generation == s.generation && daemon.Running(doomed)
        Log(s, 'daemon ignored SIGTERM; sending SIGKILL')
        try
          daemon.Stop(doomed, true)
        catch
        endtry
      endif
    })
  endif
enddef

export def Stop(s: dict<any>, force: bool = false)
  StopInternal(s, force, false)
enddef

# Re-arm auto-restart without forcing a start right now.  For plugins with an
# explicit enable/disable switch, where flipping it back on is the user's way
# of saying "try again".
export def ClearBreaker(s: dict<any>)
  ResetBackoff(s)
  s.restart_count = 0
enddef

# Manual restart.  Clears the circuit breaker — the user is explicitly asking
# for another attempt, and may well have just fixed the cause.
export def Restart(s: dict<any>): bool
  ResetBackoff(s)
  s.restart_count = 0
  if IsRunning(s)
    StopInternal(s, false, true)
    return true
  endif
  return Ensure(s)
enddef

# ─────────────────────────── health ───────────────────────────

export def Health(s: dict<any>): dict<any>
  return {
    name: Name(s),
    service: s.service,
    session: get(s.session, 'id', ''),
    exe: ExeName(s),
    exe_path: s.exe_path ==# '' ? FindExe(s) : s.exe_path,
    running: IsRunning(s),
    stopping: s.stopping,
    failed_start: s.handshake_failed,
    handshake_expected: s.handshake_expected,
    ready: Ready(s),
    negotiated: Negotiated(s),
    protocol: s.proto,
    capabilities: copy(s.caps),
    uptime_ms: s.started_ms > 0 ? NowMs() - s.started_ms : 0,
    starts: s.start_count,
    crashes: s.crash_count,
    restarts: s.restart_count,
    pending: len(s.pending),
    breaker_open: s.tripped,
    last_error: s.last_error,
  }
enddef

export def HealthLines(s: dict<any>): list<string>
  var h = Health(s)
  var lines: list<string> = []
  var exe = h.exe_path ==# '' ? '(not found)' : h.exe_path
  add(lines, printf('[%s] daemon: %s', h.running ? 'OK' : 'ERROR', exe))
  if h.running
    # Three states, not two.  The old line keyed on s.ready alone and so
    # printed "[OK] state: running, ready" for the plugins that configure no
    # handshake — an OK that was true by construction rather than measured,
    # sitting in the report directly above their own line saying the protocol
    # had never been negotiated.
    if h.failed_start
      add(lines, printf('[ERROR] state: failed start, stopping, uptime %.1fs',
        h.uptime_ms / 1000.0))
    elseif h.stopping
      add(lines, printf('[INFO] state: stopping, uptime %.1fs', h.uptime_ms / 1000.0))
    elseif !h.handshake_expected
      add(lines, printf('[INFO] state: running, no handshake configured, uptime %.1fs',
        h.uptime_ms / 1000.0))
    else
      add(lines, printf('[%s] state: running, %s, uptime %.1fs',
        h.negotiated ? 'OK' : 'WARN',
        h.negotiated ? 'ready' : 'handshake pending',
        h.uptime_ms / 1000.0))
    endif
    if h.protocol > 0
      add(lines, printf('[OK] protocol: v%d%s', h.protocol,
        empty(h.capabilities) ? '' : ', caps: ' .. join(sort(keys(h.capabilities)), ', ')))
    endif
  else
    add(lines, '[ERROR] state: not running')
  endif
  if h.crashes > 0
    add(lines, printf('[%s] crashes: %d (restarts: %d)',
      h.breaker_open ? 'ERROR' : 'WARN', h.crashes, h.restarts))
  endif
  if h.breaker_open
    add(lines, '[ERROR] auto-restart disabled after repeated crashes; run the Restart command')
  endif
  if h.pending > 0
    add(lines, printf('[INFO] in-flight requests: %d', h.pending))
  endif
  if h.last_error !=# ''
    add(lines, printf('[WARN] last error: %s', h.last_error))
  endif
  return lines
enddef

# Reset every scrap of supervisor state.  Used by tests.
export def ResetForTest(s: dict<any>)
  Stop(s, true)
  s.session = {}
  s.generation += 1
  s.stopping = false
  s.ready = false
  s.negotiated = false
  s.proto = 0
  s.caps = {}
  s.handshake_id = 0
  s.handshake_expected = false
  s.handshake_config = {}
  s.handshake_failed = false
  s.restart_after_exit_generation = 0
  s.next_id = 0
  s.pending = {}
  s.log = []
  s.started_ms = 0
  s.start_count = 0
  s.crash_count = 0
  s.restart_count = 0
  s.last_error = ''
  ResetBackoff(s)
enddef
