vim9script

import '../core/color_text.vim' as Color
import '../core/color_paint.vim' as Paint

# This surface is passive. The mouse stays over the source, whose own
# window continues to own clicks, drags, the cursor and keyboard input.
var card = 0

export def Id(): number
  return card > 0 && getwinvar(card, 'jvide_color_hover', false) ? card : 0
enddef

export def Close()
  if Id() > 0
    popup_close(card)
  endif
  card = 0
enddef

# A wrapped or horizontally scrolled token may have an invisible endpoint.
# Its byte span is small and bounded by the literal grammar.
def Edge(hit: dict<any>, col: number, step: number): dict<number>
  var at = col
  while at > hit.start && at <= hit.end
    var pos = screenpos(hit.win, hit.line, at)
    if pos.row > 0
      return pos
    endif
    at += step
  endwhile
  return {}
enddef

def Room(hit: dict<any>): dict<number>
  var info = getwininfo(hit.win)[0]
  var first = Edge(hit, hit.start + 1, 1)
  var last = Edge(hit, hit.end, -1)
  if empty(first) || empty(last)
    return {}
  endif
  # Include the outer padding in the bounds. Never cover the color itself,
  # a split separator, or the hardware cursor on a neighboring line.
  var width = min([40, info.width - 2])
  var limit = info.wincol + info.width - width - 2
  var left = max([info.wincol, min([first.col - 1, limit])])
  # Leave the same column on the next row reachable when skimming a
  # palette. In tight splits we still keep the entire source row clear.
  if first.row == last.row
    if last.endcol + 2 <= limit
      left = last.endcol + 2
    elseif first.col - width - 3 >= info.wincol
      left = first.col - width - 3
    endif
  endif
  var top = info.winrow + info.winbar
  var bottom = top + info.height - 1
  var cur = screenpos(win_getid(), line('.'), col('.'))
  if cur.endcol >= left && cur.col < left + width + 2 && (cur.row < first.row || cur.row > last.row)
    # Near a viewport edge the cursor may occupy the only side with
    # enough room. Slide around it before shortening the card.
    var near = cur.row >= first.row - 7 && cur.row <= last.row + 7
    if near && cur.endcol < limit
      left = cur.endcol + 1
    elseif near && cur.col - width - 2 >= info.wincol
      left = cur.col - width - 2
    elseif cur.row < first.row
      top = max([top, cur.row + 1])
    else
      bottom = min([bottom, cur.row - 1])
    endif
  endif
  var above = first.row - top
  var below = bottom - last.row
  if width < 22 || max([above, below]) < 2
    return {}
  endif
  return {left: left, width: width, above: above, below: below, first: first.row, last: last.row}
enddef

def Pair(left: string, right: string, width: number): string
  var gap = width - strwidth(left) - strwidth(right)
  return gap > 0 ? left .. repeat(' ', gap) .. right : left
enddef

def Badge(rgb: list<number>, label: string, width: number): string
  var lead = (width >= 14 ? ' ' .. label .. '底 ' : label .. ' ') .. Color.Hex(rgb)
  return lead .. repeat(' ', width - strwidth(lead))
enddef

def Mark(buf: number, kind: string, line: number, col: number, text: string, rgb: list<number> = [])
  var name = 'JVideColorHover' .. kind
  if !empty(rgb)
    Paint.Paint(name, rgb)
  endif
  prop_type_add(name, {bufnr: buf, highlight: empty(rgb) ? kind : name, combine: false})
  prop_add(line, col, {bufnr: buf, type: name, length: strlen(text)})
enddef

export def Show(hit: dict<any>, clickable: bool = true): number
  Close()
  if !has('popupwin') || !has('textprop') || win_id2win(hit.win) == 0 || winbufnr(hit.win) != hit.buf
    return 0
  endif
  var room = Room(hit)
  if empty(room)
    return 0
  endif
  var width = room.width
  var height = max([room.above, room.below])
  var rgba = hit.token.rgba
  var alpha = rgba[3] != 255
  var bg = Color.Background()
  var ratio = Color.Contrast(Color.Blend(rgba, bg), bg)
  var grade = ratio >= 7 ? 'AAA' : ratio >= 4.5 ? 'AA' : '偏低'

  var hex = Color.Format(rgba, '#')
  var code = Color.Format(rgba, '0x', '', hit.order)
  var suffix = alpha && width >= 29 ? '  ' .. toupper(hit.order) : ''
  var rows = [' ' .. Pair(hex, code .. suffix, width - 2) .. ' ']
  var dark = Color.Blend(rgba, [0, 0, 0])
  var light = Color.Blend(rgba, [255, 255, 255])
  var black = Badge(dark, '黑', (width - 1) / 2)
  var white = Badge(light, '白', width / 2)
  if alpha && height >= 3
    add(rows, black .. ' ' .. white)
  endif
  var rgb = Color.Format(rgba, 'rgb')
  if len(rows) + 1 < height && strlen(rgb) <= width
    add(rows, Pair(rgb, printf('A %.1f%%', rgba[3] * 100.0 / 255), width))
  endif
  var hsl = Color.Format(rgba, 'hsl')
  if len(rows) + 1 < height && strlen(hsl) <= width
    add(rows, hsl)
  endif
  var contrast = printf('%.2f:1  %s', ratio, grade)
  if width >= 35
    contrast = '背景对比 ' .. contrast
  endif
  var hint = clickable ? (width >= 26 ? '点击色块调色' : '点击调色') : ':JVideColor'
  if strwidth(contrast) + strwidth(hint) >= width
    contrast = printf('%.2f:1', ratio)
  endif
  add(rows, Pair(contrast, hint, width))

  var pad = len(rows) + 2 <= height ? 1 : 0
  var tall = len(rows) + pad * 2
  var top = room.above >= tall ? room.first - tall : room.last + 1
  card = popup_create(rows, {line: top, col: room.left, posinvert: false,
    minwidth: width, maxwidth: width, padding: [pad, 1, pad, 1], scrollbar: false,
    highlight: 'Pmenu', wrap: false, drag: false, zindex: 60})
  if card <= 0
    return 0
  endif
  setwinvar(card, 'jvide_color_hover', 1)
  var buf = winbufnr(card)
  Mark(buf, 'Raw', 1, 1, rows[0], rgba[0 : 2])
  if alpha && height >= 3
    Mark(buf, 'Black', 2, 1, black, dark)
    Mark(buf, 'White', 2, strlen(black) + 2, white, light)
  endif
  Mark(buf, 'Title', len(rows), 1, contrast)
  Mark(buf, 'MoreMsg', len(rows), stridx(rows[-1], hint) + 1, hint)
  return card
enddef
