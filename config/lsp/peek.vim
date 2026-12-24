vim9script

import '../workbench/picker_view.vim' as View
import './peek_view.vim' as Peek

# Only a location the user accepts may move the source. Text matches and
# language-server locations share the same UTF-16 address and snapshot checks.
const KINDS = ['definition', 'references', 'implementation', 'typeDefinition']
const TITLES = {definition: '定义', references: '引用', implementation: '实现',
  typeDefinition: '类型定义', text: '项目文本'}
var panel: dict<any> = {}
# Resume by searching again. Never cache source excerpts or jump to old bytes.
var last: dict<any> = {}

def Source(): list<any>
  # Use the same canonical name that :ls and the buffer search report,
  # including when a file was opened through a directory symlink.
  return [win_getid(), bufnr(), getbufinfo(bufnr())[0].name, &filetype, b:changedtick, line('.'), col('.'), getcwd()]
enddef

def Selected(): dict<any>
  return get(panel.rows, panel.at, {})
enddef

def Address(row: dict<any>): list<any>
  return empty(row) ? [] : [row.path, row.lnum, row.character]
enddef

# Never carry a checkbox over to another occurrence at a recycled address.
def Fingerprint(row: dict<any>): string
  return string(Address(row) + [row.line_hash])
enddef

def g:VimrcCanResumePeek(root: string): bool
  return !empty(last) && last.root ==# root && g:VimrcLocalProjectSource()
enddef

def Remember()
  if panel.kind ==# 'text' && !empty(panel.all)
    var changed = empty(last) || last.root !=# panel.root
    last = {root: panel.root, needle: panel.needle, query: panel.query, address: Address(Selected()),
      excluded: copy(panel.excluded)}
    if changed && exists('#User#JVidePeekHistoryChanged')
      silent! doautocmd <nomodeline> User JVidePeekHistoryChanged
    endif
  endif
enddef

def StopRead()
  if panel.read >= 0
    timer_stop(panel.read)
    panel.read = -1
  endif
enddef

def StopRequest()
  StopRead()
  if panel.timer >= 0
    timer_stop(panel.timer)
    panel.timer = -1
  endif
  g:VimrcPeekTextCancel()
  panel.sequence += 1
enddef

def Close(id: number, _: any)
  if get(panel, 'id', 0) == id
    StopRequest()
    Remember()
    panel = {}
    View.Changed()
  endif
enddef

def g:VimrcClosePeek()
  if !empty(panel)
    popup_close(panel.id)
  endif
enddef

def Current(): bool
  if panel.source ==# Source() && g:VimrcLocalProjectSource()
    return true
  endif
  g:VimrcClosePeek()
  g:VimrcWarn('源文件、窗口或光标已变化，请重新预览')
  return false
enddef

def Read()
  panel.error = ''
  try
    panel.snapshot = g:VimrcPeekTarget(panel.selected, 64)
  catch
    panel.error = v:exception
  endtry
enddef

def DelayedRead(timer: number)
  if !empty(panel) && timer == panel.read && Current()
    panel.read = -1
    Read()
    Peek.Draw(panel, panel.hit.first)
  endif
enddef

def Move(at: number, previous: number = -1)
  panel.at = max([0, min([at, len(panel.rows) - 1])])
  var row = Selected()
  if row isnot panel.selected
    StopRead()
    panel.selected = row
    panel.snapshot = {}
    panel.scroll = 0
    panel.error = ''
    if !empty(row)
      # Avoid reading and hashing every large file during key repeat.
      if getfsize(row.path) >= 512 * 1024
          && indexof(getbufinfo({bufloaded: 1}), (_, info) => info.name ==# row.path) < 0
        panel.error = '正在读取…'
        panel.read = timer_start(45, DelayedRead)
      else
        Read()
      endif
    endif
  endif
  Peek.Draw(panel, previous)
enddef

def Scroll(line: number, delta: number)
  if empty(panel.snapshot) || line < panel.preview_top || line >= panel.preview_top + panel.preview_count
    return
  endif
  panel.scroll += delta
  Peek.Draw(panel, panel.hit.first)
enddef

# The checkboxes restrict actions, never browsing. Share the same ordered
# subset across multi-select, both list exports and replacement review.
def Recount()
  panel.checked = filter(copy(panel.rows), (_, row) => !get(row, 'excluded', false))
  panel.included = len(panel.checked)
  panel.selectable = 0
  if &modifiable && !&readonly && exists('*simplemulti#SelectRanges')
    for row in panel.checked
      if row.path ==# panel.source[2]
        if !has_key(row, 'end_character')
          panel.selectable = 0
          break
        endif
        panel.selectable += 1
      endif
    endfor
  endif
enddef

def Filter(keep: list<any> = [])
  panel.rows = copy(panel.all)
  for word in split(tolower(panel.query))
    filter(panel.rows, (_, row) => stridx(row.search, word) >= 0)
  endfor
  Recount()
  Move(empty(keep) ? 0 : indexof(panel.rows, (_, row) => Address(row) ==# keep))
enddef

def CheckedIndex(): number
  # When the focus is unchecked, prefer the next included hit, or the
  # preceding one at the end of the list.
  for i in range(panel.at, len(panel.rows) - 1)
    if !get(panel.rows[i], 'excluded', false)
      return indexof(panel.checked, (_, row) => row is panel.rows[i])
    endif
  endfor
  return panel.included - 1
enddef

def Toggle(file: bool)
  if panel.kind !=# 'text' || empty(panel.rows)
    return
  endif
  var rows = file ? filter(copy(panel.rows), (_, row) => row.path ==# panel.selected.path) : [panel.selected]
  var exclude = indexof(rows, (_, row) => !row.excluded) >= 0
  for row in rows
    if row.excluded == exclude
      continue
    endif
    row.excluded = exclude
    if exclude
      panel.excluded[Fingerprint(row)] = true
    else
      remove(panel.excluded, Fingerprint(row))
    endif
  endfor
  Recount()
  if panel.editing && !panel.overflow
    panel.message = panel.notice
  endif
  Peek.Draw(panel, panel.hit.first)
enddef

def Failure(message: string): string
  if message =~? '-32601\|method not found\|not supported'
    return '当前语言服务不支持此查询，Ctrl-F 切换到其他类型'
  endif
  return '查询失败  ' .. strtrans(strcharpart(message, 0, 240))
enddef

def Results(result: dict<any>)
  panel.skipped = result.skipped
  panel.limited = result.limited
  panel.all = result.rows
  panel.message = get(result, 'message', empty(panel.all) ? '没有可预览的' .. panel.title : '')
  var restored: dict<bool> = {}
  for row in panel.all
    row.search = tolower(printf('%s:%d:%d %s', row.label, row.lnum, row.character + 1, get(row, 'text', '')))
    if panel.kind ==# 'text'
      row.excluded = !empty(panel.excluded) && has_key(panel.excluded, Fingerprint(row))
      if row.excluded
        restored[Fingerprint(row)] = true
      endif
    endif
  endfor
  if panel.kind ==# 'text' && !empty(panel.all) && len(restored) < len(panel.excluded)
    panel.message = printf('%d 处排除已失效，请复核勾选  ', len(panel.excluded) - len(restored)) .. panel.message
    panel.excluded = restored
  endif
  Filter(panel.keep)
enddef

def Receive(id: number, sequence: number, event: dict<any>)
  # The LSP transport still consumes abandoned replies. Neither an abandoned
  # lookup nor a cancelled text job can repaint a later panel.
  if get(panel, 'id', 0) != id || sequence != panel.sequence || !Current()
    return
  endif
  if panel.kind ==# 'text'
    Results(event)
    return
  endif
  if panel.timer < 0
    return
  endif
  timer_stop(panel.timer)
  panel.timer = -1
  if get(event, 'type', '') ==# 'error' || get(event, '_failed', false)
    var message = get(event, 'message', '')
    panel.message = Failure(type(message) == v:t_string ? message : 'SimpleCC')
  elseif get(event, 'type', '') !=# panel.kind || type(get(event, 'locations', 0)) != v:t_list
    panel.message = 'SimpleCC 返回的位置格式无效'
  else
    try
      Results(g:VimrcPeekLocations(event.locations, panel.root))
      return
    catch
      panel.all = []
      panel.message = Failure(v:exception)
    endtry
  endif
  Filter()
enddef

def Expire(timer: number)
  if !empty(panel) && timer == panel.timer && Current()
    panel.timer = -1
    panel.message = '查询超时，Ctrl-R 重试'
    Filter()
  endif
enddef

def Request(kind: string, keep: list<any> = [])
  StopRequest()
  if kind !=# panel.kind
    Remember()
    panel.query = ''
  endif
  panel.kind = kind
  panel.title = TITLES[kind]
  panel.semantic_title = kind !=# 'text' || g:VimrcCanPeek() ? TITLES[panel.semantic] : ''
  if kind ==# 'text' && panel.needle !=# panel.word && !empty(panel.semantic_title)
    panel.semantic_title = '光标' .. panel.semantic_title
  endif
  var symbol = kind ==# 'text' ? panel.needle : panel.word
  panel.symbol = empty(symbol) ? '光标位置' : strtrans(strcharpart(symbol, 0, 64))
  panel.keep = keep
  panel.all = []
  panel.skipped = 0
  panel.limited = false
  panel.message = '正在查询…  Esc 取消'
  Filter()
  var Callback = function(Receive, [panel.id, panel.sequence])
  try
    if kind ==# 'text'
      g:VimrcPeekTextRequest(panel.needle, panel.root, Callback)
    else
      var timeout = get(g:, 'vimrc_peek_timeout', 8000)
      panel.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 8000, Expire)
      g:VimrcPeekRequest(kind, Callback)
    endif
  catch
    StopRequest()
    panel.message = Failure(v:exception)
    Filter()
  endtry
enddef

def Jump(split: bool)
  var row = Selected()
  if panel.read >= 0
    StopRead()
    Read()
    Peek.Draw(panel, panel.hit.first)
  endif
  if empty(row) || empty(panel.snapshot) || row isnot panel.selected
    return
  endif
  var snapshot = panel.snapshot
  var source = panel.source
  g:VimrcClosePeek()
  if source ==# Source()
    g:VimrcPeekJump(row, snapshot, split)
  endif
enddef

def Switch(text: bool)
  if panel.kind ==# 'text'
    if !g:VimrcCanPeek()
      if empty(panel.message)
        panel.message = '语言服务未就绪，当前为项目文本匹配'
        Peek.Draw(panel, panel.hit.first)
      endif
      return
    endif
    Request(panel.semantic)
  elseif text
    panel.semantic = panel.kind
    Request('text')
  else
    Request(KINDS[(index(KINDS, panel.kind) + 1) % len(KINDS)])
  endif
enddef

def NextFile(direction: number)
  var count = len(panel.rows)
  for i in range(1, count)
    var next = (panel.at + direction * i + count) % count
    if panel.rows[next].path !=# panel.selected.path
      Move(next)
      break
    endif
  endfor
enddef

def Checkbox(event: string): bool
  if get(panel, 'toggle_width', 0) == 0 || event !=# "\<LeftMouse>"
    return false
  endif
  var mouse = getmousepos()
  var hit = panel.hit
  var offset = mouse.line - hit.top
  if mouse.winid != panel.id || offset < 0 || offset >= hit.count
      || mouse.column < 1 || mouse.column > panel.toggle_width
    return false
  endif
  if hit.first + offset != hit.at
    Move(hit.first + offset, hit.first)
  endif
  Toggle(false)
  return true
enddef

def g:VimrcPeekReplaceWarning(message: string): bool
  if !get(panel, 'editing', false)
    return false
  endif
  panel.message = message
  Peek.Draw(panel, panel.hit.first)
  return true
enddef

def Input(key: string)
  var value = panel.editing ? panel.replacement : panel.query
  if key ==# "\<C-U>"
    value = ''
  elseif key ==# "\<C-W>"
    value = substitute(value, '\S*\s*$', '', '')
  elseif index(["\<BS>", "\<C-H>", "\<Del>"], key) >= 0
    value = strcharpart(value, 0, max([0, strchars(value, true) - 1]), true)
  elseif key =~# '^[[:print:]]$' && (panel.editing || strchars(value) < 128)
    if panel.editing && (panel.overflow || strlen(value .. key) > 512)
      if !panel.overflow
        panel.overflow = true
        g:VimrcPeekReplaceWarning('替换内容超过 512 字节，请退格或按 Ctrl-U 重新输入')
      endif
      return
    endif
    value ..= key
  else
    return
  endif
  if panel.editing
    panel.message = panel.notice
    panel.overflow = false
    panel.replacement = value
    Peek.Draw(panel, panel.hit.first)
  else
    panel.query = value
    Filter()
  endif
enddef

def Replacement()
  if panel.kind !=# 'text' || panel.included == 0
    return
  endif
  panel.editing = true
  panel.notice = panel.message
  panel.overflow = false
  if panel.selected.excluded
    var next = panel.checked[CheckedIndex()]
    Move(indexof(panel.rows, (_, row) => row is next))
  else
    Peek.Draw(panel, panel.hit.first)
  endif
enddef

def Key(id: number, event: string): bool
  if get(panel, 'id', -1) != id
    return true
  endif
  if (event ==# "\<Esc>" && !panel.editing) || event ==# "\<C-C>"
    popup_close(id)
    return true
  elseif !Current()
    return true
  endif
  try
    if Checkbox(event)
      return true
    endif
    var key = View.Pointer(panel, event, Move, Scroll)
    if key ==# "\<C-X>" || key ==# "\<C-B>"
      Toggle(key ==# "\<C-B>")
    elseif key ==# "\<C-D>" || key ==# "\<C-Y>"
      Scroll(panel.preview_top, (key ==# "\<C-D>" ? 1 : -1) * max([1, panel.preview_count / 2]))
    elseif key ==# "\<C-J>" || key ==# "\<C-K>"
      NextFile(key ==# "\<C-J>" ? 1 : -1)
    elseif index(["\<Down>", "\<C-N>", "\<Tab>", "\<Up>", "\<C-P>", "\<S-Tab>"], key) >= 0
      var delta = index(["\<Down>", "\<C-N>", "\<Tab>"], key) >= 0 ? 1 : -1
      var count = max([1, len(panel.rows)])
      Move((panel.at + delta + count) % count)
    elseif index(["\<Home>", "\<End>", "\<PageUp>", "\<PageDown>"], key) >= 0
      var step = max([1, panel.list_height - 1])
      Move(key ==# "\<Home>" ? 0 : key ==# "\<End>" ? len(panel.rows) - 1
        : panel.at + (key ==# "\<PageUp>" ? -step : step))
    elseif panel.editing
      if key ==# "\<Esc>"
        panel.editing = false
        panel.message = panel.notice
        panel.replacement = ''
        Peek.Draw(panel, panel.hit.first)
      elseif index(["\<CR>", "\<kEnter>"], event) >= 0
        # A double-click in the results is never a confirmation.
        if !panel.overflow && panel.included > 0
          g:VimrcReplaceFromPeek(panel.root, panel.needle, panel.replacement, panel.checked)
        elseif !panel.overflow
          g:VimrcPeekReplaceWarning('请先勾选要替换的匹配')
        endif
      else
        Input(key)
      endif
    elseif key ==# "\<C-E>"
      Replacement()
    elseif index(["\<CR>", "\<kEnter>", "\<C-V>"], key) >= 0
      Jump(key ==# "\<C-V>")
    elseif key ==# "\<C-A>"
      if panel.selectable > 0 && g:VimrcPeekSelect(panel.checked, CheckedIndex())
        g:VimrcClosePeek()
      endif
    elseif key ==# "\<C-Q>" || key ==# "\<C-L>"
      var title = panel.title .. ' · ' .. panel.symbol .. (empty(panel.query) ? '' : ' / ' .. panel.query)
      if panel.included > 0 && g:VimrcPeekExport(panel.checked, title, key ==# "\<C-L>", CheckedIndex()) > 0
        g:VimrcClosePeek()
      endif
    elseif key ==# "\<C-F>" || key ==# "\<C-T>"
      Switch(key ==# "\<C-T>")
    elseif key ==# "\<C-R>" || key ==# "\<C-G>"
      Request(panel.kind, Address(Selected()))
    else
      Input(key)
    endif
  catch
    g:VimrcClosePeek()
    g:VimrcWarn(v:exception)
  endtry
  return true
enddef

def Open(kind: string, needle: string, resume: bool = false): bool
  if !has('popupwin') || !g:VimrcLocalProjectSource()
    g:VimrcWarn('请在本地项目源码中预览')
    return false
  endif
  var root = g:VimrcProjectRoot('', true)
  g:JVideCloseCalls()
  g:VimrcClosePeek()
  if resume && (empty(last) || root !=# last.root || !empty(needle))
    g:VimrcWarn('请在上次搜索的项目中执行 :JVidePeek!，无需附加搜索词')
    return false
  endif
  var word = expand('<cword>')
  var literal = resume ? last.needle : empty(needle) ? word : needle
  if kind ==# 'text' && (empty(literal) || strlen(literal) > 512 || literal =~# '[\r\n]')
    g:VimrcWarn('请指定不超过 512 字节的单行搜索词')
    return false
  endif
  var width = View.Width(108)
  var id = View.Open('vimrc_peek', width, Key, Close)
  if id <= 0
    return false
  endif
  panel = {id: id, width: width, root: root, source: Source(), word: word, needle: literal,
    kind: kind, semantic: 'references', query: resume ? last.query : '', sequence: 0,
    excluded: resume ? copy(last.excluded) : {}, editing: false, replacement: '',
    timer: -1, read: -1, selected: {}, rows: [], at: 0}
  try
    Request(kind, resume ? last.address : [])
  catch
    g:VimrcClosePeek()
    g:VimrcWarn(v:exception)
    return false
  endtry
  return true
enddef

def g:JVidePeek(needle: string = '', resume: bool = false): bool
  return Open('text', needle, resume)
enddef

def g:VimrcPeek(kind: string = ''): bool
  var lookup = empty(kind) ? 'definition' : kind
  if index(KINDS, lookup) < 0
    g:VimrcWarn('可预览 ' .. join(KINDS, '、'))
    return false
  elseif !g:VimrcCanPeek()
    # A text match is never a claim that the target defines a symbol.
    if lookup ==# 'references'
      return g:JVidePeek()
    endif
    g:VimrcWarn('请在 SimpleCC 语言服务已就绪的本地源码中预览')
    return false
  endif
  return Open(lookup, '')
enddef

def g:JVidePeekVisual()
  execute "normal! \<Esc>"
  var kind = visualmode()
  if line("'<") != line("'>") || (kind !=# 'v' && kind !=# 'V') || !exists('*getregion')
    g:VimrcWarn('请在支持 getregion() 的 Vim 中选取单行文字')
    return
  endif
  var text = call('getregion', [getpos("'<"), getpos("'>"),
    {type: kind, exclusive: &selection ==# 'exclusive'}])
  if len(text) == 1 && !empty(text[0])
    g:JVidePeek(text[0])
  endif
enddef

def Complete(lead: string, _: string, _: number): list<string>
  return filter(copy(KINDS), (_, name) => stridx(name, lead) == 0)
enddef

command! -bang -nargs=* JVidePeek call g:JVidePeek(<q-args>, <bang>0 ? true : false)
command! -nargs=? -complete=customlist,Complete VimrcPeek call g:VimrcPeek(<q-args>)
augroup vimrc_peek
  autocmd!
  autocmd User SimpleRemoteDisconnected,SimpleRemoteWorkspaceChanged call g:VimrcClosePeek()
  autocmd VimResized,BufLeave,WinLeave * call g:VimrcClosePeek()
augroup END
