vim9script

import './task_results.vim' as Results
import './test_runs.vim' as Tests
import '../workbench/picker_view.vim' as View

# Only the user's explicit per-root argv lists are executable. Listing actions
# uses the workbench's cached root, but execution always resolves it again.
const MAX_LINES = 1000
const MAX_HISTORY = 8
var history: list<dict<any>> = []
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

# A command's argument boundaries matter. Keep an identity for the exact
# list, never an executable command or its arguments in a history entry.
def Fingerprint(argv: list<any>): string
  return sha256(string(argv))
enddef

def LastFailure(root: string): dict<any>
  for item in history
    if item.root ==# root && (item.phase ==# 'failed' || item.phase ==# 'timeout')
      return item
    endif
  endfor
  return {}
enddef

def CanRepeat(item: dict<any>, root: string, tasks: dict<any>): bool
  return current.phase !=# 'running' && !empty(item) && item.root ==# root
    && (has_key(item, 'test') ? !&modified && Tests.CanRepeat(item)
      : has_key(tasks, item.name) && item.fingerprint ==# Fingerprint(tasks[item.name]))
enddef

def LocalSource(): bool
  return g:VimrcLocalProjectSource(false)
enddef

def g:VimrcTaskState(): dict<any>
  var running = current.phase ==# 'running'
  var root = (exists('g:vimrc_tasks') || !empty(history) || running) && LocalSource()
    ? g:VimrcCachedRoot() : ''
  var tasks = Tasks(root)
  return {
    has_history: !empty(root) && indexof(history, (_, item) => item.root ==# root) >= 0,
    can_export: !empty(root) && current.root ==# root && get(current, 'has_positions', false),
    id: get(current, 'id', 0), configured: !empty(tasks), running: running,
    can_stop: running && !empty(root) && current.root ==# root,
    has_log: current.phase !=# 'idle', can_rerun: CanRepeat(current, root, tasks),
    can_rerun_failed: CanRepeat(LastFailure(root), root, tasks),
    phase: current.phase, root: current.root, name: current.name, exit_code: current.exit_code,
  }
enddef

# Native snapshots are frequent. Do not fingerprint argv, read logs, or
# report a job from a different project or a connected remote workspace.
def g:VimrcTaskSummary(): dict<any>
  if (current.phase ==# 'idle' && !exists('g:vimrc_tasks')) || !LocalSource()
    return {}
  endif
  var root = g:VimrcCachedRoot()
  if !empty(root) && current.root ==# root
    return {id: current.id, phase: current.phase, name: current.name}
  endif
  return empty(Tasks(root)) ? {} : {phase: 'idle', name: ''}
enddef

def g:VimrcTaskStatusline(): string
  if has_key(current, 'test')
    return LocalSource() && g:VimrcCachedRoot() ==# current.root
      ? printf('Test %s %s', current.test.runner, current.phase) : ''
  endif
  return current.phase ==# 'running' ? 'Task ' .. current.name : ''
enddef

def Complete(prefix: string, _: string, _: number): list<string>
  return filter(sort(keys(Tasks(SourceRoot()))), (_, name) => stridx(name, prefix) == 0)
enddef

# Preserve the original log for display. Parse test locations consistently
# from the live log, the history picker and filtered exports.
def Location(run: dict<any>, raw: string): string
  return has_key(run, 'test') ? Tests.Location(raw, run.test) : raw
enddef

# Jump only on explicit Enter. Output is never an Ex command, and the task
# cannot direct Vim to arbitrary files outside its original project.
def Jump()
  var record = b:vimrc_task_id == get(current, 'id', 0)
    ? current : RecordFor(b:vimrc_task_id, b:vimrc_task_root)
  var item = Results.Parse(Location(record, getline('.')))
  if empty(item) || line('.') == 1
    g:VimrcWarn('当前行没有文件位置')
    return
  endif
  var path = Results.File(b:vimrc_task_root, item.path)
  if empty(path)
    g:VimrcWarn('仅支持跳转到项目内已有文件')
    return
  endif
  OpenSource(path, item, false)
enddef

def OpenSource(path: string, item: dict<any>, split: bool)
  var origin = win_getid()
  try
    execute (split ? 'vertical split ' : 'edit ') .. fnameescape(path)
  catch /^Vim\%((\a\+)\)\=:E36:/
    g:VimrcWarn('窗口空间不足，无法分屏定位')
    return
  endtry
  if (split ? win_getid() == origin : win_getid() != origin) || resolve(expand('%:p')) !=# path
    return
  endif
  cursor(item.lnum, Results.ByteColumn(item, getline(item.lnum)))
  normal! zvzz
enddef

def RecordFor(id: number, root: string): dict<any>
  for item in history
    if item.id == id && item.root ==# root
      return item
    endif
  endfor
  return {}
enddef

def SourceRoot(): string
  return LocalSource() ? g:VimrcProjectRoot('', true) : ''
enddef

def OutputRecord(number: string, from_log: bool): dict<any>
  var log = from_log && &filetype ==# 'vimrctask' && &buftype ==# 'nofile'
  var root = log ? get(b:, 'vimrc_task_root', '') : SourceRoot()
  if empty(root) || (!empty(number) && number !~# '\m^[1-9][0-9]*$')
    return {}
  endif
  var id = empty(number) ? (log ? get(b:, 'vimrc_task_id', 0) : get(current, 'id', 0)) : str2nr(number)
  return RecordFor(id, root)
enddef

def CompleteRun(prefix: string, _: string, _: number): list<string>
  var root = SourceRoot()
  return mapnew(filter(copy(history), (_, item) => item.root ==# root
    && stridx(string(item.id), prefix) == 0), (_, item) => string(item.id))
enddef

def CompleteRerun(prefix: string, _: string, _: number): list<string>
  var root = SourceRoot()
  var tasks = Tasks(root)
  return mapnew(filter(copy(history), (_, item) => stridx(string(item.id), prefix) == 0
    && CanRepeat(item, root, tasks)), (_, item) => string(item.id))
enddef

def g:VimrcTaskResults(location: bool, number: string = ''): bool
  var record = OutputRecord(number, !location)
  if empty(record)
    g:VimrcWarn('请从原项目选择已结束的任务')
    return false
  endif
  var rows = has_key(record, 'test') && record.phase ==# 'failed'
    ? Tests.Failures(record) : Results.Collect(record)
  if empty(rows)
    g:VimrcWarn('日志中没有可用的项目文件位置，原列表未变')
    return false
  endif
  var spec = {items: rows, title: printf('Task #%d %s [%s]', record.id, record.name, record.phase),
    context: {vimrc: 'task', task_id: record.id, name: record.name, root: record.root,
      clipped: record.clipped, phase: record.phase}}
  return g:VimrcPublishResults(location, spec)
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
  RenderLog(logbuf, current)
enddef

def RenderLog(buf: number, task: dict<any>)
  setbufvar(buf, 'vimrc_task_root', task.root)
  setbufvar(buf, 'vimrc_task_id', task.id)
  var header = printf('Task #%d %s  [%s%s]%s  Enter 定位  f 搜索  Q 导出  q 关闭', task.id, task.name,
    task.phase, task.exit_code >= 0 ? ' ' .. task.exit_code : '',
    task.clipped ? '  …已截断' : '')
  if has_key(task, 'test')
    header ..= '  · ' .. task.test.label
  endif
  var count = getbufinfo(buf)[0].linecount
  var follow = filter(win_findbuf(buf), (_, win) => line('.', win) == count)
  setbufvar(buf, '&modifiable', 1)
  try
    setbufline(buf, 1, [header] + task.lines)
    if count > len(task.lines) + 1
      deletebufline(buf, len(task.lines) + 2, '$')
    endif
  finally
    setbufvar(buf, '&modifiable', 0)
    setbufvar(buf, '&modified', 0)
  endtry
  for win in follow
    win_execute(win, "call cursor(line('$'), 1)")
  endfor
enddef

def NewLog(task: dict<any>, live: bool, at: number = 1): bool
  # Establish ownership before user hooks can switch windows. Otherwise
  # BufEnter or FileType can redirect the first render into a source file.
  try
    noautocmd botright :10new
  catch /^Vim\%((\a\+)\)\=:E36:/
    g:VimrcWarn('窗口空间不足，请稍后打开任务日志')
    return false
  endtry
  var buf = bufnr()
  noautocmd setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted undolevels=-1
  noautocmd setlocal nonumber norelativenumber nowrap nolist signcolumn=no nofoldenable
  if live
    logbuf = buf
    b:vimrc_task_log = true
  endif
  nnoremap <buffer> <silent> q <Cmd>close<CR>
  nnoremap <buffer> <silent> f <Cmd>VimrcTaskFind<CR>
  nnoremap <buffer> <silent> Q <Cmd>VimrcTaskQuickfix<CR>
  nnoremap <buffer> <silent> <CR> <Cmd>call <SID>Jump()<CR>
  noautocmd call RenderLog(buf, task)
  cursor(live ? line('$') : at, 1)
  # FileType remains available to plugins. Nothing below writes to the
  # current buffer, even if a hook closes the scratch window.
  setlocal filetype=vimrctask
  return bufloaded(buf) && getbufvar(buf, '&buftype') ==# 'nofile'
enddef

# Search immutable output records only. No file lookup or buffer loads while
# typing. The log ID and original line number stay attached through filtering.
var finder: dict<any> = {}

def CloseFind(id: number, _: any)
  if get(finder, 'id', 0) == id
    if finder.preview > 0
      popup_close(finder.preview)
    endif
    finder = {}
  endif
enddef

def DismissFind()
  if !empty(finder)
    popup_close(finder.id)
  endif
enddef

def FindSource(): list<any>
  var log = &filetype ==# 'vimrctask' && &buftype ==# 'nofile'
  var root = log ? get(b:, 'vimrc_task_root', '') : SourceRoot()
  if log && (!empty(get(g:, 'simpleremote_workspace', {})) || !empty(get(g:, 'vimrc_remote_workspace', {})))
    root = ''
  endif
  return [root, log ? get(b:, 'vimrc_task_id', -1) : 0, win_getid(), bufnr(), b:changedtick]
enddef

def PreviewFind()
  if finder.preview <= 0
    return
  endif
  var row = get(finder.rows, line('.', finder.id) - 1, {})
  clearmatches(finder.preview)
  if empty(row)
    popup_settext(finder.preview, [''])
    return
  endif
  var run = finder.by_id[row.id]
  var first = max([0, row.index - 2])
  var heading = printf('#%d %s [%s]%s', run.id, run.name, run.phase,
    run.clipped ? ' …已截断' : '')
  # Clip long output around the first literal term, even after wide text.
  var span = empty(finder.term) ? [-1, -1]
    : matchstrpos(run.lines[row.index], '\c\V' .. escape(finder.term, '\'))[1 : 2]
  g:VimrcSourceExcerpt(finder, heading, run.lines[first : row.index + 2],
    first + 2, row.index + 2, span[0] + 1, span[1] - span[0])
enddef

def RenderFind()
  var rows = copy(finder.all)
  finder.term = ''
  for term in split(tolower(finder.query))
    if term =~# '^#[0-9]\+$'
      filter(rows, (_, row) => '#' .. row.id ==# term)
    elseif term =~# '^@.'
      filter(rows, (_, row) => stridx(row.name, strpart(term, 1)) >= 0)
    else
      if empty(finder.term)
        finder.term = term
      endif
      filter(rows, (_, row) => stridx(row.search, term) >= 0)
    endif
  endfor
  if finder.locations
    for row in rows
      if !has_key(row, 'location')
        var run = finder.by_id[row.id]
        row.location = !empty(Results.Parse(Location(run, run.lines[row.index])))
      endif
    endfor
    filter(rows, (_, row) => row.location)
  endif
  finder.rows = rows
  popup_setoptions(finder.id, {title: printf(' 任务输出 %d/%d%s  %s ', len(rows), len(finder.all),
    finder.locations ? ' · 位置格式' : '', empty(finder.query) ? '@任务 #编号  Ctrl-F 位置' : '> ' .. finder.query)})
  popup_settext(finder.id, empty(rows) ? ['无匹配输出，Ctrl-U 清空筛选']
    : mapnew(rows, (_, row) => row.display))
  win_execute(finder.id, 'call cursor(1, 1)')
  PreviewFind()
enddef

def UseFind(key: string)
  if empty(finder.rows)
    return
  endif
  var root = finder.source[0]
  var row = finder.rows[line('.', finder.id) - 1]
  var run = finder.by_id[row.id]
  var publish = key ==# "\<C-Q>" || key ==# "\<C-L>"
  if finder.source !=# FindSource() || RecordFor(run.id, root) isnot run
      || (publish && indexof(values(finder.by_id), (_, past) => RecordFor(past.id, root) isnot past) >= 0)
    DismissFind()
    g:VimrcWarn('任务记录已过期或项目已变化，请重新搜索')
    return
  endif
  if publish
    # Collect once, sharing the same file-read budget across all runs.
    var lines = mapnew(finder.rows, (_, hit) =>
      Location(finder.by_id[hit.id], finder.by_id[hit.id].lines[hit.index]))
    var entries = Results.Collect({id: 0, root: root, lines: lines})
    if empty(entries)
      g:VimrcWarn('筛选结果中没有可用的项目文件位置，原列表未变')
      return
    endif
    for entry in entries
      var hit = finder.rows[entry.user_data.log_line - 2]
      entry.user_data = {task_id: hit.id, log_line: hit.index + 2}
    endfor
    var spec = {items: entries, title: 'Task output · ' .. finder.query,
      context: {vimrc: 'task-find', root: root, query: finder.query}}
    DismissFind()
    g:VimrcPublishResults(key ==# "\<C-L>", spec)
  elseif key ==# "\<C-V>"
    var item = Results.Parse(Location(run, run.lines[row.index]))
    var path = empty(item) ? '' : Results.File(root, item.path)
    if empty(path)
      g:VimrcWarn('仅支持跳转到项目内已有文件')
      return
    endif
    DismissFind()
    OpenSource(path, item, true)
  else
    var local = finder.source[1] > 0
    DismissFind()
    if local
      cursor(row.index + 2, 1)
      normal! zz
    else
      NewLog(run, false, row.index + 2)
    endif
  endif
enddef

def FindKey(id: number, key: string): bool
  if key ==# "\<Esc>" || key ==# "\<C-C>"
    popup_close(id)
  elseif index(["\<CR>", "\<kEnter>", "\<C-V>", "\<C-Q>", "\<C-L>"], key) >= 0
    UseFind(key)
  elseif index(["\<Home>", "\<End>", "\<PageUp>", "\<PageDown>"], key) >= 0
    var step = max([1, finder.list_height - 1])
    var next = key ==# "\<Home>" ? 1 : key ==# "\<End>" ? len(finder.rows)
      : line('.', id) + (key ==# "\<PageUp>" ? -step : step)
    win_execute(id, 'call cursor(' .. max([1, min([next, len(finder.rows)])]) .. ', 1)')
    PreviewFind()
  elseif index(["\<Up>", "\<C-P>", "\<S-Tab>", "\<Down>", "\<C-N>", "\<Tab>"], key) >= 0
    popup_filter_menu(id, index(["\<Up>", "\<C-P>", "\<S-Tab>"], key) >= 0 ? "\<Up>" : "\<Down>")
    PreviewFind()
  else
    if key ==# "\<C-F>"
      finder.locations = !finder.locations
    elseif key ==# "\<C-U>"
      finder.query = ''
      finder.locations = false
    elseif index(["\<BS>", "\<C-H>", "\<Del>"], key) >= 0
      finder.query = strcharpart(finder.query, 0, max([0, strchars(finder.query) - 1]))
    elseif key =~# '^[[:print:]]$' && strchars(finder.query) < 256
      finder.query ..= key
    else
      return true
    endif
    RenderFind()
  endif
  return true
enddef

def g:VimrcTaskFind(query: string = ''): bool
  DismissFind()
  var source = FindSource()
  var runs = filter(copy(history), (_, run) => run.root ==# source[0]
    && (source[1] == 0 || source[1] == run.id))
  if empty(runs) || !has('popupwin')
    g:VimrcWarn('需要 Vim 弹窗和本项目已结束的任务记录')
    return false
  endif
  var all: list<dict<any>> = []
  var by_id: dict<any> = {}
  for run in runs
    by_id[run.id] = run
    # Index each completed run on first use. Cache only display metadata
    # on the record, so eviction also frees its index. Rows never hold
    # references to the full run or to the user's search query.
    if !has_key(run, 'index')
      var name = tolower(run.name)
      run.index = []
      for [i, text] in items(run.lines)
        add(run.index, {id: run.id, name: name, index: i, search: tolower(text),
          display: printf('#%d %s  %4d │ %s', run.id, run.name, i + 2, strcharpart(text, 0, 104))})
      endfor
    endif
    extend(all, run.index)
  endfor
  finder = {source: source, by_id: by_id, all: all, locations: false,
    query: substitute(strcharpart(query, 0, 256), '[[:cntrl:]]', ' ', 'g')}
  extend(finder, g:VimrcSourceWindows('vimrc_task_find', len(all), &lines >= 18 ? 6 : 0,
    ' Enter 日志  Ctrl-V 分屏定位  Ctrl-Q/L 导出  Esc 关闭 ', FindKey, CloseFind))
  RenderFind()
  return true
enddef

# Resolve a stable run ID after the prompt. Another run may have completed
# and shifted or evicted history while a picker was open.
def Archive(number: string): bool
  var record = OutputRecord(number, false)
  if empty(record)
    g:VimrcWarn('任务记录已过期或当前项目已变化')
    return false
  endif
  return NewLog(record, false)
enddef

def ChooseHistory(row: dict<any>, _mode: string)
  Archive(string(row.task_id))
enddef

def g:VimrcTaskHistory(): bool
  var root = SourceRoot()
  var rows: list<dict<any>> = []
  for item in history
    if item.root ==# root
      var label = printf('#%d  %s  [%s %d]  %.2fs  %d 行%s', item.id, item.name,
        item.phase, item.exit_code, item.elapsed, len(item.lines), item.clipped ? ' …' : '')
      add(rows, {display: label, task_id: item.id})
    endif
  endfor
  if empty(rows)
    g:VimrcWarn('本项目暂无已结束的任务')
    return false
  endif
  if exists(':SimpleFinderFiles') == 2 || exists('*simplefinder#Pick')
    simplefinder#Pick({title: '项目任务历史', items: rows, Accept: ChooseHistory,
      hint: 'Enter 查看日志  :VimrcTaskRerun 编号 重跑  Esc 取消'})
    return true
  endif
  var choice = inputlist(['选择任务日志（0 取消）']
    + mapnew(rows, (i, row) => printf('%d. %s', i + 1, row.display)))
  return choice >= 1 && choice <= len(rows) && Archive(string(rows[choice - 1].task_id))
enddef

def ShowLog(number: string = '')
  if !empty(number)
    Archive(number)
    return
  endif
  if current.phase ==# 'idle'
    g:VimrcWarn('尚未运行项目任务')
    return
  endif
  if !OwnLog()
    NewLog(current, true)
    return
  endif
  if bufwinid(logbuf) > 0
    win_gotoid(bufwinid(logbuf))
  else
    try
      execute 'noautocmd botright sbuffer ' .. logbuf
      noautocmd resize 10
    catch /^Vim\%((\a\+)\)\=:E36:/
      g:VimrcWarn('窗口空间不足，请稍后打开任务日志')
      return
    endtry
    noautocmd setlocal nonumber norelativenumber nowrap nolist signcolumn=no nofoldenable
  endif
  if !OwnLog() || bufnr() != logbuf
    return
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

# A background job can finish while the source and cursor are unchanged.
# Publish transitions only, so log output never turns into palette polling.
def TaskChanged()
  redrawstatus
  if exists('#User#VimrcWorkbenchChanged')
    try
      silent doautocmd <nomodeline> User VimrcWorkbenchChanged
    catch
      g:VimrcWarn('任务状态已变化，工作台刷新失败 ' .. v:exception)
    endtry
  endif
enddef

def Finish(phase: string)
  if !empty(current.pending)
    Output(sequence, "\n")
  endif
  sequence += 1
  current.phase = phase
  if phase ==# 'done' && has_key(current, 'test') && Tests.NoMatch(current.test, current.lines)
    current.phase = 'failed'
    if len(current.lines) == MAX_LINES
      remove(current.lines, 0)
      current.clipped = true
    endif
    add(current.lines, '[JVide] 未匹配到可运行的测试，请重新选择测试或文件')
  endif
  current.fingerprint = Fingerprint(remove(current, 'argv'))
  current.has_positions = indexof(current.lines,
    (_, raw) => !empty(Results.Parse(Location(current, raw)))) >= 0
  # Retain only output and display metadata. Never keep a job, argv or
  # callback in the history. Each finished log is immutable after EOF.
  insert(history, {id: current.id, root: current.root, name: current.name, phase: current.phase,
    fingerprint: current.fingerprint,
    lines: current.lines, clipped: current.clipped, exit_code: current.exit_code,
    elapsed: reltimefloat(reltime(current.started))})
  if has_key(current, 'test')
    history[0].test = current.test
    history[0].has_positions = current.has_positions
  endif
  if len(history) > MAX_HISTORY
    remove(history, -1)
  endif
  if current.timer >= 0
    timer_stop(current.timer)
  endif
  if current.exit_timer >= 0
    timer_stop(current.exit_timer)
  endif
  Render()
  g:VimrcInfo(printf('任务 %s  %s  %.2fs  :VimrcTaskLog', current.name, current.phase,
    reltimefloat(reltime(current.started))))
  TaskChanged()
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

# An idle PTY can miss both EOF and the exit notification until a
# key arrives. Reap the child while a task is active. job_status() may
# synchronously call exit_cb, which owns the status and timer cleanup.
def AwaitExit(token: number, timer: number)
  if token != sequence || current.exit_timer != timer
    timer_stop(timer)
    return
  endif
  job_status(current.job)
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

def Start(requested: string, mode: string = 'run'): bool
  if current.phase ==# 'running'
    g:VimrcWarn('任务运行中，可用 :VimrcTaskStop 停止')
    return false
  elseif !LocalSource()
    g:VimrcWarn('只支持在本地文件中启动任务')
    return false
  elseif !has('job') || !has('channel') || !has('timers')
    g:VimrcWarn('项目任务需要 Vim +job、+channel 和 +timers')
    return false
  endif
  var root = g:VimrcProjectRoot('', true)
  var tasks = Tasks(root)
  var name = requested
  if mode !=# 'run'
    # Select first, then validate. A changed or removed task must never
    # silently fall through to a different, older command.
    var item = mode ==# 'failed' ? LastFailure(root)
      : empty(requested) ? current : OutputRecord(requested, false)
    if !CanRepeat(item, root, tasks)
      g:VimrcWarn('当前项目没有可重跑的原任务，请用 :VimrcTask 重新选择')
      return false
    endif
    if has_key(item, 'test')
      return LaunchTest(root, 'last', item)
    endif
    name = item.name
  elseif empty(tasks)
    g:VimrcWarn('请在 g:vimrc_tasks 中为当前项目配置任务')
    return false
  endif
  if empty(name)
    tasks = deepcopy(tasks)
    var names = sort(keys(tasks))
    var choices = mapnew(names, (i, key) => printf('%d. %s', i + 1, key))
    var choice = inputlist(['选择项目任务（0 取消）'] + choices)
    if choice < 1 || choice > len(names)
      return false
    endif
    name = names[choice - 1]
    if current.phase ==# 'running' || root !=# SourceRoot()
          || tasks[name] !=# get(Tasks(root), name, [])
      g:VimrcWarn('项目或任务已变化，请重新选择')
      return false
    endif
  elseif !has_key(tasks, name)
    g:VimrcWarn('当前项目未配置该任务，请用 :VimrcTask 查看可用任务')
    return false
  endif
  return Launch(root, name, tasks[name])
enddef

def Launch(root: string, name: string, argv: list<any>, test: dict<any> = {}): bool
  const token = sequence
  current = {
    id: token + 1, phase: 'running', name: name, root: root, argv: copy(argv),
    lines: [], pending: '', clipped: false, timer: -1, started: reltime(),
    closed: false, exited: false, exit_code: -1, exit_timer: -1,
  }
  if !empty(test)
    current.test = test
  endif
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
    current.exit_timer = timer_start(250, function(AwaitExit, [token]), {repeat: -1})
    var timeout: any = get(g:, 'vimrc_task_timeout', 600000)
    current.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 600000, (_) => {
      if token == sequence
        Stop('timeout')
      endif
    })
    TaskChanged()
  endif
  return current.phase ==# 'running' || current.phase ==# 'done'
enddef

def LastTest(root: string): dict<any>
  for item in history
    if item.root ==# root && has_key(item, 'test')
      return item
    endif
  endfor
  return {}
enddef

def g:VimrcTestState(): dict<bool>
  if (!Tests.Active() && empty(history)) || !g:VimrcLocalProjectSource()
    return {}
  endif
  var root = g:VimrcCachedRoot()
  return Tests.State(root, current.phase ==# 'running', LastTest(root))
enddef

def g:VimrcTestIndex(preview: bool = false): dict<any>
  if (!preview && !Tests.Active()) || !g:VimrcLocalProjectSource()
    return {}
  endif
  return Tests.Index(g:VimrcCachedRoot(), current.phase ==# 'running' ? [current] + history : history, preview)
enddef

def g:VimrcRunIndexedTest(runner: string, lnum: number, label: string, revision: number = 0): bool
  return LaunchTest(SourceRoot(), 'nearest', {}, {
    runner: runner, lnum: lnum, label: label, revision: revision})
enddef

def LaunchTest(root: string, scope: string, last: dict<any>, row: dict<any> = {}): bool
  if current.phase ==# 'running'
    g:VimrcWarn('任务运行中，可用 :VimrcTaskStop 停止')
    return false
  elseif !has('job') || !has('channel') || !has('timers')
    g:VimrcWarn('测试需要 Vim +job、+channel 和 +timers')
    return false
  endif
  var plan = Tests.Plan(root, scope, last, row)
  if has_key(plan, 'error')
    g:VimrcWarn(plan.error)
    return false
  endif
  return Launch(root, plan.name, plan.argv, plan.test)
enddef

# Next/previous work without publishing a list. Never use the user's
# current quickfix index: it may now point at a completely different search.
def TestJump(rows: list<dict<any>>, backwards: bool): bool
  var source = resolve(expand('%:p'))
  var index = indexof(rows, (_, row) => row.filename ==# source && row.lnum == line('.')
    && row.col == col('.'))
  var offset = backwards ? -1 : 1
  var row = rows[index < 0 ? (backwards ? -1 : 0) : (index + offset + len(rows)) % len(rows)]
  if source !=# row.filename
    # Never let autowrite or a destructive bufhidden setting silently
    # decide the fate of a dirty source on a cross-file jump.
    if &modified
      g:VimrcWarn('请先保存当前文件再跨文件跳转')
      return false
    endif
    try
      execute 'edit ' .. fnameescape(row.filename)
    catch /^Vim\%((\a\+)\)\=:E37:/
      g:VimrcWarn('请先保存当前文件')
      return false
    endtry
    if resolve(expand('%:p')) !=# row.filename || !g:VimrcLocalProjectSource()
      return false
    endif
  else
    normal! m'
  endif
  cursor(row.lnum, row.col)
  normal! zvzz
  g:VimrcInfo(row.text)
  return true
enddef

def IndexedRecord(root: string, id: number, runner: string, label: string): dict<any>
  var record = RecordFor(id, root)
  if empty(root) || !g:VimrcLocalProjectSource() || empty(record)
      || !has_key(record, 'test') || record.test.scope !=# 'nearest'
      || record.test.runner !=# runner || record.test.label !=# label
      || root .. (root ==# '/' ? '' : '/') .. record.test.relative !=# expand('%:p')
      || !Tests.CanRepeat(record)
    return {}
  endif
  return record
enddef

# Preview only an exact location in this revision of this buffer. No opening
# files, checking paths emitted by the runner or exporting a list on redraw.
def g:VimrcIndexedFailure(id: number, runner: string, label: string): dict<any>
  var record = IndexedRecord(g:VimrcCachedRoot(), id, runner, label)
  if empty(record) || record.phase !=# 'failed' || get(record.test, 'source_buf', 0) != bufnr()
      || get(record.test, 'source_tick', -1) != b:changedtick
    return {}
  endif
  for raw in record.lines
    var issue = Results.Parse(Tests.Location(raw, record.test))
    if !empty(issue)
      if index([record.test.relative, './' .. record.test.relative, expand('%:p')], issue.path) < 0
          || issue.lnum > line('$')
        return {}
      endif
      return {lnum: issue.lnum, column: Results.ByteColumn(issue, getline(issue.lnum)),
        text: strtrans(strcharpart(issue.text, 0, 160))}
    endif
  endfor
  return {}
enddef

# The file picker binds a log to the exact run shown for this declaration.
# Never replace the user's quickfix list or use another test's newer result.
def g:VimrcIndexedTestResult(id: number, runner: string, label: string, failure: bool): bool
  var record = IndexedRecord(SourceRoot(), id, runner, label)
  if empty(record)
    g:VimrcWarn('原测试记录已过期或运行器已更改')
    return false
  endif
  if failure
    var rows = Tests.Failures(record)
    if !empty(rows)
      return TestJump(rows[: 0], false)
    endif
  endif
  return NewLog(record, false)
enddef

def g:VimrcCanSetupTests(): bool
  var root = g:VimrcCachedRoot()
  var all: any = get(g:, 'vimrc_tests', {})
  return current.phase !=# 'running' && !empty(root) && g:VimrcLocalProjectSource()
    && type(all) == v:t_dict && !has_key(all, root)
enddef

def g:VimrcTest(action: string): bool
  if action ==# 'setup'
    return g:VimrcChooseTests(true)
  endif
  var root = SourceRoot()
  if empty(root) || !g:VimrcLocalProjectSource()
    g:VimrcWarn('测试需要本地项目文件')
    return false
  endif
  var last = LastTest(root)
  if index(['nearest', 'file', 'project', 'last'], action) >= 0
    return LaunchTest(root, action, last)
  elseif empty(last)
    g:VimrcWarn('本项目还没有已完成的测试')
    return false
  endif
  var rows = Tests.Failures(last)
  if action ==# 'results'
    if empty(rows)
      return NewLog(last, false)
    endif
    return g:VimrcPublishResults(false, {
      title: printf('Test #%d %s · %s', last.id, last.test.runner, last.test.label),
      items: rows, context: {vimrc: 'test', task_id: last.id, root: root, clipped: last.clipped}})
  elseif empty(rows) || index(['next', 'prev'], action) < 0
    g:VimrcWarn('上次测试没有可用的失败位置，请用 :VimrcTestResults 查看日志')
    return false
  endif
  return TestJump(rows, action ==# 'prev')
enddef

# Select a session preset without starting a command. The picker owns input
# until activation. A callback can then restore the original file selection.
var setup: dict<any> = {}

def SetupSource(): list<any>
  return [win_getid(), bufnr(), b:changedtick, expand('%:p'), line('.'), col('.'), getcwd()]
enddef

def SetupClosed(id: number, _: any)
  if id == get(setup, 'id', -1)
    setup = {}
    View.Changed()
  endif
enddef

def DismissSetup()
  if !empty(setup)
    popup_close(setup.id)
  endif
enddef

def SetupPaint(position: number)
  setup.index = max([0, min([position, len(setup.rows) - 1])])
  var rows: list<dict<any>> = [View.Line('只对可信项目启用 · 本会话有效', 'Title')]
  for part in setup.path
    add(rows, View.Line(part, 'Identifier'))
  endfor
  var cursor = len(rows) + setup.index + 1
  for [index, runner] in items(setup.rows)
    var selected = setup.index == index
    var text = (selected ? '›' : ' ') .. runner.display
    add(rows, selected ? View.Line(View.Pad(text, setup.width), 'PmenuSel') : View.Line(text))
  endfor
  add(rows, View.Line('↑↓ 选择   Enter 确认   Esc 取消', 'Type'))
  View.Draw(setup, rows, cursor, 0, len(setup.path) + 2, len(setup.rows))
enddef

def SetupKey(id: number, event: string): bool
  if id != get(setup, 'id', -1)
    return true
  endif
  var key = View.Pointer(setup, event, (pos, _) => SetupPaint(pos))
  var cancel = index(["\<Esc>", "\<C-C>", '0', 'q'], key) >= 0
  var index = setup.index
  if !cancel && index(["\<CR>", "\<kEnter>"], key) < 0
    if key =~# '^[1-9]$'
      index = str2nr(key) - 1
    elseif index(['j', "\<Down>", "\<C-N>", "\<Tab>"], key) >= 0
      index += 1
    elseif index(['k', "\<Up>", "\<C-P>", "\<S-Tab>"], key) >= 0
      index -= 1
    else
      return true
    endif
    SetupPaint(index)
    return true
  endif
  var choice = get(setup.rows, index, {})
  var previous = setup
  DismissSetup()
  if previous.source !=# SetupSource() || previous.root !=# SourceRoot() || !g:VimrcCanSetupTests()
      || (previous.gated && empty(g:VimrcWorkbenchCapabilities(['simple_test_setup'])))
    g:VimrcWarn('来源、配置或任务已变化，取消选择运行器')
    return true
  endif
  if !cancel
    if index < 0 || empty(choice) || !Tests.Setup(previous.root, choice.name)
      return true
    endif
    TaskChanged()
  endif
  if previous.Resume != null_function && previous.source ==# SetupSource()
    call(previous.Resume, [cancel])
  endif
  return true
enddef

def g:VimrcChooseTests(gated: bool = false, Resume: func = null_function): bool
  var root = SourceRoot()
  if empty(root) || !g:VimrcCanSetupTests()
      || (gated && empty(g:VimrcWorkbenchCapabilities(['simple_test_setup'])))
    g:VimrcWarn('请从未配置个人运行器且没有运行中任务的可信本地项目打开')
    return false
  endif
  if !has('popupwin')
    return TestSetup('')
  endif
  DismissSetup()
  var rows = Tests.Choices()
  var width = View.Width(max([68, strwidth(strtrans(root))]))
  # Show every character of the trusted path and the preset commands.
  var path = ['']
  for glyph in split(strtrans(root), '\zs')
    if strwidth(path[-1]) + strwidth(glyph) > width
      add(path, '')
    endif
    path[-1] ..= glyph
  endfor
  if width < max(mapnew(rows, (_, row) => strwidth('›' .. row.display)))
      || &lines - 4 < len(rows) + len(path) + 2
    g:VimrcWarn('请扩大窗口查看完整路径与运行器，或用 :VimrcTestSetup 指定运行器')
    return false
  endif
  var id = View.Open('vimrc_test_setup', width, SetupKey, SetupClosed)
  if id <= 0
    return false
  endif
  setup = {id: id, root: root, source: SetupSource(), rows: rows, gated: gated,
    path: path, width: width, Resume: Resume}
  SetupPaint(indexof(rows, (_, row) => row.matches))
  return true
enddef

def TestSetup(choice: string): bool
  if empty(choice) && has('popupwin')
    return g:VimrcChooseTests()
  endif
  if !Tests.Setup(SourceRoot(), choice)
    return false
  endif
  TaskChanged()
  return true
enddef

command! -nargs=? -complete=customlist,Tests.Complete VimrcTestSetup call TestSetup(<q-args>)
command! VimrcTestNearest call g:VimrcTest('nearest')
command! VimrcTestFile call g:VimrcTest('file')
command! VimrcTestProject call g:VimrcTest('project')
command! VimrcTestLast call g:VimrcTest('last')
command! VimrcTestResults call g:VimrcTest('results')
command! VimrcTestNext call g:VimrcTest('next')
command! VimrcTestPrev call g:VimrcTest('prev')

# Let action history distinguish a dispatched task from a cancelled picker.
def g:VimrcStartTask(repeat: bool = false): bool
  return Start('', repeat ? 'rerun' : 'run')
enddef

def g:VimrcRerunFailedTask(): bool
  return Start('', 'failed')
enddef

command! -nargs=? -complete=customlist,Complete VimrcTask call Start(<q-args>)
command! -nargs=? -complete=customlist,CompleteRerun VimrcTaskRerun call Start(<q-args>, 'rerun')
command! VimrcTaskRerunFailed call g:VimrcRerunFailedTask()
command! VimrcTaskStop call Stop()
command! -nargs=? -complete=customlist,CompleteRun VimrcTaskLog call ShowLog(<q-args>)
command! -nargs=* VimrcTaskFind call g:VimrcTaskFind(<q-args>)
command! VimrcTaskHistory call g:VimrcTaskHistory()
command! -nargs=? -complete=customlist,CompleteRun VimrcTaskQuickfix call g:VimrcTaskResults(false, <q-args>)
command! -nargs=? -complete=customlist,CompleteRun VimrcTaskLocations call g:VimrcTaskResults(true, <q-args>)

def g:VimrcConfigureTasks()
  DismissSetup()
  DismissFind()
  Stop()
  g:VimrcRegisterStatuslineSegment({fn: 'g:VimrcTaskStatusline', hl: 'SimpleLineDiagWarn'})
  augroup vimrc_tasks
    autocmd!
    autocmd BufUnload * call Tests.ForgetIndex(str2nr(expand('<abuf>')))
    autocmd VimResized,BufLeave,WinLeave * call DismissFind() | call DismissSetup()
    autocmd User SimpleRemoteConnected,SimpleRemoteWorkspaceChanged call DismissFind()
    autocmd VimLeavePre * call Stop()
  augroup END
enddef

g:VimrcConfigureTasks()
