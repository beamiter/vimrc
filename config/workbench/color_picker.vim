vim9script

import './picker_view.vim' as View
import '../core/color_text.vim' as Color
import '../core/color_paint.vim' as Paint

const FORMATS = ['#', '0x', 'rgb', 'hsl']
const SLIDERS = 4
const OUTPUTS = 9
const PREFIX = 9
const FOOTER = 14
const BUTTONS = [['y', '复制 y'], ['r', '重置 r'], ["\<Esc>", '取消 Esc'], ["\<CR>", '应用 Enter']]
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

def Controls(bg: list<number>): dict<any>
  var compact = panel.width < 52
  var row = View.Line(compact ? repeat(' ', (panel.width - 44) / 2) : '')
  var pad = compact ? ' ' : '  '
  var tint = Color.Luminance(bg) > 0.5 ? 0 : 255
  var neutral = Color.Blend([tint, tint, tint, 42], bg)
  panel.buttons = []
  for [key, label] in BUTTONS
    if !empty(panel.buttons)
      row.text ..= '  '
    endif
    # Text properties use bytes. The mouse reports screen cells, including
    # the second half of each Chinese character and the button's padding.
    var start = strwidth(row.text)
    var col = strlen(row.text) + 1
    row.text ..= pad .. label .. pad
    add(panel.buttons, {key: key, start: start, end: strwidth(row.text)})
    if key ==# panel.pressed || key ==# panel.hover
      View.Mark(row, 'IncSearch', col)
    elseif key ==# "\<CR>"
      View.Mark(row, 'PmenuSel', col)
    else
      Swatch(row, 'Button', neutral, col, strlen(row.text) - col + 1)
    endif
  endfor
  return row
enddef

def Draw()
  var bg = Color.Background()
  var next = Color.Blend(panel.rgba, bg)
  var ratio = Color.Contrast(next, bg)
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
  add(rows, View.Line(panel.copied
    ? View.Pad('已复制  ' .. Output(panel.format), panel.width)
    : 'Tab 通道  h/l 或滚轮微调  H/L 快调  f 格式', 'MoreMsg'))
  add(rows, Controls(bg))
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

def Button(row: number, cell: number): string
  if row == FOOTER
    for button in panel.buttons
      if cell >= button.start && cell < button.end
        return button.key
      endif
    endfor
  endif
  return ''
enddef

# Return the corresponding keyboard action only for a completed click.
# Vim may carry a previous click count onto a wheel or drag event.
def Pointer(event: string): string
  var key = substitute(event, '^<[234]-', '<', '')
  var mouse = getmousepos()
  var pos = popup_getpos(panel.id)
  var row = mouse.screenrow - pos.core_line + pos.firstline
  var cell = mouse.screencol - pos.core_col
  var inside = mouse.winid == panel.id
  var button = inside ? Button(row, cell) : ''
  var pressed = panel.pressed
  var moved = panel.hover !=# button
  var changed = false
  panel.hover = button
  if key ==# '<LeftRelease>'
    panel.drag = false
    panel.pressed = ''
    if pressed ==# 'outside' && !inside
      return "\<Esc>"
    elseif !empty(pressed) && pressed ==# button
      return button
    endif
  elseif key ==# '<LeftMouse>'
    # A second click on the source chip can arrive after the panel opens.
    panel.pressed = !inside && event ==# key ? 'outside' : button
    panel.drag = false
    if inside && cell >= 0 && cell < panel.width
      if row >= SLIDERS && row < SLIDERS + 4
        panel.channel = row - SLIDERS
        panel.drag = cell >= PREFIX
        changed = true
      elseif row >= OUTPUTS && row < OUTPUTS + 4
        panel.format = row - OUTPUTS
        changed = true
      endif
    endif
  elseif key ==# '<LeftDrag>'
    # A drag away from a button cancels it, even if the pointer returns.
    if pressed !=# button
      panel.pressed = ''
    endif
  elseif key ==# '<ScrollWheelUp>' || key ==# '<ScrollWheelDown>'
    panel.pressed = ''
    if inside && !panel.drag && row >= SLIDERS && row < SLIDERS + 4
      panel.channel = row - SLIDERS
      Step(key ==# '<ScrollWheelUp>' ? 1 : -1)
      changed = true
    endif
  endif
  if panel.drag && (key ==# '<LeftDrag>' || key ==# '<LeftMouse>')
    var last = panel.width - PREFIX - 1
    var x = min([last, max([0, cell - PREFIX])])
    panel.rgba[panel.channel] = (x * 255 + last / 2) / last
    changed = true
  endif
  if changed
    panel.copied = false
  endif
  if changed || moved || pressed !=# panel.pressed
    Draw()
  endif
  return ''
enddef

def Key(id: number, event: string): bool
  if event ==# "\<Ignore>" || event ==# "\<CursorHold>"
    return true
  endif
  var key = event
  var name = keytrans(event)
  if name =~# '^<\%([234]-\)\?\%(LeftMouse\|LeftRelease\|LeftDrag\|MouseMove\|ScrollWheelUp\|ScrollWheelDown\)>$'
    key = Pointer(name)
    if empty(key)
      return true
    endif
  endif
  panel.pressed = ''
  panel.drag = false
  panel.copied = false
  if index(["\<Esc>", "\<C-C>", 'q'], key) >= 0
    popup_close(id)
  elseif key ==# "\<CR>" || key ==# "\<kEnter>"
    Apply()
  else
    if key ==# 'y'
      var value = Output(panel.format)
      # CopyText also updates Vim's unnamed register when the desktop
      # clipboard is unavailable. Only send the chosen color, never source.
      if exists('*simpleclipboard#CopyText') || exists(':SimpleCopyYank') == 2
        simpleclipboard#CopyText(value)
      else
        setreg('"', value, 'v')
      endif
      panel.copied = true
    elseif index(["\<Tab>", "\<Down>", 'j'], key) >= 0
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
    else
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
    format: index(FORMATS, token.kind), channel: 0, drag: false, cache: {}, dirty: false,
    pressed: '', hover: '', copied: false}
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
