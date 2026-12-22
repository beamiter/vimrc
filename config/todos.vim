vim9script

# A local project view. Loaded buffers own their whole path, even if an edit
# removed its last tag. The independent rg job never owns a result list.
const LIMIT = 1500
const FILE_BYTES = 1024 * 1024
const LABELS = ['TODO', 'FIXME', 'BUG', 'HACK', 'XXX', 'NOTE']
const TAGS = join(LABELS, '|')
const EXCLUDE = ['.git', '.hg', '.svn', 'node_modules', 'target']
var panel: dict<any> = {}

def Source(): list<any>
  return [win_getid(), bufnr(), bufname(), b:changedtick, getcwd()]
enddef

def Stop(s: dict<any>)
  s.busy = false
  if s.timer >= 0
    timer_stop(s.timer)
    s.timer = -1
  endif
  if type(s.job) == v:t_job && job_status(s.job) ==# 'run'
    job_stop(s.job, 'kill')
  endif
enddef

def Close(id: number, _: any)
  if get(panel, 'id', 0) == id
    Stop(panel)
    if panel.preview > 0
      popup_close(panel.preview)
    endif
    panel = {}
  endif
enddef

def Dismiss()
  if !empty(panel)
    popup_close(panel.id)
  endif
enddef

def InProject(path: string): bool
  return stridx(path, panel.prefix) == 0 && strlen(path) > strlen(panel.prefix) && path !~# '[[:cntrl:]]'
    && index(EXCLUDE, split(strpart(path, strlen(panel.prefix)), '/')[0]) < 0
    && resolve(path) ==# path
enddef

# Check the boundary at a literal tag instead of running a comment regex
# at every byte of the line. Accept standalone tags and common comment leaders.
def Comment(prefix: string): bool
  var left = trim(prefix, " \t")
  return empty(left) || left ==# '*' || left ==# '"'
    || left[-1 :] ==# '#' || left[-1 :] ==# ';' || left[-2 :] ==# '//'
    || left[-2 :] ==# '--' || (left[-1 :] ==# '*' && left =~# '\m/\*\+$')
enddef

def Add(file: dict<any>, lnum: number, text: string)
  if strlen(text) > 4096 || stridx(text, "\n") >= 0 || stridx(text, "\r") >= 0
    panel.limited = true
    return
  endif
  var tag = ''
  var pos = strlen(text)
  for label in LABELS
    var at = stridx(text, label)
    while at >= 0 && at < pos
      var after = at + strlen(label)
      if (after == strlen(text) || stridx(" \t:(!-", strpart(text, after, 1)) >= 0)
          && Comment(strpart(text, 0, at))
        pos = at
        tag = label
        break
      endif
      at = stridx(text, label, after)
    endwhile
  endfor
  if empty(tag)
    return
  endif
  var end = pos + strlen(tag)
  var owner = matchstr(strpart(text, end), '\m^\s*(\zs[^() ]\+\ze)')
  var rel = strpart(file.name, strlen(panel.prefix))
  var label = printf('%-5s %s:%d  %s', tag, rel, lnum, trim(strcharpart(strpart(text, end), 0, 160)))
  add(file.buf > 0 ? panel.all : panel.disk, {file: file, lnum: lnum, col: pos + 1, tag: tag, owner: tolower(owner),
    text: text, search: tolower(rel .. ' ' .. text), display: substitute(label, '[[:cntrl:]]', ' ', 'g')})
  if len(panel.all) + len(panel.disk) >= LIMIT
    panel.limited = true
  endif
enddef

# Cheap literal checks on whole chunks keep the more expensive per-line
# parsing off the hot path, including initial scans of unsaved buffers.
def Candidate(text: string): bool
  for tag in LABELS
    if stridx(text, tag) >= 0
      return true
    endif
  endfor
  return false
enddef

def Loaded()
  var buffers = getbufinfo({bufloaded: 1})
  sort(buffers, (a, b) => a.bufnr == b.bufnr ? 0 : a.bufnr == bufnr() ? -1
    : b.bufnr == bufnr() ? 1 : a.name <# b.name ? -1 : 1)
  var budget = 100000
  for info in buffers
    var buf = info.bufnr
    if empty(info.name) || !InProject(info.name)
      continue
    endif
    panel.live[info.name] = true
    if !info.listed || getbufvar(buf, '&buftype') !=# ''
        || !g:VimrcProjectBuffer(buf) || getfsize(info.name) > FILE_BYTES
      continue
    endif
    var file = {name: info.name, buf: buf, tick: info.changedtick}
    var last = min([budget, info.linecount])
    budget -= last
    if last < info.linecount
      panel.limited = true
    endif
    if last <= 0 || len(panel.all) >= LIMIT
      continue
    endif
    var first = 1
    while first <= last && len(panel.all) < LIMIT
      var lines = getbufline(buf, first, min([last, first + 511]))
      if Candidate(join(lines, "\n"))
        for [i, text] in items(lines)
          if Candidate(text)
            Add(file, first + i, text)
            if len(panel.all) >= LIMIT
              break
            endif
          endif
        endfor
      endif
      first += 512
    endwhile
  endfor
enddef

def Selected(): dict<any>
  return get(panel.rows, line('.', panel.id) - 1, {})
enddef

def Fresh(file: dict<any>): bool
  if file.buf == 0
    return getftype(file.name) ==# 'file' && filereadable(file.name)
      && getfsize(file.name) == file.size && getftime(file.name) == file.mtime
  endif
  var info = get(getbufinfo(file.buf), 0, {})
  return !empty(info) && info.loaded && info.listed && info.name ==# file.name
    && info.changedtick == file.tick && getbufvar(file.buf, '&buftype') ==# ''
    && g:VimrcProjectBuffer(file.buf)
enddef

def Preview()
  if panel.preview <= 0
    return
  endif
  clearmatches(panel.preview)
  var row = Selected()
  if empty(row)
    popup_settext(panel.preview, [''])
    return
  endif
  var file = row.file
  var first = file.buf > 0 ? max([1, row.lnum - 2]) : row.lnum
  var lines = file.buf > 0 && Fresh(file) ? getbufline(file.buf, first, row.lnum + 2) : [row.text]
  g:VimrcSourceExcerpt(panel, row.tag .. '  ' .. strpart(file.name, strlen(panel.prefix)),
    lines, len(lines) == 1 ? row.lnum : first, row.lnum, row.col, strlen(row.tag))
enddef

def Render()
  var rows = copy(panel.all)
  for term in split(tolower(panel.query))
    if term ==# '%'
      filter(rows, (_, row) => row.file.buf == panel.source[1])
    elseif term =~# '^#.'
      filter(rows, (_, row) => tolower(row.tag) ==# strpart(term, 1))
    elseif term =~# '^@.'
      filter(rows, (_, row) => row.owner ==# strpart(term, 1))
    else
      filter(rows, (_, row) => stridx(row.search, term) >= 0)
    endif
  endfor
  panel.rows = rows
  var title = printf(' 代码待办 %d/%d%s · %s  %s ', len(rows), len(panel.all),
    panel.limited ? '+' : '', panel.status, empty(panel.query) ? '#类型 @负责人 %当前文件' : panel.query)
  popup_setoptions(panel.id, {title: title})
  popup_settext(panel.id, empty(rows) ? [panel.busy ? '正在搜索项目…' : '无匹配待办，Ctrl-U 清空筛选']
    : mapnew(rows, (_, row) => row.display))
  win_execute(panel.id, 'call cursor(1, 1)')
  Preview()
enddef

# Keep partial disk output private until the child has exited AND the
# channel has drained. A cancelled scan must never update a later picker.
def Complete(s: dict<any>, status: string)
  if s isnot panel || !s.busy
    return
  endif
  Stop(s)
  var pos = line('.', s.id)
  # rg can report a binary file only at the end. Discard its tentative
  # rows on cancellation, a byte limit or a timeout before that event.
  if s.begin >= 0 && len(s.disk) > s.begin
    remove(s.disk, s.begin, -1)
  endif
  extend(s.all, s.disk)
  s.disk = []
  s.status = status
  Render()
  if pos > 1 && pos <= len(s.rows)
    win_execute(s.id, 'call cursor(' .. pos .. ', 1)')
    Preview()
  endif
enddef

def Finish(s: dict<any>)
  if s.closed && s.exited
    Complete(s, s.code == 0 || s.code == 1 ? '项目' : '磁盘搜索失败')
  endif
enddef

def Record(s: dict<any>, message: string)
  if s isnot panel || !s.busy
    return
  endif
  s.bytes += strlen(message) + 1
  if s.bytes > 8 * 1024 * 1024
    s.limited = true
    Complete(s, '输出达上限')
    return
  endif
  try
    var event = json_decode(message)
    var data = event.data
    if event.type ==# 'begin'
      s.file = {}
      s.begin = len(s.disk)
      var path = get(data.path, 'text', '')
      if !empty(path) && !has_key(s.live, path) && !bufloaded(path) && InProject(path) && getftype(path) ==# 'file'
        s.file = {name: path, buf: 0, mtime: getftime(path), size: getfsize(path)}
      endif
    elseif event.type ==# 'match' && len(s.all) + len(s.disk) < LIMIT
        && !empty(s.file) && has_key(data.lines, 'text')
        && get(data.path, 'text', '') ==# s.file.name
      var text: string = data.lines.text
      if strlen(text) <= 4098
        Add(s.file, data.line_number, substitute(text, '\m\r\=\n$', '', ''))
      else
        s.limited = true
      endif
    elseif event.type ==# 'end' && s.begin >= 0
      if type(get(data, 'binary_offset', v:null)) == v:t_number && len(s.disk) > s.begin
        remove(s.disk, s.begin, -1)
      endif
      s.begin = -1
      if len(s.all) + len(s.disk) >= LIMIT
        Complete(s, '达到上限')
      endif
    endif
  catch
    Complete(s, '磁盘输出无效')
  endtry
enddef

def HasRoot(root: string): bool
  var markers: any = get(g:, 'vimrc_root_markers', [])
  if root ==# '/' || type(markers) != v:t_list
    return false
  endif
  for marker in markers
    if type(marker) == v:t_string && !empty(marker) && !empty(getftype(root .. '/' .. marker))
      return true
    endif
  endfor
  return false
enddef

def Scan(s: dict<any>)
  var argv = ['rg', '--no-config', '--json', '--hidden', '--max-filesize', '1M', '--sort', 'path']
  for dir in EXCLUDE
    extend(argv, ['--glob', '!**/' .. dir .. '/**'])
  endfor
  extend(argv, ['--', '\b(' .. TAGS .. ')\b', s.root])
  s.job = job_start(argv, {cwd: s.root, in_io: 'null', err_io: 'null', out_mode: 'nl',
    out_cb: (_, message) => Record(s, message),
    close_cb: (_) => {
      s.closed = true
      Finish(s)
    },
    exit_cb: (_, code) => {
      s.code = code
      s.exited = true
      Finish(s)
    }})
  if job_status(s.job) ==# 'fail'
    Complete(s, '无法启动 rg')
  elseif s.busy
    s.timer = timer_start(10000, (_) => Complete(s, '搜索超时'))
  endif
enddef

# Recheck a whole export before writing anything. Reading each unopened file
# once catches same-size rewrites within the one-second mtime resolution.
def Verify(rows: list<dict<any>>): bool
  if !g:VimrcLocalProjectSource() || panel.source !=# Source() || panel.root !=# g:VimrcProjectRoot('', true)
    return false
  endif
  # Rows are grouped by file even after filtering. Keep only one file in memory.
  var previous = ''
  var disk: list<string> = []
  var budget = 16 * 1024 * 1024
  for row in rows
    var file = row.file
    var path = file.name
    if previous !=# path
      if !InProject(path) || !Fresh(file)
        return false
      endif
      previous = path
      if file.buf == 0
        budget -= file.size
        if budget < 0 || file.size < 0 || file.size > FILE_BYTES || bufloaded(path)
          return false
        endif
        try
          disk = readfile(path)
        catch
          return false
        endtry
      endif
    endif
    if file.buf == 0 && get(disk, row.lnum - 1, '') !=# row.text
      return false
    endif
  endfor
  return true
enddef

def Use(key: string)
  var row = Selected()
  if empty(row)
    return
  endif
  var export_list = key ==# "\<C-Q>" || key ==# "\<C-L>"
  if export_list && panel.busy
    g:VimrcWarn('正在补充磁盘结果，请稍后导出')
    return
  endif
  if !Verify(export_list ? panel.rows : [row])
    g:VimrcWarn('文件或项目已变化，或超出校验预算。请按 Ctrl-R 刷新或缩小范围')
    return
  endif
  if !export_list && key !=# "\<C-V>" && row.file.buf != bufnr() && index(['', 'hide'], &bufhidden) < 0
    g:VimrcWarn('切换文件会卸载原缓冲区，请使用 Ctrl-V 分屏')
    return
  endif
  if export_list
    var output: list<dict<any>> = []
    for item in panel.rows
      var start = item.col - 1
      var end = start + strlen(item.tag)
      add(output, {filename: item.file.name, lnum: item.lnum, col: item.col,
        end_lnum: item.lnum, end_col: end + 1, text: item.text,
        user_data: {vimrc_grep: true, line: item.text, matches: [[start, end]]}})
    endfor
    var spec = {items: output, title: 'TODO · ' .. panel.query, idx: line('.', panel.id),
      context: {vimrc: 'todos', root: panel.root, query: panel.query, limited: panel.limited}}
    Dismiss()
    g:VimrcPublishResults(key ==# "\<C-L>", spec)
    return
  endif
  Dismiss()
  try
    var file = row.file
    if key ==# "\<C-V>"
      if file.buf > 0
        # :sbuffer honors switchbuf=usetab even with :vertical.
        vertical split
        execute 'hide buffer ' .. file.buf
      else
        execute 'vertical split ' .. fnameescape(file.name)
      endif
    elseif file.buf == bufnr()
      normal! m'
    elseif file.buf > 0
      execute 'hide buffer ' .. file.buf
    else
      execute 'hide edit ' .. fnameescape(file.name)
    endif
    if expand('%:p') !=# file.name || getline(row.lnum) !=# row.text || !g:VimrcLocalProjectSource()
      g:VimrcWarn('目标已变化，已取消定位')
      return
    endif
    cursor(row.lnum, row.col)
    normal! zvzz
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Key(id: number, key: string): bool
  if key ==# "\<Esc>" || key ==# "\<C-C>"
    Dismiss()
  elseif key ==# "\<C-R>"
    g:VimrcTodos(panel.query, panel.only_loaded)
  elseif index(["\<CR>", "\<kEnter>", "\<C-V>", "\<C-Q>", "\<C-L>"], key) >= 0
    Use(key)
  elseif index(["\<Home>", "\<End>", "\<PageUp>", "\<PageDown>"], key) >= 0
    var step = max([1, panel.list_height - 1])
    var next = key ==# "\<Home>" ? 1 : key ==# "\<End>" ? len(panel.rows)
      : line('.', id) + (key ==# "\<PageUp>" ? -step : step)
    win_execute(id, 'call cursor(' .. max([1, min([next, len(panel.rows)])]) .. ', 1)')
    Preview()
  elseif index(["\<Up>", "\<C-P>", "\<S-Tab>", "\<Down>", "\<C-N>", "\<Tab>"], key) >= 0
    popup_filter_menu(id, index(["\<Up>", "\<C-P>", "\<S-Tab>"], key) >= 0 ? "\<Up>" : "\<Down>")
    Preview()
  else
    if key ==# "\<C-U>"
      panel.query = ''
    elseif key ==# "\<BS>" || key ==# "\<C-H>" || key ==# "\<Del>"
      panel.query = strcharpart(panel.query, 0, max([0, strchars(panel.query) - 1]))
    elseif key =~# '^[[:print:]]$' && strchars(panel.query) < 256
      panel.query ..= key
    else
      return true
    endif
    Render()
  endif
  return true
enddef

def g:VimrcTodos(query: string = '', only_loaded: bool = false): bool
  Dismiss()
  if !g:VimrcLocalProjectSource() || !has('popupwin')
    g:VimrcWarn('请在支持弹窗的 Vim 中打开本地项目文件')
    return false
  endif
  var root = g:VimrcProjectRoot('', true)
  var busy = !only_loaded && HasRoot(root) && executable('rg') && has('job') && has('channel')
  panel = {root: root, prefix: substitute(root, '/\+$', '', '') .. '/', source: Source(),
    only_loaded: only_loaded, busy: busy, status: busy ? '搜索中' : '已加载',
    job: v:null, timer: -1, bytes: 0, begin: -1, closed: false, exited: false, limited: false,
    live: {}, all: [], disk: [], rows: [], query: substitute(strcharpart(query, 0, 256), '[[:cntrl:]]', ' ', 'g')}
  Loaded()
  extend(panel, g:VimrcSourceWindows('vimrc_todos', 12, &lines >= 18 ? 6 : 0,
    ' Enter 跳转  ^V 分屏  ^Q/^L 导出  ^R 刷新  Esc 关闭 ', Key, Close))
  Render()
  if busy && len(panel.all) < LIMIT
    Scan(panel)
  elseif busy
    Complete(panel, '达到上限')
  endif
  return true
enddef

command! -nargs=* -bang VimrcTodos call g:VimrcTodos(<q-args>, <bang>0 ? true : false)

def g:VimrcConfigureTodos()
  Dismiss()
  augroup vimrc_todos
    autocmd!
    autocmd VimLeavePre,VimResized * call Dismiss()
    autocmd User SimpleRemoteWorkspaceChanged,SimpleRemoteDisconnected call Dismiss()
  augroup END
enddef

g:VimrcConfigureTodos()
