vim9script

# All components share this lookup, including CLI probes and the remote
# transport. Resolve from this file so a standalone runtimepath works too.
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h:h:h')

export def Path(): string
  var override = get(g:, 'jvide_daemon_path', '')
  if type(override) == v:t_string && override !=# ''
    return executable(override) ? override : ''
  endif
  var name = has('win32') ? 'jvide-daemon.exe' : 'jvide-daemon'
  for profile in ['release', 'debug']
    var bin = ROOT .. '/target/' .. profile .. '/' .. name
    if executable(bin)
      return bin
    endif
  endfor
  return exepath(name)
enddef

export def Find(service: string): string
  var override = get(g:, service .. '_daemon_path', '')
  if type(override) == v:t_string && override !=# ''
    return executable(override) ? override : ''
  endif
  return Path()
enddef

# Per-service overrides keep the original standalone argv and wire protocol.
export def Command(service: string, path: string): list<string>
  return path ==# Path() ? [path, service] : [path]
enddef

# Used only by explicit health checks. Include the shared entry point and
# protocol crate in the age of every service.
export def Sources(service: string): list<string>
  var files = [ROOT .. '/Cargo.lock']
  for dir in [ROOT, ROOT .. '/crates/' .. service, ROOT .. '/crates/jvide-io']
    add(files, dir .. '/Cargo.toml')
    extend(files, glob(dir .. '/src/**/*.rs', true, true))
  endfor
  return filter(files, (_, file) => filereadable(file))
enddef

# One stdio job per Vim, with independent sessions for the services. A session
# ID identifies one incarnation, so a queued response can never be delivered
# to a replacement. A standalone override gets a private job and no framing.
var host: job = null_job
var host_path = ''
var last_error = ''
var next_id = 0
var sessions: dict<any> = {}

def IsLive(): bool
  return host != null_job && job_status(host) ==# 'run'
enddef

export def Status(): dict<any>
  var running = IsLive()
  var services: list<string> = []
  for session in values(sessions)
    if session.job == host
      add(services, session.service)
    endif
  endfor
  return {
    running: running,
    pid: running ? job_info(host).process : 0,
    path: running ? host_path : Path(),
    services: sort(services),
    last_error: last_error,
  }
enddef

def Finish(session: dict<any>, code: number)
  if !has_key(sessions, session.id)
    return
  endif
  remove(sessions, session.id)
  try
    call(session.opts.exit_cb, [session.job, code])
  catch
    last_error = session.service .. ': ' .. v:exception
  endtry
enddef

def Receive(ch: channel, line: string)
  # Only split the first two fields. The minimap sends tab-separated data.
  var first = stridx(line, "\t")
  var second = stridx(line, "\t", first + 1)
  if first < 1 || second <= first + 1
    return
  endif
  var id = strpart(line, first + 1, second - first - 1)
  var session = get(sessions, id, {})
  if empty(session) || job_getchannel(session.job) != ch
    return
  endif
  var service = strpart(line, 0, first)
  var data = strpart(line, second + 1)
  if service ==# '-' && data ==# session.service
    Finish(session, 1)
  elseif service ==# session.service
    call(session.opts.out_cb, [ch, data])
  endif
enddef

def Exited(dead: job, status: number)
  if host == dead
    host = null_job
    if status != 0
      last_error = printf('jvide-daemon exited (%d)', status)
    endif
  endif
  # An exit callback can immediately open a replacement. Work on a snapshot
  # and only retire sessions that were actually attached to the dead job.
  for session in values(sessions)
    if session.job == dead
      Finish(session, status)
    endif
  endfor
enddef

def Stderr(ch: channel, line: string)
  if host != null_job && job_getchannel(host) == ch
    last_error = line
  endif
enddef

def Ensure(path: string)
  if IsLive()
    if host_path !=# path
      throw 'JVide daemon path changed; restart Vim to use the new binary'
    endif
    return
  endif
  host_path = path
  last_error = ''
  host = job_start([path, 'serve'], {
    in_mode: 'raw', out_mode: 'nl', err_mode: 'nl', noblock: 1,
    out_cb: Receive, err_cb: Stderr, exit_cb: Exited, stoponexit: 'term',
    env: {
      SIMPLEPLUG_GIT_TIMEOUT: string(get(g:, 'simpleplug_git_timeout', 300)),
      SIMPLEPLUG_HOOK_TIMEOUT: string(get(g:, 'simpleplug_hook_timeout', 600)),
    },
  })
  if !IsLive()
    throw 'JVide daemon failed to start: ' .. path
  endif
enddef

export def Start(service: string, argv: list<string>, opts: dict<any>): dict<any>
  if argv[0] !=# Path()
    return {id: '', job: job_start(argv, opts)}
  endif
  Ensure(argv[0])
  next_id += 1
  var id = string(next_id)
  var session = {id: id, job: host, service: service, opts: opts}
  sessions[id] = session
  try
    ch_sendraw(host, "+\t" .. id .. "\t" .. service .. "\n")
  catch
    remove(sessions, id)
    throw 'JVide session open failed: ' .. v:exception
  endtry
  return session
enddef

export def Running(session: dict<any>): bool
  return !empty(session) && job_status(session.job) ==# 'run'
    && (session.id ==# '' || has_key(sessions, session.id))
enddef

export def Write(session: dict<any>, wire: string)
  if session.id ==# ''
    ch_sendraw(session.job, wire)
    return
  endif
  if !has_key(sessions, session.id) || wire !~# "\n$"
    throw 'JVide cannot write to a closed session or send a partial record'
  endif
  var prefix = session.service .. "\t" .. session.id .. "\t"
  # Write a batch in one call. The common case is one (possibly large) JSON
  # record. Only allocate a list for a multiline request like a minimap frame.
  var payload = stridx(wire, "\n") == strlen(wire) - 1
    ? wire : join(split(wire, "\n", true)[: -2], "\n" .. prefix) .. "\n"
  ch_sendraw(session.job, prefix .. payload)
enddef

export def Stop(session: dict<any>, force: bool = false)
  if session.id ==# ''
    job_stop(session.job, force ? 'kill' : 'term')
  elseif has_key(sessions, session.id)
    # Detach immediately. Waiting for an acknowledgement would let a hung
    # service hold its own restart hostage or force us to kill other services.
    try
      ch_sendraw(session.job, "-\t" .. session.id .. "\t" .. session.service .. "\n")
    finally
      Finish(session, force ? 1 : 0)
    endtry
  endif
enddef
