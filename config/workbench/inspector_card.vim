vim9script

# This passive card belongs to the inspector. The panel keeps keyboard focus
# and the original window keeps its cursor, folds, scroll position and marks.
var card = 0

def Changed()
  if exists('#User#JTermVim9PopupChanged')
    silent! doautocmd <nomodeline> User JTermVim9PopupChanged
  endif
enddef

export def Close()
  var id = card
  card = 0
  if id > 0 && getwinvar(id, 'vimrc_inspector_card', false)
    popup_close(id)
    Changed()
  endif
enddef

# Keep control bytes out of the card. Convert tabs only after locating the
# target in the original text, whose column is a one-based byte position.
export def Display(text: string): string
  return strtrans(substitute(text, '\t', '  ', 'g'))
enddef

# The card never wraps. strdisplaywidth() in a narrow, wrapped panel can
# count an extra filler cell before a wide glyph at its right edge.
export def Clip(text: string, width: number, tail: bool = false): string
  if strwidth(text) <= width
    return text
  endif
  var room = width - strwidth('…')
  if room < 0
    return width == 1 ? '.' : ''
  endif
  var result = ''
  var glyphs = split(text, '\zs')
  for glyph in (tail ? reverse(glyphs) : glyphs)
    room -= strwidth(glyph)
    if room < 0
      break
    endif
    result = tail ? glyph .. result : result .. glyph
  endfor
  return tail ? '…' .. result : result .. '…'
enddef

# Translate one displayed cell back to the original byte column. Tabs,
# control bytes and wide glyphs all have more than one selectable cell.
def SourceColumn(text: string, start: number, count: number, cell: number): number
  var column = byteidx(text, start) + 1
  var x = 0
  for glyph in split(strcharpart(text, start, count, true), '\zs')
    x += strwidth(Display(glyph))
    if x > cell
      return column
    endif
    column += strlen(glyph)
  endfor
  return 0
enddef

# Slice a bounded neighborhood even on very long lines. Group combining
# marks with their base character, including for byte offsets inside a glyph.
export def Focus(text: string, column: number, width: number, cell: number = -1): dict<any>
  var index = empty(text) ? 0 : charidx(text, min([column - 1, strlen(text) - 1]))
  var start = max([0, index - width])
  var left = Display(strcharpart(text, start, index - start, true))
  var glyph = empty(text) ? ' ' : Display(strcharpart(text, index, 1, true))
  var right = Display(strcharpart(text, index + 1, width + 1, true))
  var before = left
  var after = right
  if strwidth(left .. glyph .. right) > width
    left = Clip(left, width / 2, true)
    right = Clip(right, width - strwidth(left .. glyph))
  endif
  var shown = left .. glyph .. right
  var hit = 0
  # Clip may have room for just a dot or no marker at all. In that
  # case the last cell of the focused glyph is still a valid target.
  if cell >= 0 && !empty(text) && (left ==# before || cell >= min([strwidth(left), strwidth('…')]))
      && cell < strwidth(shown) - (right ==# after ? 0 : min([strwidth(right), strwidth('…')]))
    hit = SourceColumn(text, start, index - start + width + 2, cell + strwidth(before) - strwidth(left))
  endif
  return {text: shown, offset: strlen(left), length: strlen(glyph), column: hit}
enddef

export def Show(source: number, heading: string, lnum: number, column: number): bool
  Close()
  if !has('popupwin') || source <= 0 || source == win_getid() || !win_id2win(source)
      || lnum < 1 || lnum > line('$', source) || column < 1
      || winwidth(source) < 24 || winheight(source) < 4
    return false
  endif
  var width = min([92, winwidth(source) - 4])
  var rows = min([7, winheight(source) - 3])
  var first = max([1, min([lnum - rows / 2, line('$', source) - rows + 1])])
  var excerpt = getbufline(winbufnr(source), first, first + rows - 1)
  var digits = strlen(string(first + len(excerpt) - 1))
  var title = printf('%d:%d  ', lnum, column) .. Display(strcharpart(heading, 0, width, true))
  var lines = [Clip(title, width)]
  var mark: list<number> = []
  for [i, text] in items(excerpt)
    var target = first + i == lnum
    var gutter = printf('%s %*d │ ', target ? '▶' : repeat(' ', strwidth('▶')), digits, first + i)
    var room = width - strwidth(gutter)
    if target
      var focus = Focus(text, column, room)
      mark = [i + 2, strlen(gutter) + focus.offset + 1, focus.length]
      add(lines, gutter .. focus.text)
    else
      add(lines, gutter .. Clip(Display(strcharpart(text, 0, room + 1, true)), room))
    endif
  endfor

  # A rectangular, noninteractive, fully visible text popup is eligible for
  # native paint. Keep the heading and selection in the text, not Vim's title
  # or cursorline, so a bridge can reproduce both from the same properties.
  var pos = win_screenpos(source)
  card = popup_create(lines, {
    line: pos[0] + (winheight(source) - len(lines) - 2) / 2,
    col: pos[1] + (winwidth(source) - width - 4) / 2,
    pos: 'topleft', minwidth: width, maxwidth: width, wrap: false,
    padding: [1, 2, 1, 2], highlight: 'Pmenu', scrollbar: false,
  })
  if card <= 0
    return false
  endif
  setwinvar(card, 'vimrc_inspector_card', true)
  if has('textprop')
    var buf = winbufnr(card)
    for [name, row, col, length] in [
        ['Title', 1, 1, strlen(lines[0])],
        ['PmenuSel', mark[0], 1, strlen(lines[mark[0] - 1])],
        ['IncSearch', mark[0], mark[1], mark[2]]]
      var kind = 'VimrcInspector' .. name
      prop_type_add(kind, {bufnr: buf, highlight: name, priority: name ==# 'IncSearch' ? 20 : 10})
      prop_add(row, col, {bufnr: buf, type: kind, length: length})
    endfor
  endif
  setwinvar(card, 'jterm_native_popup', 1)
  setwinvar(card, 'jterm_native_popup_kind', 'hover')
  Changed()
  return true
enddef
