vim9script

# A filterable list and a read-only excerpt share their geometry. Neither
# popup changes the original window, its view, or its location list.
def g:VimrcSourceWindows(name: string, rows: number, height: number, hints: string,
    Filter: func, Close: func): dict<number>
  var width = max([1, min([104, &columns - 6])])
  var context = max([0, min([height, &lines - 11])])
  var extra = context > 0 ? context + 2 : 0
  var count = max([1, min([max([4, rows]), 14, &lines - 5 - extra])])
  var top = max([1, (&lines - count - extra - 1) / 2])
  var id = popup_menu([''], {
    minwidth: width, maxwidth: width, minheight: count, maxheight: count,
    line: top, col: 0, pos: 'topleft', drag: false, mapping: false, wrap: false,
    filter: Filter, callback: Close,
  })
  setwinvar(id, name, true)
  var preview = 0
  if context > 0
    preview = popup_create([''], {
      minwidth: width, maxwidth: width, minheight: context, maxheight: context,
      line: top + count + 2, col: 0, pos: 'topleft', wrap: false,
      padding: [0, 1, 0, 1], border: [], zindex: 199, cursorline: true, title: hints,
    })
    setwinvar(preview, name .. '_preview', true)
  endif
  return {id: id, preview: preview, width: width, list_height: count, excerpt_height: context}
enddef

# Callers supply 1-based byte columns. Clip long lines around the requested
# span, preserving byte offsets even when the gutter or source contains CJK.
def g:VimrcSourceExcerpt(panel: dict<any>, heading: string, source: list<string>,
    first: number, target: number, column: number, length: number = 1)
  var lines = empty(heading) ? [] : [heading]
  var selected = target - first + len(lines) + 1
  var focus = 0
  for [i, text] in items(source)
    var lnum = first + i
    var gutter = printf('%s %4d │ ', lnum == target ? '▶' : ' ', lnum)
    var excerpt = substitute(lnum == target ? text : strcharpart(text, 0, panel.width), '[[:cntrl:]]', ' ', 'g')
    if lnum == target && column > 0 && column <= strlen(excerpt)
      var left = strpart(excerpt, 0, column - 1)
      if strdisplaywidth(gutter .. left) >= panel.width - 2
        left = '…' .. strcharpart(left, max([0, strchars(left) - panel.width / 4]))
        excerpt = left .. strpart(excerpt, column - 1)
      endif
      focus = strlen(gutter .. left) + 1
    endif
    add(lines, gutter .. strcharpart(excerpt, 0, panel.width))
  endfor
  popup_settext(panel.preview, lines)
  # Reset scroll left by a longer selection, including while the preview
  # is hidden between asynchronous replies.
  var height = panel.excerpt_height
  var top = max([1, min([selected - height / 2, len(lines) - height + 1])])
  win_execute(panel.preview, printf('call cursor(%d, 1)', selected))
  popup_setoptions(panel.preview, {firstline: top})
  if focus > 0
    matchaddpos('IncSearch', [[selected, focus, length]], 20, -1, {window: panel.preview})
  endif
enddef
