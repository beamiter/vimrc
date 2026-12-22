vim9script

# A picker over SimpleCC's published diagnostics. Nothing in this module asks
# an LSP to recheck a project. Only explicit exports append a result list.
const KINDS = ['all', 'error', 'warning', 'info', 'hint']
const LIMIT = 1024
var panel: dict<any> = {}

def Close(id: number, _: any)
  if get(panel, 'id', 0) != id
    return
  endif
  if panel.timer >= 0
    timer_stop(panel.timer)
  endif
  if panel.preview > 0
    popup_close(panel.preview)
  endif
  panel = {}
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), bufname(), b:changedtick]
enddef

def Belongs(info: dict<any>): bool
  if !info.loaded || !info.listed || getbufvar(info.bufnr, 'vimrc_large_file', 0)
    return false
  endif
  if panel.remote < 0
    return getbufvar(info.bufnr, '&buftype') ==# '' && stridx(info.name, panel.prefix) == 0
  endif
  var workspace = g:VimrcSourceWorkspace(info.bufnr)
  return get(workspace, 'id', -1) == panel.remote
    && get(workspace, 'root', '') ==# panel.root
    && empty(getbufvar(info.bufnr, 'vimrc_remote_read', {}))
enddef

def Snapshot(buf: number): dict<any>
  if exists('*simplecc#DiagnosticSnapshot')
    try
      var snapshot: any = call('simplecc#DiagnosticSnapshot',
        exists('*simplecc#DiagnosticCurrent') ? [buf, true] : [buf])
      if type(snapshot) == v:t_dict && type(get(snapshot, 'items', 0)) == v:t_list
        return snapshot
      endif
    catch
      # An unavailable provider should never let an old selection through.
    endtry
  endif
  return {items: [], total: 0, failed: true}
enddef

def Collect()
  panel.all = []
  panel.limited = false
  panel.failed = false
  var buffers = filter(getbufinfo({bufloaded: 1, buflisted: 1}), (_, info) => Belongs(info))
  # Visit the source first even when many files have reached the provider cap.
  sort(buffers, (a, b) => a.name ==# b.name ? 0 : a.name <# b.name ? -1 : 1)
  var source = indexof(buffers, (_, info) => info.bufnr == panel.source[1])
  if source > 0
    insert(buffers, remove(buffers, source))
  endif
  for [order, info] in items(buffers)
    var data = Snapshot(info.bufnr)
    panel.failed = panel.failed || get(data, 'failed', false)
    panel.limited = panel.limited || get(data, 'total', 0) > len(data.items)
    var path = substitute(strpart(info.name, strlen(panel.prefix)), '[[:cntrl:]]', ' ', 'g')
    for [idx, item] in items(data.items)
      if type(item) != v:t_dict || index(KINDS, get(item, 'kind', '')) <= 0
          || type(get(item, 'text', 0)) != v:t_string
          || type(get(item, 'line', '')) != v:t_number || item.line < 1 || item.line > info.linecount
          || type(get(item, 'column', '')) != v:t_number || item.column < 1
        continue
      endif
      if len(panel.all) == LIMIT
        panel.limited = true
        break
      endif
      var message = substitute(strcharpart(item.text, 0, 2048), '[[:cntrl:]]', ' ', 'g')
      var location = printf('%s:%d:%d', path, item.line, item.column)
      var code = get(item, 'code', '')
      var provider = get(item, 'source', '')
      if type(code) != v:t_string || type(provider) != v:t_string
        continue
      endif
      var label = substitute(trim(strcharpart(provider, 0, 64) .. ' ' .. strcharpart(code, 0, 48)), '[[:cntrl:]]', ' ', 'g')
      var summary = (get(item, 'fresh', true) ? '' : '[旧] ') .. (empty(label) ? '' : '[' .. label .. '] ') .. message
      add(panel.all, {
        buf: info.bufnr, name: info.name, tick: info.changedtick, item: item, index: idx,
        code: tolower(code), provider: tolower(provider), summary: summary,
        rank: index(KINDS, item.kind), text: message, order: order,
        search: tolower(join([location, item.kind, summary])),
        display: printf('%s  %s  %s', toupper(item.kind[0]), location, summary),
      })
    endfor
    if len(panel.all) >= LIMIT && order + 1 < len(buffers)
      panel.limited = true
      break
    endif
  endfor
  sort(panel.all, (a, b) => a.rank != b.rank ? a.rank - b.rank
    : a.order != b.order ? a.order - b.order : a.item.line != b.item.line
    ? a.item.line - b.item.line : a.item.column - b.item.column)
enddef

def Selected(): dict<any>
  return get(panel.rows, line('.', panel.id) - 1, {})
enddef

def Valid(row: dict<any>): bool
  var info = get(getbufinfo(row.buf), 0, {})
  return !empty(info) && info.name ==# row.name && info.changedtick == row.tick && Belongs(info)
enddef

def Preview()
  if panel.preview <= 0
    return
  endif
  var row = Selected()
  clearmatches(panel.preview)
  if empty(row) || !Valid(row)
    popup_settext(panel.preview, [''])
    return
  endif
  var target = row.item.line
  var first = max([1, target - 2])
  var width = get(row.item, 'end_line', 0) == target
    ? max([1, get(row.item, 'end_column', 0) - row.item.column]) : 1
  g:VimrcSourceExcerpt(panel, row.item.kind .. '  ' .. row.summary,
    getbufline(row.buf, first, target + 2), first, target, row.item.column, width)
enddef

def Render(keep: dict<any> = {})
  var rows = copy(panel.all)
  if panel.kind > 0
    filter(rows, (_, row) => row.rank == panel.kind)
  endif
  for word in split(tolower(panel.query))
    if word ==# '%'
      filter(rows, (_, row) => row.buf == panel.source[1])
    elseif word =~# '^@.'
      filter(rows, (_, row) => stridx(row.provider, strpart(word, 1)) >= 0)
    elseif word =~# '^#.'
      filter(rows, (_, row) => row.code ==# strpart(word, 1))
    else
      filter(rows, (_, row) => stridx(row.search, word) >= 0)
    endif
  endfor
  panel.rows = rows
  var title = printf(' 问题 %d/%d%s · %s  %s ', len(rows), len(panel.all),
    (panel.limited ? '+' : '') .. (panel.failed ? ' 快照不可用' : ''), KINDS[panel.kind],
    empty(panel.query) ? '输入筛选  Ctrl-F 级别  Ctrl-R 刷新' : '> ' .. panel.query)
  popup_setoptions(panel.id, {title: title})
  popup_settext(panel.id, empty(rows)
    ? [empty(panel.all) ? '当前项目已加载文件暂无诊断' : '无匹配问题，Ctrl-U 清空筛选']
    : mapnew(rows, (_, row) => row.display))
  var selection = empty(keep) ? 0 : indexof(rows, (_, row) => row.buf == keep.buf && row.item ==# keep.item)
  win_execute(panel.id, 'call cursor(' .. (max([0, selection]) + 1) .. ', 1)')
  Preview()
enddef

def Refresh(_: number = -1)
  if empty(panel)
    return
  endif
  if panel.timer >= 0
    timer_stop(panel.timer)
    panel.timer = -1
  endif
  var selected = Selected()
  Collect()
  Render(selected)
enddef

def Schedule()
  # SimpleCC publishes per file, sometimes for many files in one burst.
  if !empty(panel) && panel.timer < 0
    panel.timer = timer_start(80, Refresh)
  endif
enddef

def Current(row: dict<any>): bool
  return panel.source ==# Source() && Valid(row) && get(row.item, 'fresh', true)
    && index(Snapshot(row.buf).items, row.item) >= 0
enddef

def CopyIssue()
  var row = Selected()
  if empty(row)
    return
  endif
  if !Current(row)
    g:VimrcWarn('诊断已过期，请先按 Ctrl-R 刷新')
  elseif !exists('*simpleclipboard#CopyDiagnostic')
    g:VimrcWarn('请更新 SimpleClipboard 以复制诊断和源码')
  elseif call('simpleclipboard#CopyDiagnostic', [row.buf, row.item, row.tick])
    g:VimrcInfo('已将问题和对应源码交给剪贴板')
  else
    g:VimrcWarn('复制未完成，请检查诊断范围和剪贴板状态')
  endif
enddef

def Result(row: dict<any>): dict<any>
  var issue = row.item
  var range = {vimrc_diagnostic: true, tick: row.tick, truncated: true}
  var result = {bufnr: row.buf, lnum: issue.line, col: issue.column,
    type: toupper(issue.kind[0]), text: row.summary, user_data: range}
  var last = get(issue, 'end_line', 0)
  var stop = get(issue, 'end_column', 0)
  if last == issue.line && stop > issue.column
    var text = getbufline(row.buf, issue.line)[0]
    if strlen(text) <= 4096 && stop <= strlen(text) + 1
      result.end_lnum = last
      result.end_col = stop
      result.user_data = {vimrc_diagnostic: true, tick: row.tick, line: text,
        matches: [[issue.column - 1, stop - 1]]}
    endif
  endif
  return result
enddef

# Validate the entire filtered view before appending a list. Read each
# buffer's live diagnostics once even if there are hundreds of matches.
def Export(location: bool)
  if empty(panel.rows)
    return
  endif
  var snapshots: dict<list<any>> = {}
  var output: list<dict<any>> = []
  for row in panel.rows
    var key = string(row.buf)
    if !has_key(snapshots, key)
      if panel.source !=# Source() || !Valid(row)
        g:VimrcWarn('文件已变化，未导出。请先按 Ctrl-R 刷新')
        return
      endif
      snapshots[key] = Snapshot(row.buf).items
    endif
    if !get(row.item, 'fresh', true) || get(snapshots[key], row.index, {}) !=# row.item
      g:VimrcWarn('诊断已变化，未导出。请先按 Ctrl-R 刷新')
      return
    endif
    add(output, Result(row))
  endfor
  var title = printf('Problems [%s] %s (%d%s)', KINDS[panel.kind], panel.query,
    len(output), panel.limited || panel.failed ? '+' : '')
  var target = {nr: '$', title: title, items: output, idx: line('.', panel.id),
    context: {vimrc: 'problems', root: panel.root, kind: KINDS[panel.kind], query: panel.query}}
  if (location ? setloclist(0, [], ' ', target) : setqflist([], ' ', target)) != 0
    g:VimrcWarn('无法创建结果列表')
    return
  endif
  popup_close(panel.id)
  g:VimrcResultsChanged()
  g:VimrcInfo(printf('已导出 %d 条问题，%s 查看', len(output), location ? ':lopen' : ':copen'))
enddef

def Jump(split: bool, action: string)
  var row = Selected()
  if empty(row)
    return
  endif
  # The key can arrive before the delayed redraw. Check the actual diagnostic
  # again, not just its former list index, before choosing a destination.
  if !Current(row)
    popup_close(panel.id)
    g:VimrcWarn('文件或诊断已变化，请重新打开问题面板')
    return
  endif
  if action ==# 'simple_fix_preview' && (panel.remote >= 0
      || empty(g:VimrcFixTool(getbufvar(row.buf, '&filetype'))))
    g:VimrcWarn('本地快速修复需要 Python 的 Ruff 或 Shell 的 ShellCheck')
    return
  endif
  popup_close(panel.id)
  try
    if split
      execute 'vertical sbuffer ' .. row.buf
    elseif bufnr() != row.buf
      execute 'buffer ' .. row.buf
    elseif [line('.'), col('.')] != [row.item.line, row.item.column]
      normal! m'
    endif
    if bufnr() != row.buf || b:changedtick != row.tick
      g:VimrcWarn('目标文件已变化，请重新检查诊断')
      return
    endif
    cursor(row.item.line, row.item.column)
    normal! zvzz
    if !empty(action)
      # Old SimpleCC snapshots lack the binding needed for precise actions.
      g:VimrcWorkbenchAction(action, has_key(row.item, 'fresh') ? row.item : {})
    endif
  catch
    g:VimrcWarn(substitute(v:exception, '^\[vimrc\] ', '', ''))
  endtry
enddef

def Key(id: number, key: string): bool
  if key ==# "\<Esc>" || key ==# "\<C-C>"
    popup_close(id)
  elseif key ==# "\<C-Y>"
    CopyIssue()
  elseif key ==# "\<C-Q>" || key ==# "\<C-L>"
    Export(key ==# "\<C-L>")
  elseif index(["\<Home>", "\<End>", "\<PageUp>", "\<PageDown>"], key) >= 0
    var step = max([1, panel.list_height - 1])
    var next = key ==# "\<Home>" ? 1 : key ==# "\<End>" ? len(panel.rows)
      : line('.', id) + (key ==# "\<PageUp>" ? -step : step)
    win_execute(id, 'call cursor(' .. max([1, min([next, len(panel.rows)])]) .. ', 1)')
    Preview()
  elseif index(["\<CR>", "\<kEnter>", "\<C-V>", "\<C-A>", "\<C-X>"], key) >= 0
    Jump(key ==# "\<C-V>", key ==# "\<C-A>" ? 'simple_code_action'
      : key ==# "\<C-X>" ? 'simple_fix_preview' : '')
  elseif index(["\<Down>", "\<C-N>", "\<Tab>", "\<Up>", "\<C-P>", "\<S-Tab>"], key) >= 0
    popup_filter_menu(id, index(["\<Down>", "\<C-N>", "\<Tab>"], key) >= 0 ? "\<Down>" : "\<Up>")
    Preview()
  elseif key ==# "\<C-R>"
    Refresh()
  else
    if key ==# "\<C-F>"
      panel.kind = (panel.kind + 1) % len(KINDS)
    elseif key ==# "\<C-U>"
      panel.query = ''
      panel.kind = 0
    elseif index(["\<BS>", "\<C-H>", "\<Del>"], key) >= 0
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

def g:VimrcCloseProblems()
  if !empty(panel)
    popup_close(panel.id)
  endif
enddef

def g:VimrcOpenProblems(severity: string, query: string = '')
  var kind = index(KINDS, empty(severity) ? 'all' : tolower(severity))
  var workspace = g:VimrcSourceWorkspace()
  if kind < 0
    g:VimrcWarn('可选级别为 all、error、warning、info、hint')
    return
  elseif !has('popupwin') || !exists('*simplecc#DiagnosticSnapshot')
    g:VimrcWarn('需要 Vim 弹窗和已加载的 SimpleCC 诊断快照')
    return
  elseif get(workspace, 'invalid', false)
    g:VimrcWarn('请从本地文件或已连接的远程文件打开问题面板')
    return
  endif
  g:VimrcCloseProblems()
  var root = empty(workspace) ? g:VimrcProjectRoot('', true) : workspace.root
  var prefix = (empty(workspace) ? '' : 'remote://') .. substitute(root, '/\+$', '', '') .. '/'
  panel = {source: Source(), root: root, prefix: prefix, remote: get(workspace, 'id', -1),
    rows: [], timer: -1, kind: kind,
    query: substitute(strcharpart(query, 0, 256), '[[:cntrl:]]', ' ', 'g')}
  Collect()
  extend(panel, g:VimrcSourceWindows('vimrc_problems', len(panel.all), &lines >= 18 ? 6 : 0,
    ' Enter 跳转  ^V 分屏  ^A 操作  ^X 修复  ^Y 复制  ^Q/^L 导出 ', Key, Close))
  for [letter, group] in items({E: 'ErrorMsg', W: 'WarningMsg', I: 'Identifier', H: 'Comment'})
    if hlexists(group)
      matchadd(group, '^' .. letter .. '  ', 10, -1, {window: panel.id})
    endif
  endfor
  Render()
enddef

def Complete(lead: string, _: string, _: number): list<string>
  return filter(copy(KINDS), (_, name) => stridx(name, lead) == 0)
enddef

command! -nargs=? -complete=customlist,Complete VimrcProblems call g:VimrcOpenProblems(<q-args>)
augroup vimrc_problems
  autocmd!
  autocmd User SimpleCCDiagnosticsChanged,VimrcLargeFileChanged call Schedule()
  autocmd User SimpleRemoteDisconnected,SimpleRemoteWorkspaceChanged call g:VimrcCloseProblems()
  autocmd VimResized * call g:VimrcCloseProblems()
augroup END
