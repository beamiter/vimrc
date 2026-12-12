vim9script

# A single request pins HEAD, resolves any staged rename and walks the
# first-parent history. Both callbacks of each job must finish before the
# next job can reuse the request. Retire the request before killing a job.
var active: dict<any> = {}
const MAX_BYTES = 4 * 1024 * 1024
const MAX_RECORD = 32768
const DIFF = ['--no-ext-diff', '--no-textconv', '--no-color', '--find-renames', '--ignore-submodules=all']

def g:VimrcStopTimelineGit()
  var s = active
  active = {}
  if empty(s)
    return
  endif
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
    g:VimrcStopTimelineGit()
    s.Callback(empty(error) ? s.result : {rows: [], limited: false, error: error})
  endif
enddef

def ValidPath(path: string): bool
  if empty(path) || strlen(path) >= 4096 || path =~# '[[:cntrl:]]'
      || path =~# '\%(^\|/\)\%(\.\.\?\|\.git\|\)\%(/\|$\)'
    return false
  endif
  if strlen(path) != strchars(path) || strtrans(path) !=# path
    var chars = str2list(path, true)
    return list2str(chars, true) ==# path && max(chars) <= 0x10ffff
      && indexof(chars, (_, c) => c >= 0xd800 && c <= 0xdfff) < 0
  endif
  return true
enddef

# Vim string callbacks cannot preserve NUL delimiters. Git C-quotes
# tabs and newlines in line-oriented --raw records. With quotePath=false
# printable names need only the JSON-compatible quote and slash escapes.
def Name(raw: string): string
  var path = raw
  if raw[0] ==# '"'
    if substitute(raw, '\\["\\]', '', 'g') =~# '\\'
      return ''
    endif
    path = json_decode(raw)
  endif
  return ValidPath(path) ? path : ''
enddef

def Hash(text: string): bool
  return text =~# '^\x\{40}\%(\x\{24}\)\?$' && text !~# '^0\+$'
enddef

def BlobId(text: string, mode: string, size: number): string
  if strlen(text) != size || (mode ==# '000000' ? text !~# '^0\+$' : !Hash(text))
    throw 'invalid Git object'
  endif
  return mode ==# '000000' ? '' : text
enddef

def Record(s: dict<any>, line: string)
  if s.phase ==# 'head'
    if !empty(s.head) || !Hash(line)
      throw 'invalid HEAD'
    endif
    s.head = line
    return
  endif
  if s.phase ==# 'log'
    # Each commit consists of a header, author, subject and one raw diff.
    # An empty author or subject occupies its own line. Never interpret
    # free-form commit text as a record delimiter or a path.
    if s.separator
      if !empty(line)
        throw 'missing commit separator'
      endif
      s.separator = false
      return
    elseif len(s.meta) < 3
      add(s.meta, line)
      return
    endif
  endif
  var tab = stridx(line, "\t")
  var next = stridx(line, "\t", tab + 1)
  if tab < 0
    throw 'missing Git path'
  endif
  var path = Name(strpart(line, (next < 0 ? tab : next) + 1))
  var orig = next < 0 ? '' : Name(strpart(line, tab + 1, next - tab - 1))
  if s.phase ==# 'index'
    if strpart(line, 0, tab) !~# '^R\d\+$' || next < 0
      throw 'invalid staged rename'
    endif
    if path ==# s.path
      if empty(orig)
        throw 'invalid original path'
      endif
      s.staged = orig
    endif
    return
  endif

  var [sha, stamp] = split(s.meta[0], ' ', true)
  var [before, mode, old, new, tag] = split(strpart(line, 0, tab), ' ', true)
  var old_mode = strpart(before, 1)
  if !Hash(sha) || strlen(sha) != strlen(s.head) || stamp !~# '^\d\+$'
      || before !~# '^:\%(000000\|100644\|100755\)$' || mode !~# '^\%(000000\|100644\|100755\)$'
      || path !=# s.path || (next < 0 ? tag !~# '^[AMD]$' : tag !~# '^[RC]\d\+$' || empty(orig))
      || (old_mode ==# '000000') != (tag ==# 'A') || (mode ==# '000000') != (tag ==# 'D')
    throw 'invalid Git history record'
  endif
  var previous = BlobId(old, old_mode, strlen(sha))
  var oid = BlobId(new, mode, strlen(sha))
  if len(s.result.rows) == s.limit
    s.result.limited = true
  else
    add(s.result.rows, {sha: sha, time: str2nr(stamp), author: strtrans(s.meta[1]),
      subject: strtrans(s.meta[2]), status: tag[0], path: path, orig: orig,
      oid: oid, previous: previous, mode: mode, old_mode: old_mode})
  endif
  if !empty(orig)
    s.path = orig
  endif
  s.meta = []
  s.separator = true
enddef

def Output(s: dict<any>, text: string, stderr: bool = false)
  if s isnot active
    return
  endif
  s.bytes += strlen(text)
  if s.bytes > MAX_BYTES
    Finish(s, 'Git 历史输出过大')
    return
  elseif stderr
    s.stderr = strcharpart(s.stderr .. text, 0, 512)
    return
  endif
  var data = s.tail .. text
  var start = 0
  # Byte offsets preserve a leading combining character after a separator.
  while true
    var stop = stridx(data, "\n", start)
    if (stop < 0 ? strlen(data) : stop) - start > MAX_RECORD
      Finish(s, 'Git 历史记录过长')
      return
    elseif stop < 0
      s.tail = strpart(data, start)
      return
    endif
    try
      Record(s, strpart(data, start, stop - start))
    catch
      Finish(s, '无法解析 Git 历史，需为普通文件和可显示路径')
      return
    endtry
    start = stop + 1
  endwhile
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
  if !s.closed || type(s.exit) != v:t_number
    return
  endif
  if s.phase ==# 'head' && s.exit == 1
    Finish(s, '当前 Git 分支尚无提交')
  elseif s.exit != 0
    Finish(s, 'Git 历史查询失败 ' .. strtrans(trim(s.stderr)))
  elseif !empty(s.tail) || empty(s.head) || !empty(s.meta)
    Finish(s, 'Git 历史输出不完整')
  elseif s.phase ==# 'head'
    # Filtering by destination at this point would hide the rename source.
    Start(s, 'index', ['diff', '--cached', '--name-status', '--diff-filter=R'] + DIFF + [s.head, '--'])
  elseif s.phase ==# 'index'
    if !empty(s.staged)
      s.path = s.staged
    endif
    Start(s, 'log', ['log', '--follow', '--first-parent', '--root', '--raw', '--no-abbrev',
      '--no-decorate', '--no-notes', '--encoding=UTF-8', '--max-count=' .. (s.limit + 1),
      '--format=format:%H %at%n%an%n%s'] + DIFF + [s.head, '--', s.path])
  else
    Finish(s)
  endif
enddef

def Start(s: dict<any>, phase: string, args: list<string>)
  s.phase = phase
  s.closed = false
  s.exit = v:null
  s.stderr = ''
  var argv = ['git', '--no-optional-locks', '--no-replace-objects', '--literal-pathspecs',
    '--git-dir=' .. s.root .. '/.git', '--work-tree=' .. s.root, '-c', 'core.fsmonitor=false',
    '-c', 'core.quotePath=false', '-c', 'log.showSignature=false'] + args
  try
    s.job = job_start(argv, {
      cwd: s.root, in_io: 'null', out_mode: 'raw', err_mode: 'raw',
      env: {GIT_TERMINAL_PROMPT: '0', GIT_NO_LAZY_FETCH: '1', GIT_ALLOW_PROTOCOL: ''},
      out_cb: (_, text) => Output(s, text),
      err_cb: (_, text) => Output(s, text, true),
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

def g:VimrcTimelineGit(root: string, path: string, limit: number, Callback: func)
  g:VimrcStopTimelineGit()
  var rel = strpart(path, strlen(root) + 1)
  var s: dict<any> = {root: root, path: rel, limit: min([1000, limit]),
    Callback: Callback, job: v:null, timer: -1, head: '', staged: '', bytes: 0,
    tail: '', meta: [], separator: false, result: {rows: [], limited: false, error: ''}}
  active = s
  if limit < 1
    Finish(s, '时间线记录上限必须为正数')
    return
  elseif root !~# '^/.' || root =~# '/$\|[[:cntrl:]]' || !isdirectory(root) || resolve(root) !=# root
      || index(['dir', 'file'], getftype(root .. '/.git')) < 0
      || !empty(get(g:, 'simpleremote_workspace', {})) || !empty(get(g:, 'vimrc_remote_workspace', {}))
      || !empty(get(b:, 'vimrc_remote', {}))
    Finish(s, '请从本地 Git 仓库打开文件历史')
    return
  elseif stridx(path, root .. '/') != 0 || !ValidPath(rel) || resolve(path) !=# path
      || index(['file', ''], getftype(path)) < 0
      || (exists('*g:VimrcGitRoot') && g:VimrcGitRoot(fnamemodify(path, ':h')) !=# root)
    Finish(s, '请选择仓库内的普通文件路径')
    return
  elseif !empty($GIT_DIR) || !empty($GIT_INDEX_FILE) || !empty($GIT_WORK_TREE) || !empty($GIT_COMMON_DIR)
      || !empty($GIT_OBJECT_DIRECTORY) || !empty($GIT_ALTERNATE_OBJECT_DIRECTORIES)
    Finish(s, 'Git 环境变量覆盖了仓库路径')
    return
  elseif !executable('git') || !has('job') || !has('channel') || !has('timers')
    Finish(s, '查询 Git 历史需要 git、+job、+channel 和 +timers')
    return
  endif
  var timeout: any = get(g:, 'vimrc_timeline_timeout', 10000)
  s.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 10000,
    (_) => Finish(s, 'Git 历史查询超时'))
  Start(s, 'head', ['rev-parse', '--verify', '--quiet', 'HEAD'])
enddef

def g:VimrcConfigureTimelineGit()
  g:VimrcStopTimelineGit()
  augroup vimrc_timeline_git
    autocmd!
    autocmd VimLeavePre * call g:VimrcStopTimelineGit()
  augroup END
enddef

g:VimrcConfigureTimelineGit()
