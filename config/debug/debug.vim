vim9script

import './transport.vim' as Wire
import './plan.vim' as Plan
import './marks.vim' as Marks
import './panel.vim' as Panel
import './variables.vim' as Locals
import '../tasks/test_runs.vim' as Tests

# One local Python adapter per Vim. UI navigation has its own epoch, separate
# from the lifetime of the adapter and from its DAP request sequence numbers.
const STEPS = {next: 'next', into: 'stepIn', out: 'stepOut', continue: 'continue'}
const ACTIVE = ['starting', 'running', 'paused', 'stopping']
var serial = 0
var epoch = 0
var state: dict<any> = {}
var repaint = -1
var deadline = -1

def Reset()
  epoch += 1
  state = {id: serial, phase: 'idle', root: '', file: '', name: '', note: '',
    epoch: epoch, waiting: false, frames: [], frame: 0, variables: [], trail: [],
    thread: 0, pending: {}, output: [], partial: '', reason: '', exit: -1, reveal: [],
    points: {}, revisions: {}, temporary: 0, configured: false, adapter: [], pins: {}, before: {}}
enddef

def Active(): bool
  return index(ACTIVE, state.phase) >= 0
enddef

def Text(value: any, limit: number = 256): string
  return type(value) == v:t_string ? strtrans(strcharpart(value, 0, limit)) : ''
enddef

def Num(value: any, fallback: number = 0): number
  return type(value) == v:t_number && value >= 0 && value < 2147483648 ? value : fallback
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), b:changedtick, expand('%:p'), line('.'), col('.'), getcwd()]
enddef

def SameProject(): bool
  return !empty(state.root) && g:VimrcLocalProjectSource()
    && g:VimrcCachedRoot() ==# state.root
enddef

def Changed()
  redrawstatus
  if exists('#User#VimrcWorkbenchChanged')
    silent! doautocmd <nomodeline> User VimrcWorkbenchChanged
  endif
enddef

def View(tab: string = '', open: bool = false)
  if !open && !Panel.Visible()
    return
  endif
  var model = {phase: state.phase, name: empty(state.name) ? expand('%:t') : state.name,
    epoch: state.epoch, note: state.note, reason: state.reason, frames: state.frames, frame: state.frame,
    variables: state.variables, trail: state.trail, pins: state.pins, waiting: state.waiting,
    output: empty(state.partial) ? state.output : state.output + [state.partial]}
  Panel.Render(model, tab, open)
enddef

def CancelTimers()
  if deadline >= 0
    timer_stop(deadline)
    deadline = -1
  endif
  if repaint >= 0
    timer_stop(repaint)
    repaint = -1
  endif
enddef

def Advance()
  epoch += 1
  state.epoch = epoch
  state.waiting = false
enddef

def Log(text: string)
  # Bound both the number of lines and retained characters, including a
  # program that never writes a newline. Debug output stays inside Vim.
  var stripped = substitute(strpart(text, max([0, strlen(text) - 65536])), '\e\[[0-9;?]*[A-Za-z]', '', 'g')
  var lines = split(substitute(stripped, '\r\n\?', "\n", 'g'), "\n", true)
  if empty(lines)
    return
  endif
  lines[0] = state.partial .. lines[0]
  state.partial = Text(remove(lines, -1), 1024)
  if !empty(lines)
    extend(state.output, mapnew(lines[-240 :], (_, line) => Text(line, 1024)))
    if len(state.output) > 240
      remove(state.output, 0, len(state.output) - 241)
    endif
  endif
  if Panel.Visible() && repaint < 0
    repaint = timer_start(80, (_) => {
      repaint = -1
      View()
    })
  endif
enddef

def Finish(phase: string, note: string)
  CancelTimers()
  Advance()
  state.phase = phase
  state.note = Text(note)
  state.pending = {}
  state.thread = 0
  state.variables = []
  state.before = {}
  state.pins = {}
  state.trail = []
  state.frames = []
  state.frame = 0
  state.reason = ''
  state.reveal = []
  state.waiting = false
  Marks.Position()
  if Panel.Visible()
    View('output')
  endif
  Changed()
enddef

def Fail(message: string)
  var note = Text(message)
  Log("\n" .. note .. "\n")
  Finish('failed', note)
  Wire.Disconnect()
  g:VimrcWarn('调试失败  ' .. note .. '  ·  Space dl 查看输出')
enddef

def Ended(token: number, code: number, note: string)
  if token != state.id || !Active()
    return
  endif
  if state.phase ==# 'stopping'
    Finish('stopped', '调试已停止')
  else
    var detail = empty(note) ? 'debugpy 连接已关闭，退出码 ' .. code : note
    if detail =~? 'No module named.*debugpy'
      detail = '找不到 debugpy，请在终端运行 jvide --setup-debug'
    endif
    Fail(detail)
  endif
enddef

def Request(command: string, args: dict<any> = {}, context: dict<any> = {})
  if len(state.pending) > 256
    throw 'JVide: too many outstanding debug requests'
  endif
  var seq = Wire.Request(command, args)
  state.pending[string(seq)] = {command: command, context: context, epoch: state.epoch}
enddef

def SetBreakpoints(path: string)
  var wanted = copy(get(state.points, path, []))
  var revision = get(state.revisions, path, 0) + 1
  state.revisions[path] = revision
  Request('setBreakpoints', {source: {path: path}, sourceModified: false,
    breakpoints: mapnew(wanted, (_, line) => ({line: line}))},
    {path: path, revision: revision, lines: wanted})
enddef

def SyncBreakpoints()
  if !Active() || state.phase ==# 'stopping'
    return
  endif
  var updated = Marks.All(state.root)
  if state.temporary > 0
    var values = get(updated, state.file, [])
    updated[state.file] = uniq(sort(values + [state.temporary], 'n'))
  endif
  var paths = uniq(sort(keys(state.points) + keys(updated)))
  var prior = state.points
  state.points = updated
  if state.configured
    for path in paths
      if get(updated, path, []) !=# get(prior, path, [])
        SetBreakpoints(path)
      endif
    endfor
  endif
enddef

def Resume()
  Advance()
  state.phase = 'running'
  state.reason = ''
  state.note = ''
  state.frames = []
  state.frame = 0
  state.trail = []
  state.variables = []
  Marks.Position()
  Panel.Close()
  Changed()
enddef

def Variables(ref: number)
  state.variables = []
  state.waiting = ref > 0
  if state.waiting
    Request('variables', {variablesReference: ref, start: 0, count: 128})
  endif
enddef

def LoadFrame(pos: number)
  var frame = get(state.frames, pos, {})
  if empty(frame)
    return
  endif
  Advance()
  state.frame = pos
  state.trail = []
  state.variables = []
  state.waiting = true
  Request('scopes', {frameId: frame.id})
enddef

def CanFollow(): bool
  return SameProject() && !&modified && !&diff && mode(1) ==# 'n' && !pumvisible()
    && empty(state('moaSw'))
    && Source() ==# state.reveal
enddef

def GoFrame(automatic: bool): bool
  var frame = get(state.frames, state.frame, {})
  if empty(frame) || empty(frame.file) || !SameProject() || &modified || &diff
      || (automatic && !CanFollow())
    return false
  endif
  var path = frame.file
  if !Plan.InRoot(state.root, path) || resolve(path) !=# path || !filereadable(path)
      || getftype(path) !=# 'file'
    return false
  endif
  if expand('%:p') !=# path
    for info in getbufinfo({bufmodified: 1})
      if !empty(info.name) && resolve(info.name) ==# path
        return false
      endif
    endfor
    execute 'keepalt edit ' .. fnameescape(path)
    if expand('%:p') !=# path || !g:VimrcLocalProjectSource() || &modified
      return false
    endif
  endif
  if frame.line > line('$')
    return false
  endif
  if !automatic && line('.') != frame.line
    normal! m'
  endif
  # When the adapter supplies only a line, land on code rather than a
  # cell of indentation. Vim columns are bytes and DAP uses UTF-16.
  var source = getline(frame.line)
  var byte = frame.utf16 > 1 ? byteidxcomp(source, frame.utf16 - 1, true) : match(source, '\S')
  frame.column = max([1, byte + 1])
  cursor(frame.line, frame.column)
  normal! zvzz
  Marks.Position(frame.line)
  state.reveal = Source()
  return true
enddef

def Follow(expected: number)
  if state.epoch != expected || state.phase !=# 'paused'
    return
  endif
  if !CanFollow() || !empty(filter(popup_list(), (_, id) =>
      has_key(popup_getoptions(id), 'filter') && get(popup_getpos(id), 'visible', 0)))
    state.note = '已暂停，按 Space dv 查看'
    Changed()
    return
  endif
  try
    if !GoFrame(true)
      state.note = '暂停位置不在当前已保存的项目源码中'
    endif
    if get(g:, 'jvide_debug_auto_panel', true)
      View('locals', true)
    endif
    Changed()
  catch
    state.note = Text(v:exception)
    g:VimrcWarn(state.note)
  endtry
enddef

def Trace(body: dict<any>)
  var frames: list<dict<any>> = []
  var offered: any = get(body, 'stackFrames', [])
  if type(offered) != v:t_list
    throw 'JVide: invalid debug stack'
  endif
  for raw in offered[: 47]
    if type(raw) != v:t_dict || Num(get(raw, 'id', -1), -1) < 0
      continue
    endif
    var source = get(raw, 'source', {})
    var file: any = type(source) == v:t_dict ? get(source, 'path', '') : ''
    if type(file) != v:t_string || !Plan.InRoot(state.root, file) || strlen(file) > 4096
      file = ''
    endif
    add(frames, {id: raw.id, name: Text(get(raw, 'name', ''), 128), file: file,
      line: max([1, Num(get(raw, 'line', 1))]), column: 1,
      utf16: max([1, Num(get(raw, 'column', 1))])})
  endfor
  state.frames = frames
  # A one-shot test stop must not turn into a persistent breakpoint in
  # a loop. Preserve any explicit user breakpoint at the same location.
  if state.temporary > 0 && !empty(frames) && frames[0].file ==# state.file
      && frames[0].line == state.temporary
    state.temporary = 0
    SyncBreakpoints()
  endif
  if empty(frames)
    state.waiting = false
    state.note = '没有可用的调用栈'
  else
    var pos = indexof(frames, (_, frame) => !empty(frame.file))
    LoadFrame(max([0, pos]))
  endif
  var expected = state.epoch
  timer_start(0, (_) => Follow(expected))
enddef

def Scopes(body: dict<any>)
  var scopes: any = get(body, 'scopes', [])
  if type(scopes) != v:t_list
    throw 'JVide: invalid debug scopes'
  endif
  var ref = 0
  for scope in scopes[: 31]
    if type(scope) == v:t_dict && (get(scope, 'presentationHint', '') ==# 'locals'
        || get(scope, 'name', '') ==? 'Locals')
      ref = Num(get(scope, 'variablesReference', 0))
      break
    endif
  endfor
  Variables(ref)
  View()
enddef

def Values(body: dict<any>)
  var wanted: any = get(body, 'variables', [])
  if type(wanted) != v:t_list
    throw 'JVide: invalid debug variables'
  endif
  var entries: list<dict<any>> = []
  for raw in wanted[: 127]
    if type(raw) == v:t_dict
      var rawValue: any = get(raw, 'value', '')
      var value = Text(rawValue, 1024)
      if type(rawValue) == v:t_string && !empty(strcharpart(rawValue, 1024, 1))
        value ..= '…'
      endif
      add(entries, {name: Text(get(raw, 'name', ''), 128),
        value: value, type: Text(get(raw, 'type', ''), 48),
        ref: Num(get(raw, 'variablesReference', 0))})
    endif
  endfor
  Locals.Compare(state, entries)
  state.variables = entries
  state.waiting = false
  View()
enddef

def Reply(packet: dict<any>)
  var key = string(Num(get(packet, 'request_seq', -1), -1))
  if !has_key(state.pending, key)
    return
  endif
  var pending = remove(state.pending, key)
  var cmd = pending.command
  if cmd !=# get(packet, 'command', '')
    throw 'JVide: mismatched debug response'
  endif
  var detail = pending.context
  if index(['stackTrace', 'scopes', 'variables', 'threads'], cmd) >= 0 && pending.epoch != state.epoch
    return
  endif
  if cmd ==# 'setBreakpoints' && get(state.revisions, detail.path, -1) != detail.revision
    return
  endif
  var success: any = get(packet, 'success', false)
  if type(success) != v:t_bool || !success
    var note = Text(get(packet, 'message', 'Debug request failed'))
    if index(['variables', 'scopes', 'stackTrace', 'pause', 'threads', 'setExceptionBreakpoints'], cmd) >= 0
      state.waiting = false
      state.note = note
      View()
      return
    endif
    Fail(cmd .. '  ' .. note)
    return
  endif
  var body: any = get(packet, 'body', {})
  if type(body) != v:t_dict
    body = {}
  endif
  if cmd ==# 'initialize'
    Request('launch', state.launch)
  elseif cmd ==# 'launch'
    if deadline >= 0
      timer_stop(deadline)
      deadline = -1
    endif
    if state.phase ==# 'starting'
      Resume()
    endif
  elseif cmd ==# 'setBreakpoints'
    Marks.Confirm(detail.path, detail.lines, get(body, 'breakpoints', []))
  elseif cmd ==# 'stackTrace'
    Trace(body)
  elseif cmd ==# 'scopes'
    Scopes(body)
  elseif cmd ==# 'variables'
    Values(body)
  elseif cmd ==# 'threads'
    var thread = get(get(body, 'threads', []), 0, {})
    if Num(get(thread, 'id', -1), -1) >= 0
      if state.phase ==# 'paused'
        state.thread = thread.id
        Request('stackTrace', {threadId: state.thread, startFrame: 0, levels: 48})
      elseif state.phase ==# 'running'
        Request('pause', {threadId: thread.id})
      endif
    endif
  endif
enddef

def Event(packet: dict<any>)
  var event = get(packet, 'event', '')
  var body: any = get(packet, 'body', {})
  if type(body) != v:t_dict
    return
  endif
  if event ==# 'initialized' && state.phase ==# 'starting' && !state.configured
    state.configured = true
    for path in keys(state.points)
      SetBreakpoints(path)
    endfor
    Request('setExceptionBreakpoints', {filters: ['uncaught']})
    Request('configurationDone')
  elseif event ==# 'output' && index(['stdout', 'stderr', 'console'], get(body, 'category', '')) >= 0
    if type(get(body, 'output', 0)) == v:t_string
      Log(body.output)
    endif
  elseif event ==# 'stopped'
    Advance()
    state.phase = 'paused'
    state.thread = Num(get(body, 'threadId', -1), -1)
    state.reason = Text(get(body, 'reason', ''), 48)
    state.note = Text(get(body, 'description', ''))
    if state.reason ==# 'exception' && !empty(get(body, 'text', ''))
      state.note = trim(Text(body.text, 100) .. '  ' .. state.note)
    endif
    state.waiting = true
    state.frames = []
    state.variables = []
    state.trail = []
    if state.thread >= 0
      Request('stackTrace', {threadId: state.thread, startFrame: 0, levels: 48})
    else
      Request('threads')
    endif
    Changed()
  elseif event ==# 'continued' && state.phase ==# 'paused'
    Resume()
  elseif event ==# 'exited'
    state.exit = Num(get(body, 'exitCode', -1), -1)
  elseif event ==# 'terminated'
    var code = state.exit
    Finish(code <= 0 ? 'done' : 'failed', code < 0 ? '程序已结束' : '退出码 ' .. code)
    Wire.Disconnect()
    g:VimrcInfo('调试结束  ' .. state.note .. '  ·  Space dl 查看输出')
  endif
enddef

def Message(token: number, packet: dict<any>)
  if token != state.id || !Active() || state.phase ==# 'stopping'
    return
  endif
  try
    if packet.type ==# 'event'
      Event(packet)
    else
      Reply(packet)
    endif
  catch
    Fail(v:exception .. '  ' .. v:throwpoint)
  endtry
enddef

def Start(kind: string, row: dict<any>)
  if Active()
    throw 'JVide: 已有调试会话'
  endif
  var target = Plan.Build(kind, row)
  if !empty(row) && (get(row, 'lnum', 0) < 1 || kind !=# 'test')
    throw 'JVide: 无效的测试目标'
  endif
  Panel.Close()
  CancelTimers()
  serial += 1
  var token = serial
  Reset()
  extend(state, target, 'force')
  state.name = Text(target.launch.name, 160)
  state.phase = 'starting'
  state.reveal = Source()
  try
    Wire.Start(target.adapter, (packet) => Message(token, packet), (code, error) => Ended(token, code, error))
    Request('initialize', {clientID: 'jvide', clientName: 'JVide', adapterID: 'python',
      locale: 'en-US', linesStartAt1: true, columnsStartAt1: true, pathFormat: 'path',
      supportsVariableType: true, supportsVariablePaging: true,
      supportsRunInTerminalRequest: false, supportsStartDebuggingRequest: false})
    deadline = timer_start(20000, (_) => {
      if state.id == token && state.phase ==# 'starting'
        Fail('调试启动超时，请检查 Python 和 debugpy')
      endif
    })
  catch
    Fail(v:exception)
    throw 'JVide: 无法启动调试'
  endtry
  Changed()
  g:VimrcInfo('启动调试  ' .. state.name .. '  ·  Space dx 停止')
enddef

def Breakpoint(clear: bool)
  var source = Plan.Context()
  if Active() && (state.root !=# source.root || &modified)
    throw 'JVide: 请在当前调试项目中保存文件后再改动断点'
  endif
  if clear
    Marks.Clear(source.root)
    g:VimrcInfo('已清除本项目断点')
  else
    var added = Marks.Toggle(source.root, source.file, line('.'))
    g:VimrcInfo((added ? '设置断点  ' : '移除断点  ') .. expand('%:t') .. ':' .. line('.'))
  endif
  SyncBreakpoints()
  Changed()
enddef

def Control(command: string)
  if command ==# 'stop' && Active()
    Finish('stopping', '正在停止')
    Wire.Disconnect()
  elseif command ==# 'pause' && state.phase ==# 'running'
    state.reveal = Source()
    Request('threads')
  elseif has_key(STEPS, command) && state.phase ==# 'paused' && state.thread >= 0
    var thread = state.thread
    state.before = command ==# 'next' ? Locals.BeforeNext(state) : {}
    state.reveal = Source()
    Request(STEPS[command], {threadId: thread})
    Resume()
  else
    throw 'JVide: 调试状态已变化，请重新选择操作'
  endif
enddef

def g:JVideDebugSelect(expected: number, action: string, item: dict<any>)
  if state.phase !=# 'paused' || state.epoch != expected || !SameProject()
    return
  endif
  try
    if action ==# 'pin'
      Locals.Toggle(state, item.name)
      Advance()
    elseif action ==# 'frame' && item.frame >= 0 && item.frame < len(state.frames)
      Panel.Close()
      LoadFrame(item.frame)
      if !GoFrame(false)
        state.note = '此栈帧只能查看变量，源码未切换'
      endif
    elseif action ==# 'expand' && len(state.trail) < 12
      if indexof(state.variables, (_, v) => v.ref == item.ref && v.name ==# item.name && v.ref > 0) < 0
        return
      endif
      add(state.trail, {name: item.name, values: state.variables})
      Advance()
      Variables(item.ref)
    elseif action ==# 'up' && !empty(state.trail)
      Advance()
      state.variables = remove(state.trail, -1).values
    else
      return
    endif
    View('locals', true)
    if action ==# 'pin'
      Panel.SelectName(item.name)
    endif
    Changed()
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def g:JVideDebugState(): dict<any>
  # No source contents, arguments, output, paths or variable values here.
  var frame = get(state.frames, state.frame, {})
  return {id: state.id, epoch: state.epoch, phase: state.phase, reason: state.reason,
    line: get(frame, 'line', 0), frame: state.frame, frames: len(state.frames),
    variables: len(state.variables), depth: len(state.trail), exit: state.exit,
    waiting: state.waiting, visible: Panel.Visible()}
enddef

def g:JVideDebugStatusline(): string
  if !Active() || !SameProject()
    return ''
  endif
  return 'Debug ' .. state.phase .. (state.phase ==# 'paused' ? ' · Space dv' : '')
enddef

def g:JVideDebugSummary(): dict<any>
  if SameProject()
    return {phase: state.phase, epoch: state.epoch}
  endif
  return !Active() && Plan.Local() ? {phase: 'idle', epoch: state.epoch} : {}
enddef

def g:JVideDebugActions(): dict<bool>
  var local = Plan.Local()
  var same = SameProject()
  var active = Active()
  var can_start = local && !active && !&modified && !g:VimrcTaskState().running
  var paused = same && state.phase ==# 'paused' && state.thread >= 0
  return {file: can_start, test: can_start && Tests.CanDebug(g:VimrcCachedRoot()),
    breakpoint: local && (!active || (same && !&modified)),
    clear: local && (!active || (same && !&modified)),
    continue: paused, next: paused, into: paused, out: paused,
    pause: same && state.phase ==# 'running', stop: same && active && state.phase !=# 'stopping',
    locals: paused, stack: paused, pin: paused && !state.waiting && empty(state.trail),
    output: same && (!empty(state.output) || !empty(state.partial) || active),
    panel: (local && !active) || (same && active)}
enddef

def g:JVideDebug(command: string = '', row: dict<any> = {}): bool
  var cmd = empty(command) ? 'panel' : command
  try
    var actions = g:JVideDebugActions()
    if !has_key(actions, cmd)
      throw 'JVide: 未知调试操作'
    endif
    if !actions[cmd] && !(cmd ==# 'stop' && Active() && state.phase !=# 'stopping')
      if cmd ==# 'test'
        throw 'JVide: 请为可信项目选择 pytest，保存文件并结束当前任务'
      endif
      throw 'JVide: 当前文件或调试状态不支持该操作'
    endif
    if cmd ==# 'breakpoint' || cmd ==# 'clear'
      Breakpoint(cmd ==# 'clear')
    elseif cmd ==# 'file' || cmd ==# 'test'
      Start(cmd, row)
    elseif cmd ==# 'pin'
      var frame = get(state.frames, state.frame, {})
      if &modified || get(frame, 'file', '') !=# expand('%:p')
        throw 'JVide: 请从暂停栈帧的源码选择变量'
      endif
      var name = expand('<cword>')
      Locals.Toggle(state, name)
      Advance()
      View('locals', true)
      Panel.SelectName(name)
      Changed()
    elseif index(['panel', 'locals', 'stack', 'output'], cmd) >= 0
      if !SameProject() && !Active() && !empty(state.root)
        Reset()
      endif
      View(cmd ==# 'panel' ? (state.phase ==# 'failed' ? 'output' : 'locals') : cmd, true)
    else
      Control(cmd)
    endif
  catch
    g:VimrcWarn(substitute(v:exception, '^JVide: ', '', ''))
    return false
  endtry
  return true
enddef

def Complete(prefix: string, _: string, _: number): list<string>
  return filter(sort(keys(g:JVideDebugActions())), (_, key) => stridx(key, prefix) == 0)
enddef

def Shutdown()
  if Active()
    Finish('stopping', '')
    Wire.Disconnect()
  endif
  Panel.Close()
enddef

def g:JVideConfigureDebug()
  Panel.Close()
  if has('signs')
    Marks.Setup()
  endif
  g:VimrcRegisterStatuslineSegment({fn: 'g:JVideDebugStatusline', hl: 'SimpleLineDiagWarn'})
  augroup jvide_debug
    autocmd!
    autocmd BufWinEnter * call Marks.Attach()
    autocmd BufUnload * call Marks.ForgetBuffer(str2nr(expand('<abuf>')))
    autocmd BufLeave,WinLeave,TabLeave,VimResized * call Panel.Close()
    autocmd VimLeavePre * call Shutdown()
  augroup END
enddef

Reset()
command! -nargs=? -complete=customlist,Complete JVideDebug call g:JVideDebug(<q-args>)
g:JVideConfigureDebug()
