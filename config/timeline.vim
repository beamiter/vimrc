vim9script

# Only the editor that opened the timeline can receive a restore. SimpleGit
# and Git review provide a path, never a document or permission to edit it.
const HEADER = 3
var panel: dict<any> = {}

def Local(): bool
  return empty(get(g:, 'simpleremote_workspace', {})) && empty(get(g:, 'vimrc_remote_workspace', {}))
    && empty(get(b:, 'vimrc_remote', {}))
enddef

def FromList(): dict<any>
  if &buftype !=# 'nofile' || get(b:, 'simplegit_remote', false)
    return {}
  endif
  var path = g:VimrcGitReviewPath()
  if !empty(path)
    return {path: path}
  elseif bufname() =~# '^simplegit://history/' && type(get(b:, 'simplegit_shas', 0)) == v:t_list
      && type(get(b:, 'simplegit_src_path', 0)) == v:t_string
    var sha = get(b:simplegit_shas, line('.') - 1, '')
    if type(sha) == v:t_string && sha =~# '^\x\{40}\%(\x\{24}\)\?$'
      return {path: b:simplegit_src_path, sha: sha}
    endif
  elseif bufname() ==# 'simplegit://status' && !get(b:, 'simplegit_remote', true)
      && type(get(b:, 'simplegit_paths', 0)) == v:t_list
      && type(get(b:, 'simplegit_root', 0)) == v:t_string
    var rel = get(b:simplegit_paths, line('.') - 1, '')
    if type(rel) == v:t_string && !empty(rel)
      return {path: b:simplegit_root .. '/' .. rel, root: b:simplegit_root}
    endif
  endif
  return {}
enddef

def g:VimrcCanTimeline(undo: bool = false): bool
  if !Local() || !empty(panel)
    return false
  endif
  if &buftype ==# 'nofile'
    return !undo && !empty(FromList())
  endif
  return g:VimrcLocalSource() && !&binary && empty(&key) && !get(b:, 'vimrc_large_file', 0)
    && index(['', 'utf-8'], &fileencoding) >= 0 && line('$') < 100000
    && (!undo || (has('persistent_undo') && has('popupwin') && &undolevels >= 0))
enddef

def Forget()
  panel = {}
  g:VimrcStopTimelineGit()
  g:VimrcStopGitDiff()
enddef

def g:VimrcCloseTimeline()
  if empty(panel)
    return
  endif
  g:VimrcCancelRestore()
  var old = panel
  Forget()
  if bufexists(old.buf)
    execute 'silent keepalt bwipeout ' .. old.buf
  endif
  if win_getid() == old.origin && bufnr() == old.source && b:changedtick == old.tick
      && line('.') == old.view.lnum && col('.') == old.view.col + 1
    winrestview(old.view)
  endif
enddef

def Selected(): dict<any>
  var index = line('.', panel.win) - HEADER - 1
  return index < 0 ? {} : get(panel.shown, index, {})
enddef

def Describe(row: dict<any>)
  var when = row.time > 0 ? strftime('%Y-%m-%d %H:%M:%S', row.time) : '保留历史起点'
  if has_key(row, 'sha')
    row.id = row.sha
    row.short = strpart(row.sha, 0, 9)
    row.title = printf('%s  %s  %s  %s  %s', row.short, when, row.status, row.author, row.subject)
      .. (empty(row.orig) ? '' : '  ' .. row.orig .. ' → ' .. row.path)
    row.search = tolower(row.title .. ' ' .. row.sha .. ' ' .. row.path)
  else
    row.id = '#' .. row.seq
    row.short = row.id
    row.title = printf('%-7s  %s', row.id, when) .. (row.current ? '  ● 当前' : '')
      .. (row.branch ? '  分支' : '') .. (row.save > 0 ? '  保存 ' .. row.save : '')
    row.search = tolower(row.title)
  endif
enddef

def Render(keep: string = '')
  var rows = copy(panel.rows)
  for word in split(tolower(panel.query))
    filter(rows, (_, row) => stridx(row.search, word) >= 0)
  endfor
  panel.shown = rows
  var base = !empty(panel.mark) ? '基准 ' .. panel.mark.short .. '  M 清除'
    : panel.editor ? '编辑区' : '磁盘 · 只读'
  var title = printf('时间线  %s  %d/%d%s  %s  %s', panel.kind ==# 'git' ? 'Git' : '撤销',
    len(rows), len(panel.rows), panel.limited ? '+' : '', base, strtrans(panel.name))
  var switch = panel.editor && !empty(panel.root) ? 'Tab 切换  ' : ''
  var lines = [title, 'Enter/d 对比  p 本次改动  m 设基准  ' .. switch .. 'r 刷新  q 关闭',
    empty(panel.query) ? '/ 筛选  Ctrl-U 清空  差异页 [f ]f 上一项/下一项' : '/ ' .. panel.query]
  var selected = 0
  for [i, row] in items(rows)
    add(lines, (row.id ==# get(panel.mark, 'id', '') ? '◆ ' : '  ') .. row.title)
    if row.id ==# keep
      selected = i
    endif
  endfor
  if panel.version == 1 && panel.phase ==# 'done' && !panel.editor && !empty(keep)
      && !empty(rows) && rows[selected].id !=# keep
    lines[2] = '所选提交不在当前时间线内，已定位最新记录'
  endif
  if empty(rows)
    add(lines, !empty(panel.message) ? panel.message : !empty(panel.rows) ? '未匹配，Ctrl-U 显示全部'
      : panel.kind ==# 'git' ? '没有文件提交记录' : '没有可浏览的撤销记录')
  endif
  var buf = panel.buf
  setbufvar(buf, '&modifiable', 1)
  try
    setbufline(buf, 1, lines)
    if getbufinfo(buf)[0].linecount > len(lines)
      deletebufline(buf, len(lines) + 1, '$')
    endif
    setbufvar(buf, 'vimrc_timeline_phase', panel.phase)
  finally
    setbufvar(buf, '&modified', 0)
    setbufvar(buf, '&modifiable', 0)
  endtry
  panel.rendered = getbufvar(buf, 'changedtick')
  if winbufnr(panel.win) == buf
    win_execute(panel.win, printf("call cursor(%d, 1)\nnormal! zb", HEADER + 1 + selected))
  endif
enddef

def Done(buf: number, version: number, keep: string, result: dict<any>)
  if get(panel, 'buf', 0) != buf || panel.version != version || !bufloaded(buf)
    return
  endif
  if !Local()
    g:VimrcCloseTimeline()
    return
  endif
  panel.message = strtrans(get(result, 'error', ''))
  panel.phase = empty(panel.message) ? 'done' : 'error'
  panel.rows = get(result, 'rows', [])
  panel.limited = get(result, 'limited', false)
  for row in panel.rows
    Describe(row)
  endfor
  Render(keep)
enddef

def Options(buf: number): list<any>
  return mapnew(['fileformat', 'fileencoding', 'bomb', 'endofline', 'fixendofline', 'tabstop'],
    (_, opt) => getbufvar(buf, '&' .. opt))
enddef

def Check(refresh: bool = false)
  if empty(panel) || !Local() || bufnr() != panel.buf || win_getid() != panel.win
      || resolve(panel.path) !=# panel.path || g:VimrcGitRoot(fnamemodify(panel.path, ':h')) !=# panel.root
    throw '时间线来源已变化，请重新打开'
  endif
  if !panel.editor
    return
  endif
  var buf = panel.source
  var info = get(getbufinfo(buf), 0, {})
  if win_id2win(panel.origin) <= 0 || winbufnr(panel.origin) != buf || get(info, 'name', '') !=# panel.path
      || getbufvar(buf, '&buftype') !=# '' || !empty(getbufvar(buf, 'vimrc_remote', {}))
      || info.linecount >= 100000 || getbufvar(buf, 'vimrc_large_file', 0) || getbufvar(buf, '&binary')
      || !empty(getbufvar(buf, '&key')) || index(['', 'utf-8'], getbufvar(buf, '&fileencoding')) < 0
    throw '原文件窗口已关闭或不再是可对比的本地 UTF-8 文件'
  endif
  if refresh
    panel.tick = info.changedtick
    panel.opts = Options(buf)
  elseif info.changedtick != panel.tick || Options(buf) !=# panel.opts
    throw '编辑区已变化，请按 r 刷新'
  endif
enddef

def Scan(toggle: bool = false, focus: string = '')
  var keep = empty(focus) ? get(Selected(), 'id', '') : focus
  if toggle
    if !panel.editor || empty(panel.root)
      g:VimrcInfo('请在 Git 仓库内的编辑窗口中切换历史')
      return
    endif
    panel.kind = panel.kind ==# 'undo' ? 'git' : 'undo'
    panel.query = ''
  else
    panel.mark = {}
  endif
  g:VimrcStopGitDiff()
  g:VimrcStopTimelineGit()
  panel.version += 1
  panel.rows = []
  panel.phase = 'running'
  panel.message = '正在读取文件历史…'
  panel.limited = false
  Render()
  var limit: any = get(g:, 'vimrc_timeline_limit', 200)
  limit = type(limit) == v:t_number && limit > 0 ? min([1000, limit]) : 200
  var Callback = function(Done, [panel.buf, panel.version, keep])
  try
    Check(!toggle)
    if panel.kind ==# 'git'
      g:VimrcTimelineGit(panel.root, panel.path, limit, Callback)
    else
      Callback(g:VimrcTimelineUndoRows(panel.source, limit))
    endif
  catch
    Callback({error: v:exception})
  endtry
enddef

def Filter(clear: bool)
  g:VimrcStopGitDiff()
  if clear
    panel.query = ''
  else
    var state = panel
    var query = inputdialog('筛选时间线  ', panel.query, "\n")
    if query ==# "\n" || panel isnot state || bufnr() != panel.buf
      return
    endif
    panel.query = strtrans(strcharpart(query, 0, 120))
  endif
  Render(get(Selected(), 'id', ''))
enddef

def Mark(clear: bool)
  var row = Selected()
  if empty(row) && !clear
    return
  endif
  g:VimrcStopGitDiff()
  panel.mark = clear || row.id ==# get(panel.mark, 'id', '') ? {} : row
  Render(get(row, 'id', ''))
enddef

def Historical(row: dict<any>, before: bool = false): dict<any>
  if !has_key(row, 'sha')
    var seq = before ? row.prev : row.seq
    if seq < 0
      throw '已到保留历史起点'
    endif
    return {side: '撤销', name: panel.name, label: '#' .. seq, seq: seq}
  endif
  var name = before && !empty(row.orig) ? row.orig : row.path
  var oid = before ? row.previous : row.oid
  var mode = before ? row.old_mode : row.mode
  var side = row.short .. (before ? '^' : '')
  if empty(oid)
    return {side: side, name: name, text: [''], label: before ? '尚未创建' : '已删除'}
  elseif mode !~# '^100\%(644\|755\)$'
    throw '历史版本不是普通文件，已跳过对比'
  endif
  return {side: side, name: name, oid: oid, mode: mode}
enddef

def Current(): dict<any>
  if !panel.editor
    return extend(g:VimrcDiffFile(panel.path), {side: '磁盘', name: panel.name})
  endif
  return {side: '编辑区', name: panel.name, seq: -1,
    label: getbufvar(panel.source, '&modified') ? '未保存' : '当前'}
enddef

def ReadEditor(left: dict<any>, right: dict<any>)
  if has_key(left, 'seq') && has_key(right, 'seq')
    # Read both sides from the same private undo tree, including across branches.
    var pair = g:VimrcTimelineUndoPair(panel.source, panel.tick, left.seq, right.seq)
    left.text = pair[0]
    right.text = pair[1]
    return
  endif
  for item in [left, right]
    if get(item, 'seq', 0) == -1
      item.text = g:VimrcDiffWindow(panel.origin, panel.source)
    elseif has_key(item, 'seq')
      item.text = g:VimrcTimelineUndoText(panel.source, panel.tick, item.seq)
    endif
  endfor
enddef

def Writable(): bool
  return panel.editor && !g:VimrcDocumentActive() && !g:VimrcReplaceActive() && !g:VimrcRenameActive()
    && getbufvar(panel.source, '&modifiable') && !getbufvar(panel.source, '&readonly')
    && getbufvar(panel.source, '&undolevels') >= 0
enddef

def Restore(buf: number, tick: number, lnum: number, files: list<dict<any>>)
  Check()
  if buf != bufnr() || b:changedtick != tick || line('.') != lnum || !Writable()
    throw '时间线已变化，请重新对比'
  endif
  var state = panel
  if !win_gotoid(state.origin) || panel isnot state || win_getid() != state.origin
      || bufnr() != state.source || expand('%:p') !=# state.path || b:changedtick != state.tick
      || Options(state.source) !=# state.opts || !empty(&key) || !g:VimrcEditablePreview()
      || g:VimrcProjectRoot('', true) !=# state.project || !Writable()
    throw '原编辑窗口或文件已变化，请重新对比'
  endif
  var count = g:VimrcApplyDocument(state.project, files, 'restore')
  g:VimrcCloseTimeline()
  g:VimrcBatchApplied(count)
enddef

def Present(left: dict<any>, right: dict<any>, current: bool, blobs: dict<any>)
  Check()
  if !panel.editor && current
    var disk = g:VimrcDiffFile(panel.path)
    if disk.text !=# left.text || disk.label !=# left.label
      throw '磁盘文件在读取期间已变化，请重新对比'
    endif
  endif
  for item in [left, right]
    if has_key(item, 'oid')
      extend(item, blobs[item.oid])
      if item.mode ==# '100755'
        item.label ..= ' +x'
      endif
    endif
  endfor
  var files: list<dict<any>> = []
  var note = ''
  if current && Writable() && (has_key(right, 'seq') || has_key(right, 'oid')) && left.text !=# right.text
    try
      files = g:VimrcRestorePlan(panel.project, panel.source, panel.tick, right.text)
    catch
      note = '仅供对比  ' .. v:exception
    endtry
  endif
  var Apply = function(Restore, [panel.buf, b:changedtick, line('.')])
  if g:VimrcShowDiff(left, right, panel.tabstop)
    if !empty(files)
      g:VimrcEnableRestore(files, Apply)
    elseif !empty(note)
      g:VimrcWarn(note)
    endif
  endif
enddef

def Compare(previous: bool = panel.previous)
  var row = Selected()
  if empty(row)
    return
  endif
  g:VimrcStopGitDiff()
  try
    Check()
    if b:changedtick != panel.rendered || &modifiable
      throw '时间线已变化，请按 r 刷新'
    endif
    panel.previous = previous
    var left = previous ? Historical(row, true)
      : empty(panel.mark) ? Current() : Historical(panel.mark)
    var right = Historical(row)
    ReadEditor(left, right)
    var current = !previous && empty(panel.mark)
    var ids = filter([get(left, 'oid', ''), get(right, 'oid', '')], (_, id) => !empty(id))
    if empty(ids)
      Present(left, right, current, {})
    else
      g:VimrcGitBlobs(panel.root, ids, function(Present, [left, right, current]))
    endif
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def g:VimrcTimeline(kind: string = ''): bool
  if index(['', 'git', 'undo'], kind) < 0 || !g:VimrcCanTimeline(kind ==# 'undo')
    g:VimrcWarn('请关闭已有时间线，从本地 UTF-8 文件或 Git 列表打开 git 或 undo 历史')
    return false
  endif
  var entry = FromList()
  var editor = empty(entry)
  var path = editor ? expand('%:p') : entry.path
  if path !~# '^/.' || path =~# '[[:cntrl:]]\|//\|/\.\.\?/\|/\.git/'
      || resolve(path) !=# path || index(['', 'file'], getftype(path)) < 0
      || (editor && line2byte(line('$') + 1) >= 5 * 1024 * 1024)
    g:VimrcWarn('时间线需要本地小型普通文件，路径不能经过符号链接')
    return false
  endif
  var root = g:VimrcGitRoot(fnamemodify(path, ':h'))
  var mode = empty(kind) ? (empty(root) && editor ? 'undo' : 'git') : kind
  if (mode ==# 'git' && (empty(root) || !executable('git'))) || get(entry, 'root', root) !=# root
    g:VimrcWarn('需要本地 Git 仓库和 git 命令')
    return false
  endif
  var state = {root: root, project: g:VimrcProjectRoot(path, true), path: path,
    name: empty(root) ? fnamemodify(path, ':t') : strpart(path, strlen(root) + 1),
    kind: mode, origin: win_getid(), source: bufnr(), tick: b:changedtick, editor: editor,
    view: winsaveview(), tabstop: &tabstop, previous: false, query: '', shown: [], version: 0}
  execute 'botright keepalt :' .. min([11, max([6, winheight(0)])]) .. 'new'
  if winbufnr(state.origin) == state.source && getbufvar(state.source, 'changedtick') == state.tick
    win_execute(state.origin, 'call winrestview(' .. string(state.view) .. ')')
  endif
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted nomodeline undolevels=-1
  setlocal filetype=vimrctimeline nowrap nonumber norelativenumber nolist
  setlocal signcolumn=no nofoldenable cursorline
  panel = extend(state, {buf: bufnr(), win: win_getid()})
  b:vimrc_diff_list = {first: HEADER + 1, Show: Compare}
  autocmd BufWipeout <buffer> ++once call Forget()
  nnoremap <buffer> <silent> <CR> <Cmd>call <SID>Compare(v:false)<CR>
  nnoremap <buffer> <silent> d <Cmd>call <SID>Compare(v:false)<CR>
  nnoremap <buffer> <silent> p <Cmd>call <SID>Compare(v:true)<CR>
  nnoremap <buffer> <silent> m <Cmd>call <SID>Mark(v:false)<CR>
  nnoremap <buffer> <silent> M <Cmd>call <SID>Mark(v:true)<CR>
  nnoremap <buffer> <silent> <Tab> <Cmd>call <SID>Scan(v:true)<CR>
  nnoremap <buffer> <silent> / <Cmd>call <SID>Filter(v:false)<CR>
  nnoremap <buffer> <silent> <C-U> <Cmd>call <SID>Filter(v:true)<CR>
  nnoremap <buffer> <silent> r <Cmd>call <SID>Scan()<CR>
  nnoremap <buffer> <silent> q <Cmd>call g:VimrcCloseTimeline()<CR>
  nnoremap <buffer> <silent> <Esc> <Cmd>call g:VimrcCloseTimeline()<CR>
  matchadd('Title', '\%1l.*')
  matchadd('MoreMsg', '^◆.*\|● 当前')
  matchadd('Identifier', '^  \zs\%(\x\{9}\|#\d\+\)')
  Scan(false, get(entry, 'sha', ''))
  return true
enddef

def Complete(lead: string, _: string, _: number): list<string>
  return filter(['git', 'undo'], (_, name) => stridx(name, lead) == 0)
enddef

command! -nargs=? -complete=customlist,Complete VimrcTimeline call g:VimrcTimeline(<q-args>)
augroup vimrc_timeline
  autocmd!
  autocmd User SimpleRemoteConnected,SimpleRemoteWorkspaceChanged call g:VimrcCloseTimeline()
augroup END
