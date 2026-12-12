vim9script

# A picker over SimpleCC's published diagnostics. Nothing in this module asks
# an LSP to recheck a project, edits a file, or owns a quickfix/location list.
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
      var snapshot: any = call('simplecc#DiagnosticSnapshot', [buf])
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
    for item in data.items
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
      add(panel.all, {
        buf: info.bufnr, name: info.name, tick: info.changedtick, item: item,
        rank: index(KINDS, item.kind), text: message, order: order,
        search: tolower(join([location, item.kind, message])),
        display: printf('%s  %s  %s', toupper(item.kind[0]), location, message),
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
  g:VimrcSourceExcerpt(panel, row.item.kind .. '  ' .. row.text,
    getbufline(row.buf, first, target + 2), first, target, row.item.column)
enddef

def Render(keep: dict<any> = {})
  var rows = copy(panel.all)
  if panel.kind > 0
    filter(rows, (_, row) => row.rank == panel.kind)
  endif
  for word in split(tolower(panel.query))
    filter(rows, (_, row) => stridx(row.search, word) >= 0)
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

def Jump(split: bool, action: string)
  var row = Selected()
  if empty(row)
    return
  endif
  # The key can arrive before the delayed redraw. Check the actual diagnostic
  # again, not just its former list index, before choosing a destination.
  if panel.source !=# Source() || !Valid(row) || index(Snapshot(row.buf).items, row.item) < 0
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
      g:VimrcWorkbenchAction(action)
    endif
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Key(id: number, key: string): bool
  if key ==# "\<Esc>"
    popup_close(id)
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
    elseif key =~# '^[[:print:]]$' && strchars(panel.query) < 80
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

def Open(severity: string)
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
    rows: [], timer: -1, kind: kind, query: ''}
  Collect()
  extend(panel, g:VimrcSourceWindows('vimrc_problems', len(panel.all), &lines >= 18 ? 6 : 0,
    ' Enter 跳转  Ctrl-V 分屏  Ctrl-A 代码操作  Ctrl-X 修复预览  Esc 关闭 ', Key, Close))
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

command! -nargs=? -complete=customlist,Complete VimrcProblems call Open(<q-args>)
augroup vimrc_problems
  autocmd!
  autocmd User SimpleCCDiagnosticsChanged,VimrcLargeFileChanged call Schedule()
  autocmd User SimpleRemoteDisconnected,SimpleRemoteWorkspaceChanged call g:VimrcCloseProblems()
  autocmd VimResized * call g:VimrcCloseProblems()
augroup END
