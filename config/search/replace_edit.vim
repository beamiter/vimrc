vim9script

# A preview never grants permission to write a file. Commit to existing local
# buffers, or load the selected files into hidden buffers for review and :wall.
var last: dict<any> = {}
var busy = false
const DOCUMENT_NAMES = {format: '格式化', imports: '整理导入', fix: '快速修复', restore: '恢复正文', merge: '合并冲突'}

def CheckDisk(root: string, file: dict<any>)
  var path = file.path
  if stridx(path, root ==# '/' ? '/' : root .. '/') != 0
      || path =~# '[\r\n]' || resolve(path) !=# path || getftype(path) !=# 'file'
      || filewritable(path) != 1 || !filereadable(path)
    throw '只能编辑项目内可读写的普通文件，路径不能经过符号链接 ' .. path
  endif
  if getftime(path) != file.mtime || getfsize(path) != file.size
    throw '磁盘文件已变化，请重新预览 ' .. path
  endif
enddef

def ValidOrigin(item: dict<any>): bool
  return type(get(item, 'path', 0)) == v:t_string && !empty(item.path)
    && type(get(item, 'buf', '')) == v:t_number && item.buf >= 0
    && type(get(item, 'tick', '')) == v:t_number && (item.buf == 0 ? item.tick == -1 : item.tick >= 0)
    && type(get(item, 'mtime', '')) == v:t_number && type(get(item, 'size', '')) == v:t_number
enddef

def Group(rows: list<dict<any>>): list<dict<any>>
  var files: dict<any> = {}
  for row in rows
    if !ValidOrigin(row)
        || type(get(row, 'lnum', '')) != v:t_number || row.lnum < 1
        || type(get(row, 'before', 0)) != v:t_string || type(get(row, 'after', 0)) != v:t_string
        || row.before ==# row.after || row.before =~# '[\r\n]' || row.after =~# '[\r\n]'
      throw '替换预览中有无效的行'
    endif
    if !has_key(files, row.path)
      files[row.path] = {
        path: row.path, buf: row.buf, tick: row.tick, mtime: row.mtime, size: row.size, lines: {},
      }
    endif
    var file = files[row.path]
    if has_key(row, 'disk_hash')
      if type(row.disk_hash) != v:t_string || row.disk_hash !~# '^[0-9a-f]\{64}$'
          || get(file, 'disk_hash', row.disk_hash) !=# row.disk_hash
        throw '替换预览中有冲突的磁盘版本 ' .. row.path
      endif
      file.disk_hash = row.disk_hash
    endif
    if file.buf != row.buf || file.tick != row.tick || file.mtime != row.mtime || file.size != row.size
        || has_key(file.lines, string(row.lnum))
      throw '替换预览中有重复行或冲突的版本 ' .. row.path
    endif
    # Keep only detached text, not mutable selection or presentation state.
    file.lines[string(row.lnum)] = {lnum: row.lnum, before: row.before, after: row.after}
  endfor
  return values(files)
enddef

# Keep unchanged islands between independently selected blocks in place,
# including their marks, folds and text properties. Apply from bottom to
# top in the original coordinates and undo those operations in reverse.
def HunkEdits(old: list<string>, new: list<string>, hunks: list<dict<number>>): list<dict<any>>
  if empty(hunks) || len(hunks) > 2000
      || g:VimrcHunkText(old, new, hunks, repeat([true], len(hunks))) !=# new
    throw '差异块与确认内容不一致'
  endif
  var steps: list<dict<any>> = []
  for h in reverse(copy(hunks))
    var same = min([h.removed, h.added])
    if h.removed != h.added
      var insert = h.added > h.removed
      var extra = insert ? new[h.new + same : h.new + h.added - 1]
        : old[h.old + same : h.old + h.removed - 1]
      add(steps, {lnum: h.old + same + 1, insert: insert, text: extra})
    endif
    if same > 0
      add(steps, {lnum: h.old + 1, before: old[h.old : h.old + same - 1],
        after: new[h.new : h.new + same - 1]})
    endif
  endfor
  return steps
enddef

# Retain only the changed lines and two digests once the preview goes away.
# The common suffix moves with a single insertion/deletion, preserving marks
# and text properties there. All other edits precede that splice.
def PlannedFile(plan: dict<any>): dict<any>
  if !ValidOrigin(plan) || type(get(plan, 'count', '')) != v:t_number || plan.count < 1
      || type(get(plan, 'disk_hash', 0)) != v:t_string || plan.disk_hash !~# '^[0-9a-f]\{64}$'
      || type(get(plan, 'before', 0)) != v:t_list || type(get(plan, 'after', 0)) != v:t_list
      || empty(plan.before) || empty(plan.after) || plan.before ==# plan.after
      || match(plan.before, '[\r\n]') >= 0 || match(plan.after, '[\r\n]') >= 0
    throw '无效的文本编辑预览'
  endif
  var old: list<string> = plan.before
  var new: list<string> = plan.after
  var file = {path: plan.path, buf: plan.buf, tick: plan.tick, mtime: plan.mtime,
    size: plan.size, disk_hash: plan.disk_hash, count: plan.count, lines: {},
    before_hash: sha256(join(old, "\n")), after_hash: sha256(join(new, "\n"))}
  if has_key(plan, 'hunks')
    file.steps = HunkEdits(old, new, plan.hunks)
    return file
  endif
  var lines = file.lines
  var common = min([len(old), len(new)])
  if len(old) != len(new)
    var tail = 0
    while tail < common && old[-tail - 1] ==# new[-tail - 1]
      tail += 1
    endwhile
    common -= tail
    var insert = len(new) > len(old)
    var longer = insert ? new : old
    lines[common + 1] = {lnum: common + 1, insert: insert,
      text: longer[common : len(longer) - tail - 1]}
  endif
  # One setbufline() per contiguous run, even for large multiline edits.
  var start = -1
  for i in range(common + 1)
    if i < common && old[i] !=# new[i]
      if start < 0
        start = i
      endif
    elseif start >= 0
      lines[start + 1] = {lnum: start + 1, before: old[start : i - 1], after: new[start : i - 1]}
      start = -1
    endif
  endfor
  return file
enddef

def Load(root: string, files: list<dict<any>>)
  for file in files
    CheckDisk(root, file)
    if file.buf > 0
      continue
    endif
    # bufadd() does an exact lookup, even for names containing glob characters.
    # A user may already have opened an unmodified file from the preview.
    file.buf = bufadd(file.path)
    if file.buf <= 0
      throw '无法添加文件 ' .. file.path
    endif
    silent keepalt keepjumps bufload(file.buf)
    if !bufloaded(file.buf) || getbufvar(file.buf, '&modified')
      throw '文件未能载入或已有新修改，请重新预览 ' .. file.path
    endif
    file.tick = getbufvar(file.buf, 'changedtick')
  endfor
enddef

def Current(file: dict<any>): bool
  return bufloaded(file.buf) && getbufvar(file.buf, 'changedtick') == file.tick
enddef

def Check(root: string, file: dict<any>, undo: bool)
  CheckDisk(root, file)
  var buf = file.buf
  if !Current(file) || getbufinfo(buf)[0].name !=# file.path
      || (undo && !getbufvar(buf, '&modified'))
    throw '缓冲区已变化、保存或关闭 ' .. file.path
  endif
  if getbufvar(buf, '&buftype') !=# '' || getbufvar(buf, '&readonly')
      || !g:VimrcProjectBuffer(buf)
      || !getbufvar(buf, '&modifiable') || getbufvar(buf, '&undolevels') < 0
      || index(['', 'utf-8'], getbufvar(buf, '&fileencoding')) < 0
    throw '只支持可编辑、启用撤销且未受大文件保护的 UTF-8 文件 ' .. file.path
  endif
  var format = mapnew(['&fileformat', '&fileencoding', '&bomb', '&endofline'],
    (_, name) => getbufvar(buf, name))
  if !undo
    file.modified = getbufvar(buf, '&modified')
    file.format = format
  elseif file.format !=# format
    throw '文件格式已变化，不能撤回 ' .. file.path
  endif
  var text = getbufline(buf, 1, '$')
  if indexof(text, (_, s) => stridx(s, "\n") >= 0) >= 0
    throw '无法编辑二进制文件 ' .. file.path
  endif
  if has_key(file, 'disk_hash')
    # A dirty buffer can legitimately differ from disk. Check both versions
    # independently, including unchanged lines and the exact on-disk bytes.
    # readfile() encodes NUL as an embedded newline. Reject it before join().
    var raw = readfile(file.path, 'b')
    if indexof(raw, (_, s) => stridx(s, "\n") >= 0) >= 0 || sha256(join(raw, "\n")) !=# file.disk_hash
      throw '磁盘文件已变化，请重新预览 ' .. file.path
    endif
  endif
  # Scoped Peek replacements also fingerprint disk, but their selected
  # lines may change in the review. Validate those individual lines below.
  if has_key(file, 'before_hash')
    if sha256(join(text, "\n")) !=# (undo ? file.after_hash : file.before_hash)
      throw '原文已变化，请重新预览 ' .. file.path
    endif
    if undo
      return
    endif
  else
    for row in values(file.lines)
      if row.lnum > len(text) || text[row.lnum - 1] !=# (undo ? row.after : row.before)
        throw printf('第 %d 行已变化，请重新预览 %s', row.lnum, file.path)
      endif
      text[row.lnum - 1] = row.before
    endfor
  endif
  # A same-size disk write can share the timestamp. Never restore the clean
  # flag unless the original text still agrees with the file on disk.
  if !file.modified
    var disk = readfile(file.path)
    if text !=# (empty(disk) ? [''] : disk)
      throw '文件与缓冲区内容不一致，请重新预览 ' .. file.path
    endif
  endif
enddef

def Boundary(buf: number)
  # Setting the local value to itself closes an undo block without changing
  # either a local override or the sentinel for inheriting the global value.
  setbufvar(buf, '&undolevels', getbufvar(buf, '&l:undolevels'))
enddef

def Put(buf: number, row: dict<any>, undo: bool)
  var failed: number
  if has_key(row, 'insert')
    failed = row.insert != undo
      ? appendbufline(buf, row.lnum - 1, row.text)
      : deletebufline(buf, row.lnum, row.lnum + len(row.text) - 1)
  else
    failed = setbufline(buf, row.lnum, undo ? row.before : row.after)
  endif
  if failed != 0
    throw printf('无法修改 %s 第 %d 行', bufname(buf), row.lnum)
  endif
enddef

def Edit(files: list<dict<any>>, undo: bool)
  var touched: list<dict<any>> = []
  try
    for file in files
      var buf = file.buf
      Boundary(buf)
      add(touched, file)
      file.done = []
      var rows = has_key(file, 'steps') ? copy(file.steps) : values(file.lines)
      if undo
        reverse(rows)
      endif
      for row in rows
        Put(buf, row, undo)
        add(file.done, row)
      endfor
      if has_key(file, 'steps') && sha256(join(getbufline(buf, 1, '$'), "\n"))
          !=# (undo ? file.before_hash : file.after_hash)
        throw '实际结果与勾选预览不一致'
      endif
      Boundary(buf)
      if undo && !file.modified
        setbufvar(buf, '&modified', false)
      endif
      file.tick = getbufvar(buf, 'changedtick')
    endfor
  catch
    var reason = v:exception
    for file in reverse(touched)
      try
        for row in reverse(file.done)
          Put(file.buf, row, !undo)
        endfor
        Boundary(file.buf)
        setbufvar(file.buf, '&modified', undo || file.modified)
        file.tick = getbufvar(file.buf, 'changedtick')
      catch
        reason ..= '，未能恢复 ' .. file.path
      endtry
    endfor
    throw '批量编辑未完成 ' .. reason
  endtry
enddef

# setbufline() does not deliver TextChanged to hidden buffers. SimpleCC's
# hook uses the current buffer, so borrow a window without changing focus.
def NotifySimpleCC(buf: number)
  if !exists('*simplecc#OnTextChanged') || empty(getbufvar(buf, '&filetype'))
    return
  endif
  var win = get(win_findbuf(buf), 0, 0)
  var popup = 0
  try
    if win == 0 && has('popupwin') && &hidden
        && index(['', 'hide'], getbufvar(buf, '&bufhidden')) >= 0
      noautocmd popup = popup_create(buf, {hidden: true})
      win = popup
    endif
    if win > 0 && winbufnr(win) == buf
      win_execute(win, 'call simplecc#OnTextChanged()')
    endif
  finally
    if popup > 0
      noautocmd popup_close(popup)
    endif
  endtry
enddef

def Run(batch: dict<any>, undo: bool): number
  if busy || !empty(get(g:, 'simpleremote_workspace', {})) || !empty(get(g:, 'vimrc_remote_workspace', {}))
    throw '请在空闲的本地工作区中操作'
  endif
  var root = batch.root
  if root !~# '^/' || resolve(root) !=# root || !isdirectory(root)
    throw '无效的项目目录 ' .. root
  endif
  busy = true
  try
    if !undo
      Load(root, batch.files)
    endif
    # Loading a file can trigger hooks on other buffers. Revalidate *every*
    # target after loading is complete and before touching the first line.
    for file in batch.files
      Check(root, file, undo)
    endfor
    for file in batch.files
      if !buflisted(file.buf)
        noautocmd setbufvar(file.buf, '&buflisted', true)
      endif
    endfor
    noautocmd Edit(batch.files, undo)
    last = undo ? {} : batch
    for file in batch.files
      if get(batch, 'kind', '') ==# 'merge'
        setbufvar(file.buf, 'vimrc_merge_progress', {tick: file.tick,
          remaining: batch.remaining + (undo ? batch.count : 0)})
        # A closed or replaced review split must not affect a completed edit.
        silent! g:VimrcRefreshConflict(file.path)
      endif
      try
        NotifySimpleCC(file.buf)
      catch
        # A provider failure must not undo the batch or interrupt its peers.
      endtry
    endfor
  finally
    busy = false
  endtry
  return batch.count
enddef

def g:VimrcApplyReplacements(root: string, rows: list<dict<any>>): number
  if empty(rows)
    throw '没有选中替换行'
  endif
  return Run({root: root, kind: 'replace', files: Group(rows), count: len(rows)}, false)
enddef

def g:VimrcApplyRename(root: string, files: list<dict<any>>): number
  if empty(files)
    throw '没有可应用的重命名'
  endif
  var targets: list<dict<any>> = []
  var seen: dict<bool> = {}
  var total = 0
  for plan in files
    var file = PlannedFile(plan)
    if has_key(seen, file.path)
      throw '重命名预览中有重复文件 ' .. file.path
    endif
    seen[file.path] = true
    add(targets, file)
    total += file.count
  endfor
  return Run({root: root, kind: 'rename', files: targets, count: total}, false)
enddef

def g:VimrcApplyDocument(root: string, files: list<dict<any>>, kind: string): number
  if !has_key(DOCUMENT_NAMES, kind) || len(files) != 1
    throw '无效的单文件编辑预览'
  endif
  var file = PlannedFile(files[0])
  if file.buf <= 0 || !bufloaded(file.buf)
    throw '缓冲区已关闭，请重新预览'
  endif
  return Run({root: root, kind: kind, files: [file], count: file.count,
    remaining: kind ==# 'merge' ? get(files[0], 'remaining', 0) : 0}, false)
enddef

def g:VimrcLastEditKind(): string
  return get(last, 'kind', '')
enddef

def g:VimrcLastEditName(): string
  var kind = g:VimrcLastEditKind()
  return kind ==# 'rename' ? '重命名' : get(DOCUMENT_NAMES, kind, '替换')
enddef

def g:VimrcCanUndoReplacements(root: string = ''): bool
  if busy || empty(last) || (!empty(root) && root !=# last.root)
    return false
  endif
  for file in last.files
    if !Current(file) || !getbufvar(file.buf, '&modified')
      return false
    endif
  endfor
  return true
enddef

# The batch can still have reviewable files after an individual save has
# disabled grouped undo. Keep workspace queries independent of disk checks.
def g:VimrcHasReplacementChanges(root: string): bool
  return !busy && !empty(last) && last.root ==# root
    && indexof(last.files, (_, file) => getbufvar(file.buf, '&modified', 0)) >= 0
enddef

def g:VimrcReplacementFiles(root: string): list<dict<any>>
  if busy || empty(last) || last.root !=# root
    return []
  endif
  var files = mapnew(last.files, (_, file) => ({
    buf: file.buf, path: file.path, tick: file.tick,
    dirty: !!file.modified, count: get(file, 'count', len(file.lines)),
  }))
  if get(last, 'remaining', 0) > 0
    files[0].remaining = last.remaining
  endif
  return files
enddef

# Saving writes a whole buffer. Never approve a file that had unrelated
# edits before replacement, or whose replacement snapshot no longer holds.
def g:VimrcCheckReplacement(root: string, buf: number)
  if !busy && !empty(last) && last.root ==# root
    if get(last, 'remaining', 0) > 0
      throw '仍有未解决的冲突，不能批量保存'
    endif
    for file in last.files
      if file.buf == buf && !file.modified
        Check(root, file, true)
        return
      endif
    endfor
  endif
  throw '该文件不属于可单独保存的' .. g:VimrcLastEditName() .. '结果'
enddef

def g:VimrcUndoReplacements(): number
  if !g:VimrcCanUndoReplacements()
    throw '没有可撤回的' .. g:VimrcLastEditName() .. '，或文件已修改、保存或关闭'
  endif
  return Run(last, true)
enddef
