vim9script

import './color_text.vim' as Color
import './color_paint.vim' as Paint
import '../workbench/inspector_card.vim' as Card

# Highlight names outlive popup buffers. Bound each layer independently,
# reserving the names in use until a popup closes or replaces its text.
const LIMIT = 128
const MAX_MARKS = 256
var owners: dict<list<string>> = {}

export def Enabled(buf: number): bool
  return !!get(g:, 'jvide_color_preview', true)
    && (buf <= 0 || (bufloaded(buf) && empty(getbufvar(buf, '&buftype'))
      && getbufvar(buf, 'jvide_color_preview', true) && !getbufvar(buf, '&binary')
      && !getbufvar(buf, 'vimrc_large_file', false)
      && (!exists('+key') || empty(getbufvar(buf, '&key')))))
enddef

# In the full preview, tabs become two spaces and control bytes are
# escaped. For a focused line, align the two representations at the mark,
# even if the excerpt begins in the middle of a repeated phrase. Finder
# clips raw bytes and supplies the difference between its byte positions.
def Positions(row: dict<any>, shown: string, finder: bool, width: number, order: string): list<dict<any>>
  var source: string = row.source
  if empty(source) || strlen(source) > 8192 || !Color.MayContain(shown)
    return []
  endif
  var prefix = finder ? 0 : strlen(get(row, 'prefix', ''))
  var offset = get(row, 'offset', 0)
  var anchor = finder ? max([0, offset + strlen('…')]) : get(row, 'column', 1) - 1
  var index = charidx(source, max([0, min([strlen(source) - 1, anchor])]))
  # Keep the original lexical context on both sides. A color function
  # can span 106 characters. Neither an ellipsis nor a cut '#abc123'
  # should produce a new token. Bound work even on a dense 8 KiB line.
  var first = max([0, index - (finder ? 0 : width) - 107])
  var excerpt = strcharpart(source, first, index - first + width + 2, true)
  var plain = finder || Card.Display(excerpt) ==# excerpt
  if finder
    offset -= byteidx(source, first)
  else
    anchor = byteidx(excerpt, index - first)
    offset = (plain ? anchor : strlen(Card.Display(strpart(excerpt, 0, anchor)))) - offset
  endif
  var spans: list<dict<any>> = []
  for token in Color.Scan(excerpt, order)
    var start = prefix - offset + (plain ? token.start
      : strlen(Card.Display(strpart(excerpt, 0, token.start))))
    if start < prefix
      continue
    endif
    var text = plain ? token.text : Card.Display(token.text)
    var stop = start + strlen(text)
    if stop > strlen(shown)
      break
    endif
    if strpart(shown, start, strlen(text)) ==# text
      add(spans, {first: start + 1, last: stop + 1, rgba: token.rgba})
    endif
  endfor
  return spans
enddef

# Rows describe the source for the text already installed by popup_settext.
# Do not clear other properties, change syntax or move either cursor.
export def Render(id: number, rows: list<dict<any>>, layer: string, buf: number): bool
  if !has('popupwin') || index(['preview', 'finder'], layer) < 0
    return false
  endif
  var live = popup_list()
  if index(live, id) < 0
    return false
  endif
  var dest = winbufnr(id)
  filter(owners, (key, _) => index(live, str2nr(key)) >= 0)
  if has_key(owners, id)
    prop_remove({bufnr: dest, types: remove(owners, id), all: true})
  endif
  if empty(rows) || !Enabled(buf)
    return false
  endif
  var finder = layer ==# 'finder'
  var name = finder ? 'JVideFinderColor' : 'JVidePreviewColor'
  var used: list<string> = []
  for names in values(owners)
    extend(used, names)
  endfor
  var pos = popup_getpos(id)
  var bg = Color.Background()
  var order = Color.Order()
  var marks = 0
  var changed = false
  var slot = 0
  var styles: dict<string> = {}
  var positions: dict<list<list<number>>> = {}
  var lines = getbufline(dest, 1, min([len(rows), pos.core_height]))
  for [i, line] in items(lines)
    var spans = Positions(rows[i], line, finder, pos.core_width, order)
    if empty(spans)
      continue
    endif
    # The popup may keep different tab stops from the source window.
    # Color literals end in an ASCII byte, so its column must fit.
    var right = virtcol2col(id, i + 1, pos.core_width)
    for span in spans
      if span.last - 1 > right
        break
      endif
      var rgb = Color.Blend(span.rgba, bg)
      var hex = Color.Hex(rgb)
      if !has_key(styles, hex)
        # Browsing opens the next preview before closing the old one.
        # Allocate spare names only when the old popup still holds slots.
        while slot < 2 * LIMIT && index(used, name .. (slot + 1)) >= 0
          slot += 1
        endwhile
        if slot == 2 * LIMIT || len(styles) == LIMIT
          continue
        endif
        slot += 1
        var style = name .. slot
        if synIDattr(hlID(style), 'bg#', 'gui') !=? hex
          Paint.Paint(style, rgb)
          changed = true
        endif
        if empty(prop_type_get(style, {bufnr: dest}))
          prop_type_add(style, {bufnr: dest, highlight: style, priority: 14, combine: false})
        endif
        styles[hex] = style
        positions[style] = []
      endif
      add(positions[styles[hex]], [i + 1, span.first, i + 1, span.last])
      marks += 1
      if marks == MAX_MARKS
        break
      endif
    endfor
    if marks == MAX_MARKS
      break
    endif
  endfor
  if marks == 0
    return false
  endif
  owners[id] = keys(positions)
  for [style, locations] in items(positions)
    prop_add_list({bufnr: dest, type: style}, locations)
  endfor
  if changed
    Paint.Notify()
  endif
  return true
enddef
