vim9script

import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card
import './variables.vim' as Locals

# No auxiliary buffer or layout changes while stepping. The popup holds a
# snapshot of the rows the user actually saw, including their stop generation.
var panel: dict<any> = {}
const TABS = ['locals', 'stack', 'output']
const LABELS = {locals: '变量', stack: '调用栈', output: '输出'}
const NAV = {
  n: 'next', i: 'into', o: 'out', c: 'continue', p: 'pause', x: 'stop',
  b: 'breakpoint', f: 'file', t: 'test',
}

export def Visible(): bool
  return !empty(panel)
enddef

def Closed(id: number, _: any)
  if id == get(panel, 'id', 0)
    panel = {}
    View.Changed()
  endif
enddef

export def Close()
  if Visible()
    popup_close(panel.id)
  endif
enddef

def Shortcuts(state: dict<any>, width: number): string
  var hints = state.phase ==# 'paused'
      ? ['n 单步', 'i 进入', 'o 跳出', 'c 继续', 'x 停止', 'Tab 切换']
      : state.phase ==# 'running' ? ['p 暂停', 'x 停止', 'Tab 切换']
      : state.phase ==# 'starting' ? ['x 停止']
      : ['b 断点', 'f 调试文件', 't 调试测试', 'Tab 切换']
  while !empty(hints) && strwidth(join(hints + ['Esc 关闭'], '  ')) > width
    remove(hints, -1)
  endwhile
  return join(hints + ['Esc 关闭'], '  ')
enddef

def Content(s: dict<any>): list<dict<any>>
  var result: list<dict<any>> = []
  if panel.tab ==# 'locals'
    return empty(panel.detail) ? Locals.Rows(s) : Locals.Detail(panel.detail, panel.width)
  elseif panel.tab ==# 'stack'
    for [i, frame] in items(s.frames)
      var site = empty(frame.file) ? '外部' : strtrans(fnamemodify(frame.file, ':t')) .. ':' .. frame.line
      add(result, {left: (i == s.frame ? '▶ ' : '  ') .. frame.name, right: site, frame: i})
    endfor
  else
    for line in s.output
      add(result, {left: line, right: ''})
    endfor
  endif
  return result
enddef

def Draw(pos: number, previous: number = -1)
  var s = panel.state
  var width = panel.width
  var height = max([3, &lines - 4])
  var rows: list<dict<any>> = []
  var heading = get({idle: '就绪', starting: '启动中', paused: '已暂停', running: '运行中',
    failed: '失败', done: '已完成', stopped: '已停止', stopping: '停止中'}, s.phase, s.phase)
  if s.phase ==# 'paused'
    var reason = get({breakpoint: '断点', step: '单步', exception: '异常', entry: '入口'}, s.reason, '')
    if !empty(reason)
      heading ..= ' · ' .. reason
    endif
  endif
  var status = s.phase ==# 'failed' ? 'VimrcInspectorError' : s.phase ==# 'done' ? 'MoreMsg' : 'Title'
  add(rows, View.Line(View.Aligned('Debug   ' .. s.name, heading, width), status))
  var frame = get(s.frames, s.frame, {})
  if !empty(frame) && height >= 8
    var site = empty(frame.file) ? '' : strtrans(fnamemodify(frame.file, ':t')) .. ':' .. frame.line
    add(rows, View.Line(View.Aligned('▶ ' .. frame.name, site, width), 'Identifier'))
    if s.phase ==# 'paused' && frame.file ==# expand('%:p') && !&modified
        && frame.line <= line('$') && height >= 11 && width >= 25
      View.Excerpt(rows, width, 3, {lnum: frame.line, column: frame.column}, false)
    endif
  endif
  if !empty(s.note) && len(rows) + 4 < height
    add(rows, View.Line(Card.Clip(s.note, width), s.phase ==# 'failed' ? 'VimrcInspectorError' : 'WarningMsg'))
  endif
  var count = len(panel.entries)
  panel.at = max([0, min([pos, count - 1])])
  if len(rows) + 3 < height
    var tabs = join(mapnew(TABS, (_, key) => key ==# panel.tab ? '[' .. LABELS[key] .. ']' : LABELS[key]), '   ')
    var detail = !empty(panel.detail) ? 'h 返回'
      : panel.tab ==# 'locals' && !empty(s.trail) ? 'h 返回 · ' .. s.trail[-1].name
      : panel.tab ==# 'locals' && count > 0 ? 'w 置顶 · d 详情'
      : panel.tab ==# 'output' ? '输出 ' .. count : 'Enter 查看'
    add(rows, View.Line(View.Aligned(tabs, Card.Clip(detail, width / 2), width), 'Type'))
  endif
  var size = max([1, min([11, height - len(rows) - 1])])
  var first = View.First(panel.at, count, size, previous)
  var top = len(rows) + 1
  var cursor = top
  if count == 0
    var prompt = s.waiting ? '正在读取…' : s.phase ==# 'paused' ? '暂无数据'
      : panel.tab ==# 'output' ? '暂无输出' : '在 Python 源码中按 b 设置断点'
    add(rows, View.Line(Card.Clip(prompt, width), 'Comment'))
  else
    for i in range(first, min([count - 1, first + size - 1]))
      var item = panel.entries[i]
      var tail = Card.Clip(item.right, width / 3)
      var text = empty(tail) ? Card.Clip(item.left, width) : View.Aligned(item.left, tail, width)
      if i == panel.at
        cursor = len(rows) + 1
        add(rows, View.Line(View.Pad(text, width), 'PmenuSel'))
      else
        var row = View.Line(text)
        if get(item, 'pin', false)
          View.Mark(row, 'Title', 1, strlen('★'))
        endif
        if get(item, 'changed', false) && !empty(tail) && strridx(text, tail) >= 0
          View.Mark(row, 'MoreMsg', strridx(text, tail) + 1)
        endif
        add(rows, row)
      endif
    endfor
  endif
  add(rows, View.Line(Shortcuts(s, width), 'Type'))
  View.Draw(panel, rows, cursor, first, top, min([count, size]))
enddef

def Fill(tab: string, keep: bool)
  var previous = panel.at
  var bottom = previous == len(panel.entries) - 1
  if tab !=# panel.tab
    panel.detail = {}
  endif
  panel.tab = tab
  panel.entries = Content(panel.state)
  Draw(tab ==# 'output' && (!keep || bottom) ? len(panel.entries) - 1
    : keep ? previous : tab ==# 'stack' ? panel.state.frame : 0)
enddef

export def SelectName(name: string)
  if Visible()
    var pos = indexof(panel.entries, (_, item) => get(item, 'name', '') ==# name)
    if pos >= 0
      Draw(pos)
    endif
  endif
enddef

def Key(id: number, event: string): bool
  if id != get(panel, 'id', -1)
    return true
  endif
  var key = View.Pointer(panel, event, Draw)
  if index(["\<Esc>", "\<C-C>", 'q'], key) >= 0
    Close()
  elseif index(['j', "\<Down>", "\<C-N>", 'k', "\<Up>", "\<C-P>"], key) >= 0
    Draw(panel.at + (index(['j', "\<Down>", "\<C-N>"], key) >= 0 ? 1 : -1))
  elseif key ==# "\<Home>" || key ==# "\<End>"
    Draw(key ==# "\<Home>" ? 0 : len(panel.entries) - 1)
  elseif key ==# "\<PageDown>" || key ==# "\<PageUp>"
    Draw(panel.at + (key ==# "\<PageDown>" ? 8 : -8))
  elseif key ==# "\<Tab>" || key ==# "\<S-Tab>"
    Fill(TABS[(index(TABS, panel.tab) + (key ==# "\<Tab>" ? 1 : 2)) % 3], false)
  elseif key ==# 's' || key ==# 'v' || key ==# "\<C-L>"
    Fill(key ==# 's' ? 'stack' : key ==# 'v' ? 'locals' : 'output', false)
  elseif key ==# 'h' || key ==# "\<Left>" || key ==# "\<BS>"
    if !empty(panel.detail)
      var name = panel.detail.name
      panel.detail = {}
      Fill('locals', false)
      SelectName(name)
    elseif panel.tab ==# 'locals' && !empty(panel.state.trail)
      g:JVideDebugSelect(panel.state.epoch, 'up', {})
    endif
  elseif key ==# 'w' && panel.tab ==# 'locals' && empty(panel.state.trail) && empty(panel.detail)
    var item = get(panel.entries, panel.at, {})
    if has_key(item, 'name')
      g:JVideDebugSelect(panel.state.epoch, 'pin', item)
    endif
  elseif index(["\<CR>", "\<kEnter>", 'l', "\<Right>", 'd'], key) >= 0
    var item = get(panel.entries, panel.at, {})
    if panel.tab ==# 'stack' && has_key(item, 'frame') && key !=# 'd'
      g:JVideDebugSelect(panel.state.epoch, 'frame', item)
    elseif panel.tab ==# 'locals' && has_key(item, 'data') && (key ==# 'd' || item.ref == 0)
      panel.detail = item.data
      Fill('locals', false)
    elseif panel.tab ==# 'locals' && get(item, 'ref', 0) > 0
      g:JVideDebugSelect(panel.state.epoch, 'expand', item)
    endif
  elseif has_key(NAV, key)
    var cmd = NAV[key]
    if index(['file', 'test', 'breakpoint'], cmd) >= 0
      Close()
    endif
    g:JVideDebug(cmd)
  endif
  return true
enddef

export def Render(state: dict<any>, tab: string = '', reveal: bool = false)
  if reveal && !Visible()
    if !has('popupwin') || pumvisible() || !empty(filter(popup_list(),
        (_, id) => has_key(popup_getoptions(id), 'filter') && get(popup_getpos(id), 'visible', 0)))
      return
    endif
    # Leave the beginning of the active source line visible on a desktop
    # pane. Narrow views get the full-width card and the same source excerpt.
    var side = &columns >= 88
    var width = side ? min([68, max([48, &columns / 2])]) : View.Width(70)
    var id = View.Open('jvide_debug', width, Key, Closed)
    if id <= 0
      return
    endif
    if side
      popup_move(id, {line: 2, col: &columns - width - 4})
    endif
    panel = {id: id, width: width, at: 0, tab: 'locals', entries: [], detail: {}}
  endif
  if !Visible()
    return
  endif
  var keep = empty(tab) && has_key(panel, 'state') && panel.state.epoch == state.epoch
  if !keep
    panel.detail = {}
  endif
  setwinvar(panel.id, 'jvide_debug_epoch', state.epoch)
  panel.state = state
  Fill(empty(tab) ? panel.tab : tab, keep)
enddef
