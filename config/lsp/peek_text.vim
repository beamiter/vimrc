vim9script

# Literal fallback for Peek. Keep the stream private: the user may still be
# looking through the results of a previous :VimrcGrep or compiler run.
const LIMIT = 512
const EXCLUDE = ['.git', '.hg', '.svn', 'node_modules', 'target']
const FILE_BYTES = 5 * 1024 * 1024
const RECORD_BYTES = 1024 * 1024
const OUTPUT_BYTES = 8 * RECORD_BYTES
var active: dict<any> = {}

def g:VimrcPeekTextCancel()
  if empty(active)
    return
  endif
  var s = active
  # job_status() can run callbacks. Retire the owner before polling the job.
  active = {}
  s.queue = []
  s.pending = ''
  for timer in [s.timer, s.step]
    if timer >= 0
      timer_stop(timer)
    endif
  endfor
  if type(s.job) == v:t_job && job_status(s.job) ==# 'run'
    job_stop(s.job, 'kill')
  endif
enddef

def Finish(s: dict<any>, error: string = '', limit: string = '')
  if s isnot active
    return
  endif
  g:VimrcPeekTextCancel()
  var message = error
  for file in values(s.loaded)
    if !bufloaded(file.bufnr) || getbufvar(file.bufnr, 'changedtick', -1) != file.changedtick
        || getbufinfo(file.bufnr)[0].name !=# file.name
      message = '缓冲区已变化，请重新搜索'
      break
    endif
  endfor
  if !empty(message)
    s.rows = []
  elseif !empty(limit)
    message = limit
  elseif !s.disk
    message = '缺少 ripgrep 或作业支持，仅搜索已加载的项目文件'
  elseif empty(s.rows)
    message = '项目中没有匹配的文本'
  endif
  # Scan open files first to keep their matches even at the cap. Sorting
  # afterwards keeps occurrences in one file adjacent for grouped exports.
  var limited = len(s.rows) > LIMIT
  if limited
    remove(s.rows, -1)
  endif
  sort(s.rows, (a, b) => a.path !=# b.path ? (a.path <# b.path ? -1 : 1)
    : a.lnum != b.lnum ? a.lnum - b.lnum : a.character - b.character)
  s.Callback({rows: s.rows, limited: limited || !empty(limit), skipped: s.skipped, message: message})
enddef

def Add(s: dict<any>, path: string, lnum: number, line: string)
  if len(s.rows) > LIMIT
    return
  endif
  if lnum < 1 || lnum >= 100000 || strlen(line) >= 20000 || line =~# '[\r\n]'
    s.skipped += 1
    return
  endif
  var start = stridx(line, s.needle)
  if start < 0
    return
  endif
  var label = strpart(path, strlen(s.prefix))
  # A filtered replacement must be able to prove it is editing the same
  # occurrences, including in a clean buffer whose hits came from rg.
  if !has_key(s.versions, path)
    var info = get(s.loaded, path, {})
    s.versions[path] = {buf: get(info, 'bufnr', 0), tick: get(info, 'changedtick', -1),
      size: getfsize(path), mtime: getftime(path)}
  endif
  var digest = sha256(line)
  # Peek uses UTF-16 including combining characters. Keep the snippet small
  # even for a short identifier repeated hundreds of times on a long line.
  var part = line
  var length = strchars(line)
  while start >= 0 && len(s.rows) <= LIMIT
    var units = utf16idx(line, start, true)
    var first = 0
    if length > 120
      first = max([0, charidx(line, start, true) - 12])
      part = strcharpart(line, first, 116)
    endif
    var prefix = first > 0 ? '…' : ''
    var clean = trim(part)
    var text = prefix .. strtrans(clean) .. (length > 120 && first + 116 < length ? '…' : '')
    var row = {path: path, label: label, lnum: lnum, character: units,
      end_character: units + s.units, needle: s.needle, text: text, line_hash: digest}
    extend(row, s.versions[path])
    # Do not confuse repeated matches on a line. The view uses 1-based
    # bytes in the displayed snippet, independently of source UTF-16 units.
    var at = start - byteidxcomp(line, first) - stridx(part, clean)
    if at >= 0
      var pos = strlen(prefix .. strtrans(strpart(clean, 0, at)))
      if strpart(text, pos, strlen(s.needle)) ==# s.needle
        row.text_col = pos + 1
      endif
    endif
    add(s.rows, row)
    start = stridx(line, s.needle, start + strlen(s.needle))
  endwhile
enddef

def Allowed(path: string, prefix: string): bool
  if stridx(path, prefix) != 0 || strlen(path) >= 4096 || path =~# '[[:cntrl:]]\|/\.\.\?/'
    return false
  endif
  var dirs = split(strpart(path, strlen(prefix)), '/')[: -2]
  return indexof(dirs, (_, dir) => index(EXCLUDE, dir) >= 0) < 0 && resolve(path) ==# path
enddef

def Record(s: dict<any>, record: string)
  # ripgrep groups JSON events by file. A late NUL can mark the entire
  # file as binary, even if the first match looked like ordinary UTF-8.
  var event = json_decode(record)
  var data = event.data
  if event.type ==# 'begin'
    var path = get(data.path, 'text', '')
    s.begin = len(s.rows)
    s.path = ''
    if !has_key(s.shadow, path)
      if Allowed(path, s.prefix) && getftype(path) ==# 'file'
        s.path = path
      else
        s.skipped += 1
      endif
    endif
  elseif event.type ==# 'match' && !empty(s.path) && len(s.rows) <= LIMIT
    if !has_key(data.lines, 'text') || strlen(data.lines.text) > 20004 || get(data.path, 'text', '') !=# s.path
      s.skipped += 1
      return
    endif
    var text = substitute(data.lines.text, '\r\?\n$', '', '')
    if data.line_number == 1
      text = substitute(text, '^\%uFEFF', '', '')
    endif
    Add(s, s.path, data.line_number, text)
  elseif event.type ==# 'end'
    if type(get(data, 'binary_offset', v:null)) == v:t_number && len(s.rows) > s.begin
      remove(s.rows, s.begin, -1)
      s.skipped += 1
    endif
    s.path = ''
  endif
enddef

def Limit(s: dict<any>, message: string)
  # Only publish files whose end event has ruled out binary content.
  if !empty(s.path) && len(s.rows) > s.begin
    remove(s.rows, s.begin, -1)
  endif
  Finish(s, '', message)
enddef

def MaybeFinish(s: dict<any>)
  if s.closed && type(s.code) == v:t_number && empty(s.queue)
    Finish(s, empty(s.path) && (s.code == 0 || s.code == 1) ? '' : 'ripgrep 搜索失败')
  endif
enddef

# Vim can deliver a whole project in one channel callback. Yield between
# batches so that typing and cancellation don't wait for all the JSON.
def Drain(s: dict<any>)
  if s isnot active
    return
  endif
  var started = reltime()
  while s.head < len(s.queue)
    var record = s.queue[s.head]
    s.head += 1
    if strlen(record) > RECORD_BYTES
      Limit(s, '搜索结果行过长')
      return
    endif
    try
      Record(s, record)
    catch
      Finish(s, '无法解析 ripgrep 输出')
      return
    endtry
    if empty(s.path) && len(s.rows) > LIMIT
      Finish(s)
      return
    endif
    if reltimefloat(reltime(started)) >= 0.006
      s.step = timer_start(1, (_) => Drain(s))
      return
    endif
  endwhile
  s.queue = []
  s.head = 0
  s.step = -1
  MaybeFinish(s)
enddef

def Output(s: dict<any>, chunk: string)
  if s isnot active
    return
  endif
  s.bytes += strlen(chunk)
  if s.bytes > OUTPUT_BYTES
    Limit(s, '搜索输出过大，请缩小搜索范围')
    return
  endif
  # Don't rescan the same partial JSON line for every pipe chunk.
  if stridx(chunk, "\n") < 0
    s.pending ..= chunk
  else
    var records = split(chunk, "\n", true)
    records[0] = s.pending .. records[0]
    s.pending = remove(records, -1)
    extend(s.queue, records)
  endif
  if strlen(s.pending) > RECORD_BYTES
    Limit(s, '搜索结果行过长')
    return
  endif
  if s.step < 0 && !empty(s.queue)
    s.step = timer_start(1, (_) => Drain(s))
  endif
enddef

def Complete(s: dict<any>, status: any = v:null)
  if s isnot active
    return
  endif
  if type(status) == v:t_number
    s.code = status
  else
    s.closed = true
    if !empty(s.pending)
      Output(s, "\n")
    endif
  endif
  MaybeFinish(s)
enddef

def Disk(s: dict<any>)
  var argv = ['rg', '--no-config', '--json', '--hidden', '--fixed-strings', '--case-sensitive',
    '--encoding', 'none', '--max-filesize', string(s.maxfile - 1), '--max-count', string(LIMIT + 1)]
  for dir in EXCLUDE
    extend(argv, ['--glob', '!**/' .. dir .. '/**'])
  endfor
  extend(argv, ['--', s.needle, s.root])
  try
    s.job = job_start(argv, {cwd: s.root, in_io: 'null', err_io: 'null', out_mode: 'raw',
      out_cb: (_, text) => Output(s, text),
      exit_cb: (_, code) => Complete(s, code),
      close_cb: (_) => Complete(s)})
    if job_status(s.job) ==# 'fail'
      Finish(s, '无法启动 ripgrep')
    endif
  catch
    Finish(s, '无法启动 ripgrep')
  endtry
enddef

# Bound each slice of unsaved text so that Escape and new queries remain
# responsive. Shadow *all* disk rows from these files, even deleted matches.
def Memory(s: dict<any>)
  if s isnot active
    return
  endif
  if s.index == len(s.live)
    s.step = -1
    if s.disk
      Disk(s)
    else
      Finish(s)
    endif
    return
  endif
  var info = s.live[s.index]
  if !bufloaded(info.bufnr) || getbufvar(info.bufnr, 'changedtick', -1) != info.changedtick
    Finish(s, '缓冲区已变化，请重新搜索')
    return
  endif
  for line in getbufline(info.bufnr, s.next, s.next + 511)
    s.size += strlen(line) + 1
    if s.size >= s.maxfile || stridx(line, "\n") >= 0
      if len(s.rows) > s.begin
        remove(s.rows, s.begin, -1)
      endif
      s.next = info.linecount + 1
      s.skipped += 1
      break
    endif
    Add(s, info.name, s.next, line)
    s.next += 1
  endfor
  if s.next > info.linecount
    if len(s.rows) > LIMIT
      Finish(s)
      return
    endif
    s.begin = len(s.rows)
    s.index += 1
    s.next = 1
    s.size = 0
  endif
  s.step = timer_start(1, (_) => Memory(s))
enddef

def g:VimrcPeekTextRequest(needle: string, root: string, Callback: func)
  g:VimrcPeekTextCancel()
  if empty(needle) || needle =~# '[\r\n]' || strlen(needle) > 512
    throw '请输入不超过 512 字节的单行搜索词'
  endif
  if !g:VimrcLocalProjectSource() || root !~# '^/[^/]' || root =~# '[[:cntrl:]]\|/$'
      || !isdirectory(root) || resolve(root) !=# root
    throw '请在本地项目源码中搜索'
  endif
  var s: dict<any> = {root: root, prefix: root .. '/', needle: needle, Callback: Callback,
    units: utf16idx(needle, strlen(needle), true), disk: executable('rg') && has('job') && has('channel'),
    timer: -1, step: -1, job: v:null, pending: '', code: v:null, closed: false, maxfile: FILE_BYTES,
    bytes: 0, queue: [], head: 0, loaded: {}, versions: {}, rows: [], path: '', skipped: 0,
    shadow: {}, live: [], index: 0, next: 1, begin: 0, size: 0}
  var threshold: any = get(g:, 'vimrc_large_file_bytes', 0)
  if type(threshold) == v:t_number && threshold > 0
    s.maxfile = min([threshold, FILE_BYTES])
  endif
  for info in getbufinfo({bufloaded: 1})
    if stridx(info.name, s.prefix) != 0
      continue
    endif
    if !g:VimrcProjectBuffer(info.bufnr) || getbufvar(info.bufnr, '&buftype') !=# ''
        || index(['', 'utf-8'], getbufvar(info.bufnr, '&fileencoding')) < 0 || info.linecount >= 100000
        || !Allowed(info.name, s.prefix)
      s.shadow[info.name] = true
      s.skipped += 1
      continue
    endif
    s.loaded[info.name] = info
    if !s.disk || info.changed || empty(getftype(info.name))
      s.shadow[info.name] = true
      add(s.live, info)
    endif
  endfor
  active = s
  var timeout: any = get(g:, 'vimrc_peek_timeout', 8000)
  s.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 8000,
    (_) => Finish(s, '搜索超时，请缩小范围'))
  s.step = timer_start(1, (_) => Memory(s))
enddef

def g:VimrcConfigurePeekText()
  g:VimrcPeekTextCancel()
  augroup vimrc_peek_text
    autocmd!
    autocmd VimLeavePre * call g:VimrcPeekTextCancel()
  augroup END
enddef

g:VimrcConfigurePeekText()
