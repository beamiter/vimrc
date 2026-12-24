vim9script

import '../workbench/picker_view.vim' as View
import './call_view.vim' as Calls

# One popup owns a stack of caller/callee pages. Keep the exact server
# item for expansion, not the symbol name or the cursor in the excerpt.
var panel: dict<any> = {}
var serial = 0
var timer = -1
var reader = -1

def Source(): list<any>
  return [win_getid(), bufnr(), getbufinfo(bufnr())[0].name, &filetype, b:changedtick,
    line('.'), col('.'), getcwd()]
enddef

def StopRead()
  if reader >= 0
    timer_stop(reader)
    reader = -1
  endif
enddef

def Retire()
  serial += 1
  StopRead()
  if timer >= 0
    timer_stop(timer)
    timer = -1
  endif
enddef

def Closed(id: number, _: any)
  if get(panel, 'id', -1) == id
    Retire()
    panel = {}
    View.Changed()
  endif
enddef

def g:JVideCloseCalls()
  if !empty(panel)
    var id = panel.id
    popup_close(id)
    # An external popup_clear() removes the window without calling Closed.
    if !empty(panel)
      Closed(id, 0)
    endif
  endif
enddef

def Current(): bool
  if empty(popup_getpos(panel.id))
    Closed(panel.id, 0)
    return false
  endif
  if panel.source ==# Source() && g:VimrcLocalProjectSource()
    return true
  endif
  g:JVideCloseCalls()
  g:VimrcWarn('源文件或光标已变化，请重新查询调用关系')
  return false
enddef

def Row(): dict<any>
  return get(panel.rows, panel.at, {})
enddef

def Address(row: dict<any>): list<any>
  return empty(row) ? [] : [row.path, row.lnum, row.character, row.name]
enddef

def Location(row: dict<any>): dict<any>
  return empty(row) || panel.definition || empty(row.sites) ? row : row.sites[panel.site]
enddef

def Read()
  panel.error = ''
  try
    panel.snapshot = g:VimrcPeekTarget(panel.target, 64)
  catch
    panel.error = v:exception
  endtry
enddef

def DelayedRead(id: number)
  if id == reader && Current()
    reader = -1
    Read()
    Calls.Draw(panel, panel.hit.first)
  endif
enddef

def Move(at: number, previous: number = -1, site: number = 0)
  panel.at = max([0, min([at, len(panel.rows) - 1])])
  var row = Row()
  panel.site = max([0, min([site, len(get(row, 'sites', [])) - 1])])
  var target = Location(row)
  if target isnot panel.target
    StopRead()
    panel.target = target
    panel.snapshot = {}
    panel.scroll = 0
    panel.error = ''
    if !empty(target)
      if getfsize(target.path) >= 512 * 1024
          && indexof(getbufinfo({bufloaded: 1}), (_, info) => info.name ==# target.path) < 0
        panel.error = '正在读取…'
        reader = timer_start(45, DelayedRead)
      else
        Read()
      endif
    endif
  endif
  Calls.Draw(panel, previous)
enddef

def Scroll(line: number, delta: number)
  if !empty(panel.snapshot) && line >= panel.preview_top && line < panel.preview_top + panel.preview_count
    panel.scroll += delta
    Calls.Draw(panel, panel.hit.first)
  endif
enddef

def Filter()
  panel.rows = copy(panel.all)
  for word in split(tolower(panel.query))
    filter(panel.rows, (_, row) => stridx(row.search, word) >= 0)
  endfor
  panel.message = !empty(panel.all) && empty(panel.rows) ? '没有匹配的符号，Ctrl-U 清空筛选' : panel.notice
  var at = empty(panel.keep) ? -1 : indexof(panel.rows, (_, row) => Address(row) ==# panel.keep)
  Move(at, -1, at < 0 ? 0 : panel.keep_site)
enddef

def Failure(message: string)
  panel.notice = '查询失败  ' .. strtrans(strcharpart(message, 0, 160)) .. '  Ctrl-R 重试'
  Filter()
enddef

def Expired(id: number)
  if timer == id && Current()
    Retire()
    Failure('语言服务超时')
  endif
enddef

def Receive(ticket: number, kind: string, event: dict<any>)
  if ticket != serial || empty(panel) || !Current()
    return
  endif
  Retire()
  try
    if get(event, '_failed', false) || get(event, 'type', '') ==# 'error'
      Failure(get(event, 'message', 'SimpleCC'))
      return
    endif
    var result = g:JVideCallTargets(kind, panel.node, event, panel.root)
    if kind ==# 'prepare' && len(result.rows) == 1
      panel.node = result.rows[0]
      panel.trail = [panel.node.name]
      Request()
      return
    endif
    panel.all = result.rows
    panel.skipped = result.skipped
    panel.limited = result.limited
    panel.notice = ''
    if empty(panel.all)
      panel.notice = panel.roots ? '光标处没有可查询的符号'
        : panel.direction ==# 'incoming' ? '没有找到调用者' : '没有找到被调用者'
    endif
    for row in panel.all
      row.search = tolower(join([row.name, row.detail, row.kind, row.label]))
    endfor
    Filter()
  catch
    Failure(v:exception)
  endtry
enddef

def Request()
  Retire()
  panel.all = []
  panel.roots = empty(panel.node)
  var kind = panel.roots ? 'prepare' : panel.direction
  panel.skipped = 0
  panel.limited = false
  panel.notice = '正在查询调用关系…  Esc 取消'
  Filter()
  var timeout = get(g:, 'vimrc_peek_timeout', 8000)
  timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 8000, Expired)
  try
    g:JVideCallRequest(kind, panel.node, function(Receive, [serial, kind]))
  catch
    Retire()
    Failure(v:exception)
  endtry
enddef

def Page(id: number, width: number, root: string, direction: string, node: dict<any>,
    parent: dict<any> = {}): dict<any>
  var trail = get(parent, 'trail', []) + (empty(node) ? [] : [node.name])
  return {id: id, width: width, root: root, source: Source(), direction: direction, node: node,
    parent: parent, trail: trail, query: '', at: 0, site: 0, definition: false, target: {},
    snapshot: {}, error: '', scroll: 0, keep: [], keep_site: 0}
enddef

def Expand()
  var node = Row()
  if empty(node)
    return
  endif
  if empty(node.raw)
    panel.message = '请更新 JVide 后端以继续查看下一级调用'
  elseif len(panel.trail) >= 16
    panel.message = '已到 16 层，按 ← 返回或回车跳转'
  else
    var ancestor = panel
    while !empty(ancestor)
      if Address(node) ==# Address(ancestor.node) && panel.direction ==# ancestor.direction
        panel.message = '调用链中已有此符号，按 ← 返回或 Ctrl-T 切换方向'
        Calls.Draw(panel, panel.hit.first)
        return
      endif
      ancestor = ancestor.parent
    endwhile
    panel = Page(panel.id, panel.width, panel.root, panel.direction, node, panel)
    Request()
    return
  endif
  Calls.Draw(panel, panel.hit.first)
enddef

def Back()
  if !empty(panel.parent)
    Retire()
    panel = panel.parent
    # Read the excerpt again. An old snapshot cannot authorize a later jump.
    var scroll = panel.scroll
    panel.target = {}
    Move(panel.at, panel.hit.first, panel.site)
    if scroll != 0
      panel.scroll = scroll
      Calls.Draw(panel, panel.hit.first)
    endif
  endif
enddef

def Jump(split: bool)
  if reader >= 0
    StopRead()
    Read()
    Calls.Draw(panel, panel.hit.first)
  endif
  if empty(panel.snapshot)
    return
  endif
  var target = panel.target
  var snapshot = panel.snapshot
  var source = panel.source
  g:JVideCloseCalls()
  if source ==# Source()
    g:VimrcPeekJump(target, snapshot, split)
  endif
enddef

def Export(local: bool)
  if empty(panel.rows)
    return
  endif
  var positions: list<dict<any>> = []
  var selected = 0
  for row in panel.rows
    if row is Row()
      selected = len(positions) + (panel.definition ? 0 : panel.site)
    endif
    extend(positions, panel.definition || empty(row.sites) ? [row] : row.sites)
  endfor
  var title = (panel.direction ==# 'incoming' ? '调用者' : '被调用者') .. ' · ' .. join(panel.trail, ' / ')
  if g:VimrcPeekExport(positions, title, local, selected) > 0
    g:JVideCloseCalls()
  endif
enddef

def Input(key: string)
  if key ==# "\<C-U>"
    panel.query = ''
  elseif key ==# "\<C-W>"
    panel.query = substitute(panel.query, '\S*\s*$', '', '')
  elseif index(["\<BS>", "\<C-H>", "\<Del>"], key) >= 0
    panel.query = strcharpart(panel.query, 0, max([0, strchars(panel.query, true) - 1]), true)
  elseif key =~# '^[[:print:]]$' && strchars(panel.query) < 128
    panel.query ..= key
  else
    return
  endif
  panel.keep = []
  Filter()
enddef

def Key(id: number, event: string): bool
  if get(panel, 'id', -1) != id
    return true
  endif
  if event ==# "\<Esc>" || event ==# "\<C-C>"
    popup_close(id)
    return true
  elseif !Current()
    return true
  endif
  try
    var key = View.Pointer(panel, event, Move, Scroll)
    var enter = index(["\<CR>", "\<kEnter>"], key) >= 0
    if key ==# "\<Right>" || key ==# "\<Tab>" || (enter && panel.roots)
      Expand()
    elseif key ==# "\<Left>" || key ==# "\<C-O>"
      Back()
    elseif enter || key ==# "\<C-V>"
      Jump(key ==# "\<C-V>")
    elseif key ==# "\<C-T>"
      panel.direction = panel.direction ==# 'incoming' ? 'outgoing' : 'incoming'
      if !panel.roots
        panel.query = ''
        panel.keep = []
        panel.definition = false
        Request()
      else
        Calls.Draw(panel, panel.hit.first)
      endif
    elseif key ==# "\<C-R>"
      panel.keep = Address(Row())
      panel.keep_site = panel.site
      Request()
    elseif key ==# "\<C-Q>" || key ==# "\<C-L>"
      Export(key ==# "\<C-L>")
    elseif key ==# "\<C-F>" && !panel.roots && !empty(Row())
      panel.definition = !panel.definition
      Move(panel.at, panel.hit.first, panel.site)
    elseif key ==# "\<C-J>" || key ==# "\<C-K>"
      var n = len(get(Row(), 'sites', []))
      if n > 0
        panel.definition = false
        Move(panel.at, panel.hit.first, (panel.site + n + (key ==# "\<C-J>" ? 1 : -1)) % n)
      endif
    elseif key ==# "\<C-D>" || key ==# "\<C-Y>"
      Scroll(panel.preview_top, (key ==# "\<C-D>" ? 1 : -1) * max([1, panel.preview_count / 2]))
    elseif index(["\<Down>", "\<C-N>", "\<Up>", "\<C-P>", "\<S-Tab>"], key) >= 0
      var delta = index(["\<Down>", "\<C-N>"], key) >= 0 ? 1 : -1
      var count = max([1, len(panel.rows)])
      Move((panel.at + delta + count) % count)
    elseif index(["\<Home>", "\<End>", "\<PageUp>", "\<PageDown>"], key) >= 0
      var step = max([1, panel.list_height - 1])
      Move(key ==# "\<Home>" ? 0 : key ==# "\<End>" ? len(panel.rows) - 1
        : panel.at + (key ==# "\<PageUp>" ? -step : step))
    else
      Input(key)
    endif
  catch
    g:JVideCloseCalls()
    g:VimrcWarn(v:exception)
  endtry
  return true
enddef

def g:JVideCalls(direction: string = 'incoming'): bool
  if index(['incoming', 'outgoing'], direction) < 0
    g:VimrcWarn('可查询 incoming 或 outgoing')
    return false
  elseif !g:JVideCanCalls()
    # The original leader keys also work without workbench integration
    # and on older servers that only have the one-level list.
    var command = direction ==# 'incoming' ? 'SimpleCCIncomingCalls' : 'SimpleCCOutgoingCalls'
    if exists(':' .. command) == 2
      execute command
      return true
    endif
    g:VimrcWarn('请在支持调用层次的 SimpleCC 语言服务就绪后查询')
    return false
  endif
  var root = g:VimrcProjectRoot('', true)
  g:VimrcClosePeek()
  g:JVideCloseCalls()
  var width = View.Width(108)
  var id = View.Open('jvide_calls', width, Key, Closed)
  if id <= 0
    return false
  endif
  panel = Page(id, width, root, direction, {})
  try
    Request()
  catch
    g:JVideCloseCalls()
    g:VimrcWarn(v:exception)
    return false
  endtry
  return true
enddef

def Complete(lead: string, _: string, _: number): list<string>
  return filter(['incoming', 'outgoing'], (_, name) => stridx(name, lead) == 0)
enddef

command! -nargs=? -complete=customlist,Complete JVideCalls call g:JVideCalls(<f-args>)
augroup jvide_calls
  autocmd!
  autocmd User SimpleRemoteDisconnected,SimpleRemoteWorkspaceChanged call g:JVideCloseCalls()
  autocmd VimResized,BufLeave,WinLeave * call g:JVideCloseCalls()
augroup END
