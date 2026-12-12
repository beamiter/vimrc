vim9script

# Only resolve the identity of the blob. The diff reader owns the size
# check and the content request, both pinned to this exact object ID.
var active: dict<any> = {}
const CACHED = ['diff', '--cached', '--raw', '--no-abbrev', '--no-color', '--no-ext-diff',
  '--no-textconv', '--ignore-submodules=all', '--ita-invisible-in-index']

def g:VimrcStopRestoreGit()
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
  if s.Cancel != null_function
    s.Cancel()
  endif
enddef

def Finish(s: dict<any>, result: dict<any>)
  if s is active
    s.Cancel = null_function
    g:VimrcStopRestoreGit()
    s.Done(result)
  endif
enddef

def ValidPath(path: string): bool
  if empty(path) || strlen(path) >= 4096 || path =~# '[[:cntrl:]]'
      || path =~# '\%(^\|/\)\%(\.\.\?\|\.git\|\)\%(/\|$\)'
    return false
  endif
  var chars = str2list(path, true)
  return list2str(chars, true) ==# path && max(chars) <= 0x10ffff
    && indexof(chars, (_, c) => c >= 0xd800 && c <= 0xdfff) < 0
enddef

# quotePath=false still C-quotes tabs, line breaks, quotes and backslashes.
# Only the last two escapes can occur in an allowed path. Keep a leading
# combining character intact by using byte offsets instead of splitting it.
def Name(raw: string): string
  if raw[0] !=# '"'
    return raw
  endif
  if substitute(raw, '\\["\\]', '', 'g') =~# '\\'
    return ''
  endif
  return json_decode(raw)
enddef

def Hash(text: string): bool
  return text =~# '^[0-9a-f]\{40}\%([0-9a-f]\{24}\)\?$' && text !~# '^0\+$'
enddef

def Object(path: string, mode: string, oid: string): dict<any>
  if !ValidPath(path) || !Hash(oid)
    throw '无效的 Git 路径或对象编号'
  elseif mode !~# '^100\%(644\|755\)$'
    throw '只能从 Git 普通文件恢复正文'
  endif
  return {path: path, mode: mode, oid: oid}
enddef

def Parse(s: dict<any>, data: string): dict<any>
  var found: dict<any> = {}
  var start = 0
  while start < strlen(data)
    var stop = stridx(data, "\n", start)
    if stop < 0 || stop - start > 32768
      throw 'Git 文件信息不完整或记录过长'
    endif
    var line = strpart(data, start, stop - start)
    start = stop + 1
    var tab = stridx(line, "\t")
    if tab < 0
      throw '无法识别 Git 文件信息'
    endif
    var fields = split(strpart(line, 0, tab), ' ', true)
    var name = strpart(line, tab + 1)
    if s.phase ==# 'rename'
      var next = stridx(name, "\t")
      if next < 0 || len(fields) != 5 || fields[0][0] !=# ':' || fields[4] !~# '^R\d\+$'
        throw '无法识别 Git 重命名记录'
      endif
      if Name(strpart(name, next + 1)) !=# s.path
        continue
      endif
      if !empty(found) || fields[1] !~# '^100\%(644\|755\)$'
          || !Hash(fields[3]) || strlen(fields[2]) != strlen(fields[3])
        throw '无效的 Git 重命名记录'
      endif
      found = Object(Name(strpart(name, 0, next)), strpart(fields[0], 1), fields[2])
    elseif Name(name) !=# s.path || !empty(found)
      throw 'Git 文件路径不匹配'
    elseif s.phase ==# 'head' && len(fields) == 3 && fields[1] ==# 'blob'
      found = Object(s.path, fields[0], fields[2])
    elseif s.phase ==# 'index' && len(fields) == 5 && fields[4] ==# 'U'
      throw '暂存区存在未解决的冲突'
    elseif s.phase ==# 'index' && len(fields) == 5 && fields[4] ==# 'A'
        && fields[0] ==# ':000000' && fields[2] ==# repeat('0', s.width) && strlen(fields[3]) == s.width
      found = Object(s.path, fields[1], fields[3])
    else
      throw '未找到可恢复的 Git 普通文件'
    endif
  endwhile
  if empty(found)
    throw (s.phase ==# 'index' ? '暂存区' : 'HEAD') .. ' 中没有此文件'
  endif
  return found
enddef

def Receive(s: dict<any>, text: string)
  if s isnot active
    return
  endif
  s.bytes += strlen(text)
  if s.bytes > (s.phase ==# 'rename' ? 4 * 1024 * 1024 : 32768)
    Finish(s, {error: 'Git 文件信息过大'})
    return
  endif
  add(s.chunks, text)
enddef

# The exit status and last output bytes may arrive in either order.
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
  if s.exit != 0
    Finish(s, {error: s.phase ==# 'head' ? '无法读取 HEAD，请检查当前分支是否已有提交' : '读取暂存区失败'})
    return
  endif
  var data = join(s.chunks, '')
  if s.phase ==# 'empty'
    var oid = strpart(data, 0, strlen(data) - 1)
    if !Hash(oid) || data !=# oid .. "\n"
      Finish(s, {error: '无法确定 Git 空树对象'})
      return
    endif
    s.width = strlen(oid)
    Start(s, 'index', CACHED + ['--no-renames', oid, '--', s.path])
    return
  elseif s.phase ==# 'head' && empty(data)
    # A pathspec restricted to the new name would hide the rename source.
    # The raw record carries the old mode and full blob ID in the same read.
    Start(s, 'rename', CACHED + ['--find-renames', '--diff-filter=R', 'HEAD', '--'])
    return
  endif
  var result: dict<any>
  try
    result = Parse(s, data)
  catch
    result = {error: v:exception}
  endtry
  Finish(s, result)
enddef

# Environment variables, workspace state and symlinks may change while
# the first query runs. Recheck them before spawning the second command.
def Invalid(root: string, rel: string): string
  var path = root .. '/' .. rel
  if !empty(get(g:, 'simpleremote_workspace', {})) || !empty(get(g:, 'vimrc_remote_workspace', {}))
      || !empty(get(b:, 'vimrc_remote', {})) || (exists('*g:SimpleRemoteIsVirtual') && g:SimpleRemoteIsVirtual())
      || root !~# '^/.' || root =~# '/$\|[[:cntrl:]]' || !isdirectory(root) || resolve(root) !=# root
      || index(['file', 'dir'], getftype(root .. '/.git')) < 0
    return '需要本地 Git 仓库'
  elseif !ValidPath(rel) || resolve(path) !=# path
      || index(['file', ''], getftype(path)) < 0 || g:VimrcGitRoot(fnamemodify(path, ':h')) !=# root
    return '请选择仓库内的普通文件路径'
  elseif !empty($GIT_DIR) || !empty($GIT_INDEX_FILE) || !empty($GIT_WORK_TREE) || !empty($GIT_COMMON_DIR)
      || !empty($GIT_OBJECT_DIRECTORY) || !empty($GIT_ALTERNATE_OBJECT_DIRECTORIES)
    return 'Git 环境变量覆盖了仓库路径'
  elseif !executable('git') || !has('job') || !has('channel')
    return '读取 Git 版本需要 git、+job 和 +channel'
  endif
  return ''
enddef

def Start(s: dict<any>, phase: string, args: list<string>)
  var error = Invalid(s.root, s.path)
  if !empty(error)
    Finish(s, {error: error})
    return
  endif
  s.phase = phase
  s.bytes = 0
  s.chunks = []
  s.closed = false
  s.exit = v:null
  var argv = ['git', '--no-optional-locks', '--no-replace-objects', '--literal-pathspecs',
    '--git-dir=' .. s.root .. '/.git', '--work-tree=' .. s.root,
    '-c', 'core.fsmonitor=false', '-c', 'core.quotePath=false'] + args
  try
    s.job = job_start(argv, {
      cwd: s.root, in_io: 'null', err_io: 'null', out_mode: 'raw',
      env: {GIT_TERMINAL_PROMPT: '0', GIT_NO_LAZY_FETCH: '1', GIT_ALLOW_PROTOCOL: ''},
      out_cb: (_, text) => Receive(s, text),
      close_cb: (_) => Complete(s),
      exit_cb: (_, code) => Complete(s, code),
    })
  catch
    Finish(s, {error: '无法启动 Git'})
    return
  endtry
  if job_status(s.job) ==# 'fail'
    Finish(s, {error: '无法启动 Git'})
  endif
enddef

def g:VimrcRestoreGit(root: string, path: string, kind: string, Done: func, Cancel: func = null_function)
  g:VimrcStopRestoreGit()
  var rel = strpart(path, strlen(root) + 1)
  if index(['head', 'index'], kind) < 0
    Done({error: '请选择 head 或 index'})
  elseif stridx(path, root .. '/') != 0
    Done({error: '请选择仓库内的普通文件路径'})
  elseif !has('timers')
    Done({error: '读取 Git 版本需要 +timers'})
  else
    var s: dict<any> = {root: root, path: rel, Done: Done, Cancel: Cancel, timer: -1, job: v:null}
    active = s
    var timeout: any = get(g:, 'vimrc_git_diff_timeout', 5000)
    s.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 5000,
      (_) => Finish(s, {error: '读取 Git 版本超时'}))
    if kind ==# 'index'
      # Comparing the index to the empty tree reports only real stage-zero
      # files, including empty files, and excludes intent-to-add placeholders.
      # No -w: compute the repository's hash without writing an object.
      Start(s, 'empty', ['hash-object', '-t', 'tree', '--stdin'])
    else
      Start(s, 'head', ['ls-tree', '--full-tree', '--no-abbrev', 'HEAD', '--', rel])
    endif
  endif
enddef

def g:VimrcConfigureRestoreGit()
  g:VimrcStopRestoreGit()
  augroup vimrc_restore_git
    autocmd!
    autocmd BufLeave,WinLeave,FocusLost,VimLeavePre * call g:VimrcStopRestoreGit()
    autocmd User SimpleRemoteConnected,SimpleRemoteWorkspaceChanged call g:VimrcStopRestoreGit()
  augroup END
enddef

g:VimrcConfigureRestoreGit()
