vim9script

# A scan owns only its channel and timeout. The UI can disappear while Git
# is writing, so even exit/close callbacks must check the scan's identity.
var active: dict<any> = {}
const MAX_ROWS = 1000
const MAX_BYTES = 4 * 1024 * 1024
const MAX_RECORD = 32768

def g:VimrcStopGitScan()
  if empty(active)
    return
  endif
  var s = active
  active = {}
  if s.timer >= 0
    timer_stop(s.timer)
  endif
  if type(s.job) == v:t_job && job_status(s.job) ==# 'run'
    job_stop(s.job, 'kill')
  endif
  s.job = v:null
enddef

def Finish(s: dict<any>, error: string = '')
  if s is active
    g:VimrcStopGitScan()
    s.Callback(empty(error) ? s.result : {error: error})
  endif
enddef

# In line-oriented porcelain v2, names containing quotes, backslashes or
# control bytes are C-quoted. With core.quotePath=false, only \" and \\
# are legal escapes for the printable paths we accept. Check this before
# json_decode(), which would silently drop a backslash in a Git octal escape.
def Path(raw: string): string
  var path = raw
  if raw =~# '^"'
    if substitute(raw, '\\["\\]', '', 'g') =~# '\\'
      return ''
    endif
    path = json_decode(raw)
  endif
  if empty(path) || strlen(path) >= 4096 || path =~# '[[:cntrl:]]'
      || path =~# '\%(^\|/\)\%(\.\.\?\|\.git\|\)\%(/\|$\)'
    return ''
  endif
  if strlen(path) != strchars(path) || strtrans(path) !=# path
    var chars = str2list(path, true)
    if list2str(chars, true) !=# path || max(chars) > 0x10ffff
        || indexof(chars, (_, c) => c >= 0xd800 && c <= 0xdfff) >= 0
      return ''
    endif
  endif
  return path
enddef

def Oid(hex: string): string
  if hex !~# '^\x\{40}\%(\x\{24}\)\?$'
    throw 'invalid Git object id'
  endif
  return hex =~# '^0\+$' ? '' : hex
enddef

def Record(s: dict<any>, line: string)
  var result = s.result
  if line =~# '^# '
    if line =~# '^# branch\.head '
      result.branch = strtrans(strpart(line, 14))
    endif
    return
  endif
  var fields = split(line, ' ', true)
  var tag = fields[0]
  var start = get({'?': 1, '1': 8, '2': 9, u: 10}, tag, -1)
  if start < 0 || len(fields) <= start
    throw 'invalid Git record'
  endif
  # The fixed fields use a single space; leading/trailing spaces in names
  # are significant. Only a rename/copy has a literal tab separator.
  var names = split(join(fields[start :], ' '), "\t", true)
  var path = Path(names[0])
  var orig = tag ==# '2' ? Path(names[1]) : ''
  if empty(path) || (tag ==# '2' && empty(orig)) || len(names) != (tag ==# '2' ? 2 : 1)
    result.skipped += 1
    return
  endif
  if tag ==# '?'
    if getftype(s.root .. '/' .. path) !=# 'file'
      result.skipped += 1
    else
      add(result.rows, {path: path, layer: 'untracked', status: '?', head: '', index: '', orig: ''})
    endif
    return
  endif
  # Skip symlinks, submodules and type transitions involving either.
  if fields[2] !=# 'N...' || indexof(fields[3 : tag ==# 'u' ? 6 : 5],
      (_, mode) => mode !~# '^\%(000000\|100644\|100755\)$') >= 0
    result.skipped += 1
    return
  endif
  var xy = fields[1]
  if xy !~# '^[.MADTCRU]\{2}$'
    throw 'invalid Git status'
  endif
  if tag ==# 'u'
    # Unmerged entries have independent base, ours and theirs objects. A
    # deleted side is represented by an all-zero object name.
    add(result.rows, {path: path, layer: 'conflict', status: xy, head: '', index: '', orig: '',
      base: Oid(fields[7]), ours: Oid(fields[8]), theirs: Oid(fields[9])})
    return
  endif
  var head = Oid(fields[6])
  var index = Oid(fields[7])
  for [pos, layer] in items(['staged', 'working'])
    var status = xy[pos]
    if status !=# '.'
      var row = {path: path, layer: layer, status: status, head: head, index: index,
        orig: status =~# '[RC]' ? orig : ''}
      var old = fields[3 + pos]
      var new = fields[4 + pos]
      if old !=# new && old !=# '000000' && new !=# '000000'
        row.old_mode = old
        row.new_mode = new
      endif
      add(result.rows, row)
    endif
  endfor
enddef

def Output(s: dict<any>, text: string)
  if s isnot active
    return
  endif
  s.bytes += strlen(text)
  if s.bytes > MAX_BYTES
    s.result.limited = true
    Finish(s)
    return
  endif
  var lines = split(s.tail .. text, "\n", true)
  s.tail = remove(lines, -1)
  if strlen(s.tail) > MAX_RECORD || indexof(lines, (_, line) => strlen(line) > MAX_RECORD) >= 0
    Finish(s, 'Git 状态记录过长')
    return
  endif
  for line in lines
    try
      Record(s, line)
    catch
      Finish(s, '无法解析 Git 状态')
      return
    endtry
    if len(s.result.rows) > MAX_ROWS
      remove(s.result.rows, MAX_ROWS, -1)
      s.result.limited = true
      Finish(s)
      return
    endif
  endfor
enddef

def Complete(s: dict<any>, code: any = v:null)
  if s isnot active
    return
  endif
  if type(code) == v:t_number
    s.exit = code
  else
    s.closed = true
  endif
  # Depending on scheduling, the process can exit before the pipe drains.
  if s.closed && type(s.exit) == v:t_number
    if s.exit != 0
      Finish(s, 'Git 状态查询失败 ' .. strtrans(trim(s.stderr)))
    elseif !empty(s.tail) || empty(s.result.branch)
      Finish(s, 'Git 状态输出不完整')
    else
      Finish(s)
    endif
  endif
enddef

def g:VimrcGitScan(root: string, Callback: func)
  g:VimrcStopGitScan()
  if root !~# '^/' || root =~# '/$' || !isdirectory(root) || resolve(root) !=# root
      || index(['dir', 'file'], getftype(root .. '/.git')) < 0
      || !empty(get(g:, 'simpleremote_workspace', {}))
      || !empty(get(g:, 'vimrc_remote_workspace', {}))
    Callback({error: '请从本地 Git 仓库打开审阅'})
    return
  elseif !empty($GIT_DIR) || !empty($GIT_INDEX_FILE) || !empty($GIT_WORK_TREE) || !empty($GIT_COMMON_DIR)
    Callback({error: 'Git 环境变量覆盖了仓库路径'})
    return
  elseif !executable('git') || !has('job') || !has('channel') || !has('timers')
    Callback({error: '查询 Git 状态需要 git、+job、+channel 和 +timers'})
    return
  endif
  var s: dict<any> = {root: root, Callback: Callback, job: v:null, timer: -1,
    bytes: 0, tail: '', stderr: '', closed: false, exit: v:null,
    result: {rows: [], limited: false, skipped: 0, branch: ''}}
  active = s
  var argv = ['git', '--no-optional-locks', '--no-replace-objects', '--git-dir=' .. root .. '/.git', '--work-tree=' .. root,
    '-c', 'core.fsmonitor=false', '-c', 'core.quotePath=false', 'status', '--porcelain=v2',
    '--branch', '--no-ahead-behind', '--find-renames', '--ignore-submodules=all', '--untracked-files=all']
  var timeout: any = get(g:, 'vimrc_git_scan_timeout', 10000)
  s.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 10000,
    (_) => Finish(s, 'Git 状态查询超时'))
  try
    s.job = job_start(argv, {
      cwd: root, in_io: 'null', out_mode: 'raw', err_mode: 'raw',
      env: {GIT_TERMINAL_PROMPT: '0', GIT_NO_LAZY_FETCH: '1', GIT_ALLOW_PROTOCOL: ''},
      out_cb: (_, text) => Output(s, text),
      err_cb: (_, text) => {
        s.stderr = strcharpart(s.stderr .. text, 0, 512)
      },
      close_cb: (_) => Complete(s),
      exit_cb: (_, code) => Complete(s, code),
    })
  catch
    Finish(s, '无法启动 Git')
    return
  endtry
  if job_status(s.job) ==# 'fail'
    Finish(s, '无法启动 Git')
  endif
enddef

def g:VimrcConfigureGitScan()
  g:VimrcStopGitScan()
  augroup vimrc_git_status
    autocmd!
    autocmd VimLeavePre * call g:VimrcStopGitScan()
  augroup END
enddef

g:VimrcConfigureGitScan()
