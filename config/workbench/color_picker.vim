vim9script

import './picker_view.vim' as View
import '../core/color_text.vim' as Color
import '../core/color_paint.vim' as Paint

const FORMATS = ['#', '0x', 'rgb', 'hsl']
const SLIDERS = 4
const OUTPUTS = 9
const PREFIX = 9
var panel: dict<any> = {}

def Output(index: number): string
  var old = panel.token
  var same = FORMATS[index] ==# old.kind
  if same && panel.rgba == old.rgba
    return old.text
  endif
  return Color.Format(panel.rgba, FORMATS[index], same ? old.text : '', panel.order)
enddef

def Swatch(row: dict<any>, name: string, rgb: list<number>, col: number, length: number)
  var group = 'JVideColorPick' .. name
  var buf = winbufnr(panel.id)
  if get(panel.cache, group, []) != rgb
    Paint.Paint(group, rgb)
    panel.dirty = true
    if !has_key(panel.cache, group)
      prop_type_add(group, {bufnr: buf, highlight: group, combine: false})
    endif
    panel.cache[group] = rgb
  endif
  add(row.props, {type: group, col: col, length: length})
enddef

def Slider(i: number): dict<any>
  var value = panel.rgba[i]
  var length = panel.width - PREFIX
  var pos = (value * (length - 1) + 127) / 255
  var lead = printf('%s %s  %3d ', panel.channel == i ? '>' : ' ', 'RGBA'[i], value)
  var row = View.Line(lead .. repeat(' ', pos) .. '|' .. repeat(' ', length - pos - 1))
  View.Mark(row, panel.channel == i ? 'Title' : 'Identifier', 1, PREFIX)
  for x in range(length)
    var rgb = copy(panel.rgba)
    rgb[i] = (x * 255 + (length - 1) / 2) / (length - 1)
    var chip = i == 3 ? Color.Blend(rgb, (x / 2) % 2 == 0 ? [54, 58, 68] : [225, 228, 235]) : rgb[0 : 2]
    Swatch(row, 'Bar' .. i .. '_' .. x, chip, PREFIX + 1 + x, 1)
  endfor
  return row
enddef

def Draw()
  var bg = Color.Background()
  var next = Color.Blend(panel.rgba, bg)
  var a = Color.Luminance(bg) + 0.05
  var b = Color.Luminance(next) + 0.05
  var ratio = a > b ? a / b : b / a
  var grade = ratio >= 7 ? 'AAA' : ratio >= 4.5 ? 'AA' : '偏低'
  var rows = [View.Line(View.Aligned('调色   0x' .. (panel.order ==# 'argb' ? 'AARRGGBB' : 'RRGGBBAA'),
    printf('背景对比 %.2f:1  %s', ratio, grade), panel.width), 'Title')]
  var half = (panel.width - 2) / 2
  var left = View.Pad('  原色  ' .. Color.Format(panel.token.rgba, '#'), half)
  var right = View.Pad('  当前  ' .. Color.Format(panel.rgba, '#'), half)
  var samples = View.Line(left .. '  ' .. right)
  Swatch(samples, 'Before', Color.Blend(panel.token.rgba, bg), 1, strlen(left))
  Swatch(samples, 'After', next, strlen(left) + 3, strlen(right))
  add(rows, samples)
  add(rows, View.Line(''))
  for i in range(4)
    add(rows, Slider(i))
  endfor
  add(rows, View.Line(''))
  for i in range(4)
    var selected = i == panel.format
    add(rows, View.Line(View.Pad((selected ? '>  ' : '   ') .. Output(i), panel.width), selected ? 'PmenuSel' : ''))
  endfor
  add(rows, View.Line('Tab 切换通道    h/l 微调    H/L 快调', 'MoreMsg'))
  add(rows, View.Line('f 格式  y 复制  r 重置  Enter 应用  Esc 取消', 'MoreMsg'))
  popup_settext(panel.id, rows)
  if panel.dirty
    Paint.Preview(panel)
    panel.dirty = false
  endif
  View.Changed()
enddef

def Apply()
  var state = panel
  var value = Output(state.format)
  popup_close(state.id)
  if value ==# state.token.text
    return
  endif
  if win_getid() != state.win || bufnr() != state.buf || b:changedtick != state.tick
      || !&modifiable || &readonly || !empty(&buftype) || &binary
      || getline(state.line) !=# state.source || Color.Order() !=# state.order
    g:VimrcWarn('源文本或编辑状态已变化，未修改颜色')
    return
  endif
  var start = state.token.start
  var text = strpart(state.source, 0, start) .. value .. strpart(state.source, state.token.end)
  if setline(state.line, text) == 0
    cursor(state.line, min([state.column, start + strlen(value)]))
    Paint.Refresh()
  endif
enddef

def Step(delta: number)
  var i = panel.channel
  panel.rgba[i] = max([0, min([255, panel.rgba[i] + delta])])
enddef

def Pointer(key: string): bool
  var mouse = getmousepos()
  var pos = popup_getpos(panel.id)
  var line = mouse.screenrow - pos.core_line + 1
  var wheel = key ==# "\<ScrollWheelUp>" || key ==# "\<ScrollWheelDown>"
  if key ==# "\<LeftRelease>"
    panel.drag = false
    return false
  elseif key ==# "\<LeftDrag>"
    if !panel.drag
      return false
    endif
  elseif mouse.winid != panel.id
    return false
  elseif line >= SLIDERS && line < SLIDERS + 4
    panel.channel = line - SLIDERS
    if wheel
      Step(key ==# "\<ScrollWheelUp>" ? 1 : -1)
      return true
    endif
    panel.drag = mouse.screencol >= pos.core_col + PREFIX
    if !panel.drag
      return true
    endif
  elseif line >= OUTPUTS && line < OUTPUTS + 4 && !wheel
    panel.format = line - OUTPUTS
    return true
  else
    return false
  endif
  var last = panel.width - PREFIX - 1
  var x = min([last, max([0, mouse.screencol - pos.core_col - PREFIX])])
  panel.rgba[panel.channel] = (x * 255 + last / 2) / last
  return true
enddef

def Key(id: number, key: string): bool
  if index(["\<Esc>", "\<C-C>", 'q'], key) >= 0
    popup_close(id)
  elseif key ==# "\<CR>" || key ==# "\<kEnter>"
    Apply()
  elseif key ==# 'y'
    setreg('"', Output(panel.format), 'v')
    echo '已复制 ' .. Output(panel.format)
  else
    if index(["\<Tab>", "\<Down>", 'j'], key) >= 0
      panel.channel = (panel.channel + 1) % 4
    elseif index(["\<S-Tab>", "\<Up>", 'k'], key) >= 0
      panel.channel = (panel.channel + 3) % 4
    elseif key ==# 'h' || key ==# "\<Left>"
      Step(-1)
    elseif key ==# 'l' || key ==# "\<Right>"
      Step(1)
    elseif key ==# 'H' || key ==# 'L'
      Step(key ==# 'H' ? -16 : 16)
    elseif key ==# 'f' || key ==# 'F'
      panel.format = (panel.format + (key ==# 'f' ? 1 : 3)) % 4
    elseif key ==# 'r'
      panel.rgba = copy(panel.token.rgba)
      panel.format = index(FORMATS, panel.token.kind)
    elseif index(["\<LeftMouse>", "\<LeftDrag>", "\<LeftRelease>", "\<ScrollWheelUp>", "\<ScrollWheelDown>"], key) < 0
        || !Pointer(key)
      return true
    endif
    Draw()
  endif
  return true
enddef

def Closed(id: number, result: any)
  panel = {}
  Paint.Preview({})
  View.Changed()
enddef

export def Close()
  if !empty(panel)
    popup_close(panel.id)
  endif
enddef

export def Open()
  Close()
  if !empty(&buftype) || &binary || get(b:, 'vimrc_large_file', false) || strlen(getline('.')) > 8192
    g:VimrcWarn('请在普通文本中选择颜色')
    return
  endif
  var column = col('.')
  var tokens = filter(Color.Scan(getline('.')), (_, t) => t.start < column && column <= t.end)
  if empty(tokens)
    g:VimrcWarn('请把光标移到颜色上，例如 0x38bdf8、#abc 或 rgb(0, 90, 255)')
    return
  endif
  if !has('popupwin') || &lines < 18 || &columns < 52
    g:VimrcWarn('调色面板需要至少 52 列、18 行的弹窗空间')
    return
  endif
  var token = tokens[0]
  var width = View.Width(52)
  var cur = screenpos(win_getid(), line('.'), column)
  var id = View.Open('jvide_color_picker', width, Key, Closed)
  if id <= 0
    return
  endif
  panel = {id: id, win: win_getid(), buf: bufnr(), tick: b:changedtick, column: column, line: line('.'),
    token: token, source: getline('.'), rgba: copy(token.rgba), order: Color.Order(), width: width,
    format: index(FORMATS, token.kind), channel: 0, drag: false, cache: {}, dirty: false}
  try
    # Anchor beside the source when possible. Keep the active literal and
    # the terminal's hardware cursor unobscured in the center of the file.
    var right = screenpos(win_getid(), line('.'), token.end).endcol + 3
    var top = max([1, min([cur.row, &lines - &cmdheight - 15])])
    if right + width + 3 <= &columns
      # Leave short neighboring lines visible as well.
      var limit = &columns - width - 3
      for n in range(max([1, line('.') + top - cur.row]), min([line('$'), line('.') + 15]))
        var edge = screenpos(win_getid(), n, max([1, col([n, '$']) - 1])).endcol + 3
        if edge <= limit
          right = max([right, edge])
        endif
      endfor
    endif
    if right + width + 3 <= &columns
      popup_move(id, {line: top, col: right})
    elseif cur.row + 16 <= &lines - &cmdheight || cur.row > 16
      popup_move(id, {line: cur.row > 16 ? cur.row - 16 : cur.row + 1, col: min([cur.col, &columns - width - 3])})
    endif
    Draw()
  catch
    Close()
    throw 'JVide color: ' .. v:exception
  endtry
enddef
