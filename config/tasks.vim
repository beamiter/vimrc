vim9script

# Only the user's explicit per-root argv lists are executable. Listing actions
# uses the workbench's cached root, but execution always resolves it again.
const MAX_LINES = 1000
var sequence = 0
var current: dict<any> = {phase: 'idle', root: '', name: '', argv: [], exit_code: -1}
var logbuf = -1
var repaint = -1

def Tasks(root: string): dict<any>
  var all: any = get(g:, 'vimrc_tasks', {})
  if root !~# '^/' || type(all) != v:t_dict
    return {}
  endif
  var configured: any = get(all, root, {})
  if type(configured) != v:t_dict
    return {}
  endif
  return filter(copy(configured), (name, argv) =>
    name =~# '^[a-zA-Z0-9._:-]\{1,48}$' && type(argv) == v:t_list
    && !empty(argv) && !empty(argv[0])
    && indexof(argv, (_, arg) => type(arg) != v:t_string) < 0)
enddef

def CanRepeat(root: string, tasks: dict<any>): bool
  return current.phase !=# 'running' && current.root ==# root
    && has_key(tasks, current.name) && tasks[current.name] ==# current.argv
enddef

def g:VimrcTaskState(): dict<any>
  var root = exists('g:vimrc_tasks') && g:VimrcLocalSource(false) ? g:VimrcCachedRoot() : ''
  var tasks = Tasks(root)
  return {
    configured: !empty(tasks), running: current.phase ==# 'running',
    has_log: current.phase !=# 'idle', can_rerun: CanRepeat(root, tasks),
    phase: current.phase, root: current.root, name: current.name, exit_code: current.exit_code,
  }
enddef

def g:VimrcTaskStatusline(): string
  return current.phase ==# 'running' ? 'Task ' .. current.name : ''
enddef

def Complete(prefix: string, _: string, _: number): list<string>
  return g:VimrcLocalSource(false) ? filter(sort(keys(Tasks(g:VimrcProjectRoot()))),
    (_, name) => stridx(name, prefix) == 0) : []
enddef

# Jump only on explicit Enter. Output is never an Ex command, and the task
# cannot direct Vim to arbitrary files outside its original project.
def Jump()
  var text = substitute(trim(getline('.')), '^-->\s*', '', '')
  var parts = matchlist(text, '^\(.\{-}\):\(\d\+\)\%(:\(\d\+\)\)\?\%(:\|\s-\s\|$\)')
  # Pyright's "path:line:col - error" and tsc's "path(line,col):" both
  # count UTF-16 code units. Other compiler output uses Vim byte columns.
  var utf16 = empty(parts) || parts[0] =~# '\s-\s$'
  if empty(parts)
    parts = matchlist(text, '^\(.\{-}\)(\(\d\+\),\(\d\+\)):')
  endif
  if empty(parts) || line('.') == 1 || str2nr(parts[2]) < 1
    g:VimrcWarn('当前行没有文件位置')
    return
  endif
  var path = resolve(parts[1] =~# '^/' ? parts[1] : current.root .. '/' .. parts[1])
  var prefix = current.root ==# '/' ? '/' : current.root .. '/'
  if stridx(path, prefix) != 0 || getftype(path) !=# 'file' || !filereadable(path)
    g:VimrcWarn('仅支持跳转到项目内已有文件')
    return
  endif
  execute 'edit ' .. fnameescape(path)
  var lnum = str2nr(parts[2])
  var column = max([1, str2nr(parts[3])])
  if utf16
    column = max([1, byteidxcomp(getline(lnum), column - 1, true) + 1])
  endif
  cursor(lnum, column)
  normal! zvzz
enddef

def OwnLog(): bool
  return logbuf > 0 && getbufvar(logbuf, 'vimrc_task_log', false)
    && getbufvar(logbuf, '&buftype') ==# 'nofile'
enddef

def Render()
  if repaint >= 0
    timer_stop(repaint)
    repaint = -1
  endif
  if !OwnLog()
    return
  endif
  var header = printf('Task %s  [%s%s]%s  Enter 定位  q 关闭', current.name,
    current.phase, current.exit_code >= 0 ? ' ' .. current.exit_code : '',
    current.clipped ? '  …已截断' : '')
  var count = getbufinfo(logbuf)[0].linecount
  var follow = filter(win_findbuf(logbuf), (_, win) => line('.', win) == count)
  setbufvar(logbuf, '&modifiable', 1)
  try
    setbufline(logbuf, 1, [header] + current.lines)
    if count > len(current.lines) + 1
      deletebufline(logbuf, len(current.lines) + 2, '$')
    endif
  finally
    setbufvar(logbuf, '&modifiable', 0)
    setbufvar(logbuf, '&modified', 0)
  endtry
  for win in follow
    win_execute(win, "call cursor(line('$'), 1)")
  endfor
enddef

def ShowLog()
  if current.phase ==# 'idle'
    g:VimrcWarn('尚未运行项目任务')
    return
  endif
  if OwnLog() && bufwinid(logbuf) > 0
    win_gotoid(bufwinid(logbuf))
  else
    botright :10new
    if OwnLog()
      execute 'buffer ' .. logbuf
    else
      logbuf = bufnr()
      b:vimrc_task_log = true
      setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted undolevels=-1
      setlocal filetype=vimrctask
      nnoremap <buffer> <silent> q <Cmd>close<CR>
      nnoremap <buffer> <silent> <CR> <Cmd>call <SID>Jump()<CR>
    endif
    setlocal nonumber norelativenumber nowrap nolist signcolumn=no nofoldenable
  endif
  Render()
  cursor(line('$'), 1)
enddef

# A raw channel also bounds a single, potentially unterminated line. Strip
# ANSI colours and controls before displaying output from a build tool.
def Record(raw: string): string
  var line = substitute(raw, '\e\[[0-9;?]*[a-zA-Z]', '', 'g')
  line = substitute(line, '\r$', '', '')
  line = substitute(line, '[[:cntrl:]]', ' ', 'g')
  if strlen(line) > 1024 && strchars(line) > 1024
    current.clipped = true
    return strcharpart(line, 0, 1024) .. '…'
  endif
  return line
enddef

def Output(token: number, message: string)
  if token != sequence
    return
  endif
  # Vim can coalesce a very large burst into one callback. Discard its
  # oldest complete records before split() allocates an item per line.
  var text = current.pending .. message
  if strlen(text) > 262144
    var cut = strridx(text, "\n", strlen(text) - 262144)
    if cut >= 0
      text = strpart(text, cut + 1)
      current.lines = []
      current.clipped = true
    endif
  endif
  var lines = split(text, "\n", true)
  current.pending = remove(lines, -1)
  if strlen(current.pending) > 8192
    current.pending = Record(current.pending)
  endif
  if empty(lines)
    return
  endif
  var overflow = len(current.lines) + len(lines) - MAX_LINES
  if overflow > 0
    current.clipped = true
    current.lines = current.lines[overflow :]
  endif
  extend(current.lines, map(lines[-MAX_LINES :], (_, line) => Record(line)))
  if OwnLog() && repaint < 0
    repaint = timer_start(100, (_) => Render())
  endif
enddef

def Finish(phase: string)
  if !empty(current.pending)
    Output(sequence, "\n")
  endif
  sequence += 1
  current.phase = phase
  if current.timer >= 0
    timer_stop(current.timer)
  endif
  Render()
  redrawstatus
  g:VimrcInfo(printf('任务 %s  %s  %.2fs  :VimrcTaskLog', current.name, phase,
    reltimefloat(reltime(current.started))))
enddef

def Stop(reason: string = 'cancelled')
  if current.phase !=# 'running'
    return
  endif
  var job = get(current, 'job', v:null)
  try
    Finish(reason)
  finally
    if type(job) == v:t_job && job_status(job) ==# 'run'
      job_stop(job, 'kill')
    endif
  endtry
enddef

# Process exit and EOF can arrive in either order. Invalidate callbacks before
# a replacement task starts, including when a timeout races the last output.
def Done(token: number, exit_code: any = v:null)
  if token != sequence
    return
  endif
  if type(exit_code) != v:t_number
    current.closed = true
  else
    current.exited = true
    current.exit_code = exit_code
  endif
  if current.closed && current.exited
    Finish(current.exit_code == 0 ? 'done' : 'failed')
  endif
enddef

def Start(requested: string, repeat: bool = false): bool
  if current.phase ==# 'running'
    g:VimrcWarn('任务运行中，可用 :VimrcTaskStop 停止')
    return false
  elseif !g:VimrcLocalSource(false)
    g:VimrcWarn('只支持在本地文件中启动任务')
    return false
  elseif !has('job') || !has('channel') || !has('timers')
    g:VimrcWarn('项目任务需要 Vim +job、+channel 和 +timers')
    return false
  endif
  var root = g:VimrcProjectRoot()
  var tasks = Tasks(root)
  if repeat && !CanRepeat(root, tasks)
    g:VimrcWarn('当前项目没有可重跑的原任务，请用 :VimrcTask 重新选择')
    return false
  elseif empty(tasks)
    g:VimrcWarn('请在 g:vimrc_tasks 中为当前项目配置任务')
    return false
  endif
  var name = requested
  if empty(name)
    tasks = deepcopy(tasks)
    var names = sort(keys(tasks))
    var choices = mapnew(names, (i, key) => printf('%d. %s', i + 1, key))
    var choice = inputlist(['选择项目任务（0 取消）'] + choices)
    if choice < 1 || choice > len(names)
      return false
    endif
    name = names[choice - 1]
    if current.phase ==# 'running' || !g:VimrcLocalSource(false) || root !=# g:VimrcProjectRoot()
          || tasks[name] !=# get(Tasks(root), name, [])
      g:VimrcWarn('项目或任务已变化，请重新选择')
      return false
    endif
  elseif !has_key(tasks, name)
    g:VimrcWarn('当前项目未配置该任务，请用 :VimrcTask 查看可用任务')
    return false
  endif
  const token = sequence
  current = {
    phase: 'running', name: name, root: root, argv: copy(tasks[name]),
    lines: [], pending: '', clipped: false, timer: -1, started: reltime(),
    closed: false, exited: false, exit_code: -1,
  }
  Render()
  try
    current.job = job_start(current.argv, {
      cwd: root, in_io: 'null', out_io: 'pipe', err_io: 'out', out_mode: 'raw',
      out_cb: (_, text) => Output(token, text),
      close_cb: (_) => Done(token),
      exit_cb: (_, status) => Done(token, status),
    })
    if job_status(current.job) ==# 'fail'
      Finish('failed')
      return false
    endif
  catch
    current.lines = [Record(v:exception)]
    Finish('failed')
    return false
  endtry
  if token == sequence
    var timeout: any = get(g:, 'vimrc_task_timeout', 600000)
    current.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 600000, (_) => {
      if token == sequence
        Stop('timeout')
      endif
    })
    redrawstatus
  endif
  return current.phase ==# 'running' || current.phase ==# 'done'
enddef

# Let action history distinguish a dispatched task from a cancelled picker.
def g:VimrcStartTask(repeat: bool = false): bool
  return Start(repeat ? current.name : '', repeat)
enddef

command! -nargs=? -complete=customlist,Complete VimrcTask call Start(<q-args>)
command! VimrcTaskRerun call g:VimrcStartTask(true)
command! VimrcTaskStop call Stop()
command! VimrcTaskLog call ShowLog()

def g:VimrcConfigureTasks()
  Stop()
  g:VimrcRegisterStatuslineSegment({fn: 'g:VimrcTaskStatusline', hl: 'SimpleLineDiagWarn'})
  augroup vimrc_tasks
    autocmd!
    autocmd VimLeavePre * call Stop()
  augroup END
enddef

g:VimrcConfigureTasks()
