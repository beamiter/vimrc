vim9script

# A Git review compares the selected pair only. HEAD and index snapshots
# come from the full object IDs in the status result, never from a pathspec,
# an editable buffer or the output of a diff/textconv driver.
const MAX_BYTES = 5 * 1024 * 1024
var active: dict<any> = {}

def Local(): bool
  return empty(get(g:, 'simpleremote_workspace', {}))
    && empty(get(g:, 'vimrc_remote_workspace', {}))
    && empty(get(b:, 'vimrc_remote', {}))
    && !(exists('*g:SimpleRemoteIsVirtual') && g:SimpleRemoteIsVirtual())
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), bufname(), b:changedtick, line('.'), col('.')]
enddef

def Repository(root: string): bool
  return Local() && root =~# '^/.' && root !~# '/$\|[[:cntrl:]]' && resolve(root) ==# root
    && index(['file', 'dir'], getftype(root .. '/.git')) >= 0
enddef

def ValidPath(path: string): bool
  return !empty(path) && path !~# '^/\|/$\|//\|[[:cntrl:]]'
    && path !~# '\%(^\|/\)\%(\.\.\?\|\.git\)\%(/\|$\)'
enddef

def Worktree(path: string, deleted: bool): dict<any>
  if resolve(path) !=# path || (getftype(path) ==# '') != deleted
    throw '工作区文件已变化或路径包含符号链接，请刷新'
  endif
  return deleted ? {text: [''], label: '已删除'} : g:VimrcDiffFile(path)
enddef

def Show(s: dict<any>): bool
  var absent = {text: [''], label: '已删除'}
  var left = get(s.blobs, s.left, s.conflict && !s.baseline ? absent : {text: [''], label: '无此文件'})
  var right = has_key(s, 'disk') ? s.disk : get(s.blobs, s.right, absent)
  if has_key(s, 'disk') && !empty(s.blobs) && Worktree(s.file, s.deleted) !=# right
    throw '对比期间工作区内容已变化，请刷新'
  endif
  return g:VimrcShowDiff(
    extend(copy(left), {side: s.before, name: s.from}),
    extend(copy(right), {side: s.after, name: s.path}))
enddef

def g:VimrcStopGitDiff()
  if empty(active)
    return
  endif
  var s = active
  active = {}
  timer_stop(s.timer)
  if type(s.job) == v:t_job && job_status(s.job) ==# 'run'
    job_stop(s.job, 'kill')
  endif
  delete(s.output)
  if s.End != null_function
    s.End()
  endif
enddef

def Fail(s: dict<any>, message: string)
  if active is s
    g:VimrcStopGitDiff()
    if Source() ==# s.source && Local()
      g:VimrcWarn(message)
    endif
  endif
enddef

def Launch(s: dict<any>)
  # Reject inherited repository overrides even when -C or cwd is set.
  if !empty($GIT_DIR) || !empty($GIT_INDEX_FILE) || !empty($GIT_WORK_TREE) || !empty($GIT_COMMON_DIR)
      || !empty($GIT_OBJECT_DIRECTORY) || !empty($GIT_ALTERNATE_OBJECT_DIRECTORIES)
    throw '请在没有 Git 仓库环境变量覆盖的会话中对比'
  endif
  var check = s.next < 0
  var argv = ['git', '--no-optional-locks', '--no-replace-objects', '--git-dir=' .. s.root .. '/.git',
    '--work-tree=' .. s.root, '-c', 'core.fsmonitor=false', 'cat-file']
  extend(argv, check ? ['--batch-check'] : ['blob', s.ids[s.next]])
  # A Vim raw-string callback cannot distinguish a NUL from a line break.
  # Vim creates the output file with mode 0600. It is unlinked on every exit.
  s.job = job_start(argv, {
    cwd: s.root, in_io: check ? 'pipe' : 'null', err_io: 'null', out_io: 'file', out_name: s.output,
    env: {GIT_TERMINAL_PROMPT: '0', GIT_NO_LAZY_FETCH: '1', GIT_ALLOW_PROTOCOL: ''},
    exit_cb: (_, code) => Complete(s, code),
  })
  if job_status(s.job) ==# 'fail'
    throw '无法启动 git cat-file'
  endif
  if check && active is s
    ch_sendraw(s.job, join(s.ids, "\n") .. "\n")
    ch_close_in(s.job)
  endif
enddef

def CheckSizes(s: dict<any>)
  var lines = readfile(s.output, '', 3)
  if len(lines) != len(s.ids)
    throw '无法核对 Git 对象大小，请刷新'
  endif
  for [i, id] in items(s.ids)
    if lines[i] !~# '^' .. id .. ' blob \d\+$'
      throw 'Git 文件对象不可用，请刷新'
    endif
    var size = str2nr(split(lines[i])[2])
    if size < 0 || size >= MAX_BYTES
      throw 'Git 文件过大，无法对比'
    endif
    add(s.sizes, size)
  endfor
enddef

def Complete(s: dict<any>, code: number)
  if s isnot active
    return
  endif
  s.job = v:null
  if Source() !=# s.source || !Local() || mode(1) !~# '^\%(n\|ce\|cv\)$'
    g:VimrcStopGitDiff()
    return
  endif
  try
    if code != 0
      throw '无法读取本地 Git 对象，请刷新'
    endif
    if s.next < 0
      CheckSizes(s)
    else
      if getfsize(s.output) != s.sizes[s.next]
        throw 'Git 对象内容不完整'
      endif
      s.blobs[s.ids[s.next]] = g:VimrcDiffFile(s.output)
    endif
    s.next += 1
    if s.next < len(s.ids)
      Launch(s)
      return
    endif
    g:VimrcStopGitDiff()
    s.Done(s.blobs)
  catch
    if active is s
      Fail(s, v:exception)
    elseif empty(active)
      g:VimrcWarn(v:exception)
    endif
  endtry
enddef

# Read at most the two sides of one visible comparison. File history and
# status share the same size check, cancellation and source-window guards.
def g:VimrcGitBlobs(root: string, ids: list<string>, Done: func, End: func = null_function): bool
  g:VimrcStopGitDiff()
  try
    if !Repository(root) || empty(ids) || len(ids) > 2
        || indexof(ids, (_, id) => id !~# '^\x\{40}\%(\x\{24}\)\?$') >= 0
      throw '无效的 Git 对象标识或仓库'
    endif
    var s = {source: Source(), root: root, ids: uniq(copy(ids)), Done: Done, End: End,
      sizes: [], blobs: {}, next: -1, job: v:null, output: tempname()}
    var timeout = get(g:, 'vimrc_git_diff_timeout', 5000)
    s.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 5000,
      (_) => Fail(s, '读取 Git 对象超时'))
    active = s
    Launch(s)
    return true
  catch
    var reason = v:exception
    g:VimrcStopGitDiff()
    g:VimrcWarn(reason)
    return false
  endtry
enddef

def Compare(s: dict<any>, blobs: dict<any>)
  s.blobs = blobs
  Show(s)
enddef

def g:VimrcGitDiff(root: string, row: dict<any>, pair: string = 'sides'): bool
  g:VimrcStopGitDiff()
  try
    if !Repository(root)
        || !ValidPath(row.path) || (!empty(row.orig) && !ValidPath(row.orig))
      throw 'Git 对比需要本地仓库内的普通文件'
    endif
    if index(['staged', 'working', 'untracked', 'conflict'], row.layer) < 0
      throw '不支持的 Git 对比类型'
    endif
    if pair !=# 'sides' && (row.layer !=# 'conflict' || index(['ours', 'theirs'], pair) < 0
        || !has_key(row, 'base'))
      throw '所选记录不支持共同基线对比'
    endif
    var staged = row.layer ==# 'staged'
    var s = {path: row.path, file: root .. '/' .. row.path,
      from: empty(row.orig) ? row.path : row.orig, conflict: row.layer ==# 'conflict',
      deleted: row.status ==# 'D', baseline: pair !=# 'sides',
      blobs: {}}
    if s.conflict
      if !has_key(row, 'ours') || !has_key(row, 'theirs')
        throw '冲突记录缺少阶段信息'
      endif
      s.left = s.baseline ? row.base : row.ours
      s.right = pair ==# 'ours' ? row.ours : row.theirs
      if empty(s.left) && empty(s.right)
        throw '冲突双方都没有可对比的文件'
      endif
      s.before = s.baseline ? '阶段 1 · base' : '阶段 2 · ours'
      s.after = pair ==# 'ours' ? '阶段 2 · ours' : '阶段 3 · theirs'
    else
      s.left = staged ? row.head : row.index
      s.right = staged ? row.index : ''
      s.before = staged ? 'HEAD' : '暂存区'
      s.after = staged ? '暂存区' : '磁盘'
      if (s.left ==# '') != (row.status ==# 'A' || row.layer ==# 'untracked')
          || (staged && (s.right ==# '') != s.deleted)
        throw 'Git 对象信息与变更类型不符，请刷新'
      endif
    endif
    if get(row, 'old_mode', '') =~# '^100\%(644\|755\)$'
        && get(row, 'new_mode', '') =~# '^100\%(644\|755\)$' && row.old_mode !=# row.new_mode
      s.before ..= ' ' .. row.old_mode
      s.after ..= ' ' .. row.new_mode
    endif
    if !staged && !s.conflict
      s.disk = Worktree(s.file, s.deleted)
    endif
    var ids = filter([s.left, s.right], (_, oid) => !empty(oid))
    if empty(ids)
      return Show(s)
    endif
    return g:VimrcGitBlobs(root, ids, function(Compare, [s]))
  catch
    g:VimrcStopGitDiff()
    g:VimrcWarn(v:exception)
    return false
  endtry
enddef

def g:VimrcConfigureGitDiff()
  g:VimrcStopGitDiff()
  augroup vimrc_git_diff
    autocmd!
    autocmd BufLeave,WinLeave,FocusLost,VimLeavePre * call g:VimrcStopGitDiff()
    autocmd User SimpleRemoteConnected,SimpleRemoteWorkspaceChanged call g:VimrcStopGitDiff()
  augroup END
enddef

g:VimrcConfigureGitDiff()
