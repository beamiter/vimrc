vim9script

# A symbol lookup owns its popups only. Keep the source window in place
# until the user explicitly accepts the displayed location.
const KINDS = ['definition', 'references', 'implementation', 'typeDefinition']
const TITLES = ['定义', '引用', '实现', '类型定义']
var panel: dict<any> = {}

def Source(): list<any>
  return [win_getid(), bufnr(), expand('%:p'), &filetype, b:changedtick, line('.'), col('.')]
enddef

def StopTimer()
  if panel.timer >= 0
    timer_stop(panel.timer)
    panel.timer = -1
  endif
enddef

def StopRead()
  if panel.read >= 0
    timer_stop(panel.read)
    panel.read = -1
  endif
enddef

def Close(id: number, _: any)
  if get(panel, 'id', 0) != id
    return
  endif
  StopTimer()
  StopRead()
  var preview = panel.preview
  panel = {}
  if preview > 0
    popup_close(preview)
  endif
enddef

def g:VimrcClosePeek()
  if !empty(panel)
    popup_close(panel.id)
  endif
enddef

def Current(): bool
  if panel.source ==# Source() && g:VimrcLocalSource() && !get(b:, 'vimrc_large_file', 0)
    return true
  endif
  g:VimrcClosePeek()
  g:VimrcWarn('源文件、窗口或光标已变化，请重新预览')
  return false
enddef

def Selected(): dict<any>
  return get(panel.rows, line('.', panel.id) - 1, {})
enddef

def Read(timer: number = -1)
  if empty(panel) || timer != panel.read || !Current()
    return
  endif
  panel.read = -1
  var row = panel.selected
  var error = ''
  if !empty(row)
    try
      panel.snapshot = g:VimrcPeekTarget(row)
    catch
      error = v:exception
    endtry
  endif
  if panel.preview <= 0
    if !empty(error)
      g:VimrcWarn(error)
    endif
    return
  endif
  clearmatches(panel.preview)
  var snapshot = panel.snapshot
  if empty(snapshot)
    popup_settext(panel.preview, [error])
    popup_setoptions(panel.preview, {firstline: 1})
    return
  endif
  g:VimrcSourceExcerpt(panel, '', snapshot.lines, snapshot.first, row.lnum, snapshot.col,
    get(snapshot, 'length', 1))
enddef

def Preview()
  # A burst of movement keys can precede the very first popup redraw.
  # Keep the selected list row and the excerpt visible in the same frame.
  var at = line('.', panel.id)
  var top = max([at - panel.list_height + 1, min([panel.top, at])])
  if top != panel.top
    panel.top = top
    popup_setoptions(panel.id, {firstline: top})
  endif
  var row = Selected()
  if !empty(row) && row is panel.selected
    return
  endif
  StopRead()
  panel.selected = row
  panel.snapshot = {}
  # Avoid hashing a succession of large files when holding a movement key.
  if !empty(row) && panel.preview > 0 && getfsize(row.path) >= 512 * 1024
      && indexof(getbufinfo({bufloaded: 1}), (_, info) => info.name ==# row.path) < 0
    clearmatches(panel.preview)
    popup_settext(panel.preview, ['正在读取…'])
    panel.read = timer_start(45, Read)
    return
  endif
  Read()
enddef

def Fit()
  # Single definitions and empty replies need only one result line. Leave
  # the list stationary while moving between excerpts of different lengths.
  var count = min([panel.list_height, max([1, len(panel.rows)])])
  var height = panel.excerpt_height
  if empty(panel.rows)
    height = 0
  elseif len(panel.rows) == 1 && !empty(panel.snapshot)
    height = min([height, len(panel.snapshot.lines)])
  endif
  var top = max([1, (&lines - count - (height > 0 ? height + 2 : 0) - 1) / 2])
  popup_move(panel.id, {line: top, minheight: count, maxheight: count})
  if height > 0
    popup_move(panel.preview, {line: top + count + 2, minheight: 1, maxheight: panel.excerpt_height})
    popup_show(panel.preview)
  elseif panel.preview > 0
    popup_hide(panel.preview)
  endif
enddef

def Render()
  var rows = copy(panel.all)
  for word in split(tolower(panel.query))
    filter(rows, (_, row) => stridx(row.search, word) >= 0)
  endfor
  panel.rows = rows
  var suffix = empty(panel.query) ? 'Ctrl-F 切换  Ctrl-R 刷新' : '> ' .. panel.query
  var title = printf(' %s · %s  %d/%d%s%s  %s ', TITLES[panel.kind], panel.symbol,
    len(rows), len(panel.all), panel.limited ? '+' : '',
    panel.skipped > 0 ? printf('  跳过 %d', panel.skipped) : '', suffix)
  panel.top = 1
  popup_setoptions(panel.id, {title: title, firstline: 1})
  var message = empty(panel.all) ? panel.message : '没有匹配的位置，Ctrl-U 清空筛选'
  popup_settext(panel.id, empty(rows) ? [message] : mapnew(rows, (_, row) => row.display))
  win_execute(panel.id, 'call cursor(1, 1)')
  Preview()
  Fit()
enddef

def Display(location: string): string
  # Retain the filename and both coordinates in narrow terminals. Filtering
  # still sees the entire label, including the omitted directories.
  var width = panel.width
  if strdisplaywidth(location) <= width
    return location
  endif
  var room = max([0, width - strdisplaywidth('…')])
  var tail = strcharpart(location, max([0, strchars(location) - room]))
  var excess = strdisplaywidth(tail) - room
  while excess > 0
    tail = strcharpart(tail, (excess + 1) / 2)
    excess = strdisplaywidth(tail) - room
  endwhile
  return '…' .. tail
enddef

def Failure(message: string): string
  if message =~? '-32601\|method not found\|not supported'
    return '当前语言服务不支持此查询，Ctrl-F 切换到其他类型'
  endif
  return '查询失败  ' .. strtrans(strcharpart(message, 0, 240))
enddef

def Receive(id: number, sequence: number, event: dict<any>)
  # Cancellation, timeout and reload retire the display, while the core
  # still consumes the reply so SimpleCC cannot dispatch it as a normal jump.
  if get(panel, 'id', 0) != id || sequence != panel.sequence || panel.timer < 0 || !Current()
    return
  endif
  StopTimer()
  if get(event, 'type', '') ==# 'error' || get(event, '_failed', false)
    var message = get(event, 'message', '')
    panel.message = Failure(type(message) == v:t_string ? message : 'SimpleCC')
  elseif get(event, 'type', '') !=# KINDS[panel.kind] || type(get(event, 'locations', 0)) != v:t_list
    panel.message = 'SimpleCC 返回的位置格式无效'
  else
    try
      var result = g:VimrcPeekLocations(event.locations, panel.root)
      panel.skipped = result.skipped
      panel.limited = result.limited
      panel.all = result.rows
      panel.message = '没有可预览的' .. TITLES[panel.kind]
      for row in panel.all
        var location = printf('%s:%d:%d', row.label, row.lnum, row.character + 1)
        row.display = Display(location)
        row.search = tolower(location)
      endfor
    catch
      panel.all = []
      panel.message = Failure(v:exception)
    endtry
  endif
  Render()
enddef

def Expire(timer: number)
  if !empty(panel) && timer == panel.timer && Current()
    panel.timer = -1
    panel.message = '查询超时，Ctrl-R 重试'
    Render()
  endif
enddef

def Request()
  StopTimer()
  panel.sequence += 1
  panel.all = []
  panel.skipped = 0
  panel.limited = false
  panel.message = '正在查询…  Esc 取消'
  Render()
  var timeout = get(g:, 'vimrc_peek_timeout', 8000)
  panel.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 8000, Expire)
  try
    g:VimrcPeekRequest(KINDS[panel.kind], function(Receive, [panel.id, panel.sequence]))
  catch
    StopTimer()
    panel.message = Failure(v:exception)
    Render()
  endtry
enddef

def Jump(split: bool)
  var row = Selected()
  if panel.read >= 0
    StopRead()
    Read()
  endif
  if empty(row) || empty(panel.snapshot) || row isnot panel.selected
    return
  endif
  var snapshot = panel.snapshot
  g:VimrcClosePeek()
  try
    g:VimrcPeekJump(row, snapshot, split)
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Key(id: number, key: string): bool
  if key ==# "\<Esc>" || key ==# "\<C-C>"
    popup_close(id)
  elseif !Current()
    return true
  elseif index(["\<CR>", "\<kEnter>", "\<C-V>"], key) >= 0
    Jump(key ==# "\<C-V>")
  elseif key ==# "\<C-F>" || key ==# "\<C-R>"
    if key ==# "\<C-F>"
      panel.kind = (panel.kind + 1) % len(KINDS)
      panel.query = ''
    endif
    Request()
  elseif index(["\<Down>", "\<C-N>", "\<Tab>", "\<Up>", "\<C-P>", "\<S-Tab>"], key) >= 0
    popup_filter_menu(id, index(["\<Down>", "\<C-N>", "\<Tab>"], key) >= 0 ? "\<Down>" : "\<Up>")
    Preview()
  elseif key ==# "\<Home>" || key ==# "\<End>"
    win_execute(id, key ==# "\<Home>" ? 'call cursor(1, 1)' : "call cursor(line('$'), 1)")
    Preview()
  else
    if key ==# "\<C-U>"
      panel.query = ''
    elseif key ==# "\<C-W>"
      panel.query = substitute(panel.query, '\S*\s*$', '', '')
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

def g:VimrcPeek(kind: string = ''): bool
  var index = empty(kind) ? 0 : index(KINDS, kind)
  if index < 0
    g:VimrcWarn('可预览 ' .. join(KINDS, '、'))
    return false
  elseif !has('popupwin') || !g:VimrcCanPeek()
    g:VimrcWarn('请在 SimpleCC 语言服务已就绪的本地源码中预览')
    return false
  endif
  g:VimrcClosePeek()
  var symbol = strcharpart(expand('<cword>'), 0, 24)
  panel = {source: Source(), root: g:VimrcProjectRoot('', true), kind: index, query: '',
    symbol: empty(symbol) ? '光标位置' : symbol, sequence: 0, timer: -1, read: -1, selected: {}}
  extend(panel, g:VimrcSourceWindows('vimrc_peek', 8, min([13, &lines / 2 - 2]),
    ' 输入筛选  Enter 跳转  Ctrl-V 分屏  Esc 关闭 ', Key, Close))
  Request()
  return true
enddef

def Complete(lead: string, _: string, _: number): list<string>
  return filter(copy(KINDS), (_, name) => stridx(name, lead) == 0)
enddef

command! -nargs=? -complete=customlist,Complete VimrcPeek call g:VimrcPeek(<q-args>)
augroup vimrc_peek
  autocmd!
  autocmd User SimpleRemoteDisconnected,SimpleRemoteWorkspaceChanged call g:VimrcClosePeek()
  autocmd VimResized,BufLeave,WinLeave * call g:VimrcClosePeek()
augroup END
