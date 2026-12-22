vim9script

# DAP uses byte-counted JSON messages. Vim's LSP channel also expects JSON-RPC
# ids, which are not DAP request_seq values. Keep one private raw channel.
const MAX_BODY = 4 * 1024 * 1024
const MAX_HEADER = 2048
var current: dict<any> = {}
var generation = 0

def Send(message: dict<any>): number
  if empty(current) || job_status(current.job) !=# 'run'
    throw 'JVide: debug adapter is not running'
  endif
  current.seq += 1
  message.seq = current.seq
  var text = json_encode(message)
  if strlen(text) > MAX_BODY
    throw 'JVide: debug request exceeds the size limit'
  endif
  ch_sendraw(current.job, 'Content-Length: ' .. strlen(text) .. "\r\n\r\n" .. text)
  return message.seq
enddef

export def Request(command: string, arguments: dict<any> = {}): number
  return Send({type: 'request', command: command, arguments: arguments})
enddef

export def Close()
  var previous = current
  current = {}
  if !empty(previous)
    if previous.kill >= 0
      timer_stop(previous.kill)
    endif
    if job_status(previous.job) ==# 'run'
      job_stop(previous.job, 'term')
    endif
  endif
enddef

def Done(token: number, status: number, reason: string)
  if get(current, 'generation', -1) != token
    return
  endif
  var Callback: func = current.Ended
  var note = !empty(reason) ? reason : current.stderr
  Close()
  Callback(status, note)
enddef

def Length(header: string): number
  if strlen(header) > MAX_HEADER
    throw 'JVide: debug header too long'
  endif
  var result = 0
  for line in split(header, "\r\n", true)
    if line =~? '^Content-Length:'
      if result != 0 || line !~? '^Content-Length:\s*\d\{1,8}\s*$'
        throw 'JVide: invalid debug message length'
      endif
      result = str2nr(matchstr(line, '\d\+'))
      if result < 2 || result > MAX_BODY
        throw 'JVide: debug response exceeds the size limit'
      endif
    endif
  endfor
  if !result
    throw 'JVide: missing debug message length'
  endif
  return result
enddef

def Read(token: number, chunk: string)
  if get(current, 'generation', -1) != token
    return
  endif
  try
    current.input ..= chunk
    while get(current, 'generation', -1) == token
      if current.length == 0
        var at = stridx(current.input, "\r\n\r\n")
        if at < 0
          if strlen(current.input) > MAX_HEADER
            throw 'JVide: incomplete debug header'
          endif
          break
        endif
        current.length = Length(strpart(current.input, 0, at))
        current.input = strpart(current.input, at + 4)
      endif
      if strlen(current.input) < current.length
        break
      endif
      var body = strpart(current.input, 0, current.length)
      current.input = strpart(current.input, current.length)
      current.length = 0
      var packet: any = json_decode(body)
      if type(packet) != v:t_dict || type(get(packet, 'seq', '')) != v:t_number
          || type(get(packet, 'type', 0)) != v:t_string
        throw 'JVide: malformed debug response'
      endif
      if packet.type ==# 'request'
        # A reverse runInTerminal or startDebugging request must never
        # launch another program on the user's behalf.
        var name: any = get(packet, 'command', '')
        Send({type: 'response', request_seq: packet.seq, success: false,
          command: type(name) == v:t_string ? strcharpart(name, 0, 80) : '',
          message: 'Reverse requests are unavailable in JVide'})
      elseif packet.type ==# 'response' || packet.type ==# 'event'
        var Callback: func = current.Message
        Callback(packet)
      endif
    endwhile
  catch
    Done(token, -1, v:exception)
  endtry
enddef

def ErrorLine(token: number, text: string)
  if get(current, 'generation', -1) == token && !empty(trim(text))
    current.stderr = strtrans(strcharpart(text, 0, 300))
  endif
enddef

export def Start(argv: list<string>, Message: func, Ended: func)
  Close()
  generation += 1
  var id = generation
  var proc = job_start(argv, {
    in_mode: 'raw', out_mode: 'raw', err_mode: 'nl', noblock: 1, stoponexit: 'term',
    out_cb: (_, data) => Read(id, data),
    err_cb: (_, data) => ErrorLine(id, data),
    exit_cb: (_, code) => Done(id, code, ''),
    cwd: g:jvide_root,
    env: {PYDEVD_DISABLE_FILE_VALIDATION: '1', PYTHONUNBUFFERED: '1'},
  })
  if job_status(proc) ==# 'fail'
    throw 'JVide: cannot start the debug adapter'
  endif
  current = {job: proc, generation: id, Message: Message, Ended: Ended,
    seq: 0, input: '', length: 0, stderr: '', kill: -1}
enddef

export def Disconnect()
  if empty(current) || current.kill >= 0
    return
  endif
  var token = current.generation
  try
    Request('disconnect', {restart: false, terminateDebuggee: true})
    current.kill = timer_start(3000, (_) => Done(token, -1, 'Debug adapter did not disconnect'))
  catch
    Done(token, -1, v:exception)
  endtry
enddef
