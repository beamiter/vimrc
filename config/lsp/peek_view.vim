vim9script

import '../workbench/inspector_card.vim' as Card
import '../workbench/picker_view.vim' as View

# Like JVideFile, keep the entire page in a single unscrolled popup. The
# renderer can then reproduce both scroll regions from Vim text properties.
def Heading(panel: dict<any>): dict<any>
  var count = len(panel.rows)
  var size = printf('%d/%d%s', count > 0 ? panel.at + 1 : 0, count, panel.limited ? '+' : '')
  if panel.skipped > 0
    var skipped = printf('跳过 %d   ', panel.skipped)
    if strwidth(skipped .. size) + 12 <= panel.width
      size = skipped .. size
    endif
  endif
  var width = panel.width - strwidth(size) - 1
  var query = empty(panel.query) ? '' : Card.Display(panel.query)
  var name = panel.title .. ' · ' .. Card.Display(panel.symbol)
  var left = ''
  if !empty(query)
    var prompt = Card.Clip(query .. '▏', width, true)
    var room = width - strwidth(prompt) - 3
    left = (room >= strwidth(panel.title) ? Card.Clip(name, room) .. '   ' : '') .. prompt
  else
    var hint = '   输入筛选▏'
    left = strwidth(name .. hint) <= width ? name .. hint : Card.Clip(name, width)
  endif
  return View.Line(View.Pad(left, width) .. ' ' .. size, 'Title')
enddef

def Hints(panel: dict<any>): string
  var semantic = get(panel, 'semantic_title', '引用')
  var actions: list<string> = empty(panel.rows) ? [] : ['Enter 跳转', '^Q 导出']
  if get(panel, 'selectable', 0) > 0
    add(actions, printf('^A 本文件多选(%d)', panel.selectable))
  endif
  if !empty(semantic)
    add(actions, panel.title ==# '项目文本' ? '^T ' .. semantic : '^T 文本')
  endif
  if !empty(panel.rows)
    extend(actions, ['^V 分屏', '^L 位置'])
  endif
  if !empty(semantic) && panel.title !=# '项目文本'
    add(actions, '^F 切换')
  endif
  add(actions, '^R 刷新')
  if !empty(panel.query)
    add(actions, '^U 清空')
  endif
  if panel.preview_count > 0 && panel.preview_count < len(panel.snapshot.lines)
    add(actions, '^D/^Y 滚动')
  endif
  if panel.multiple_files
    add(actions, '^J/^K 换文件')
  endif
  while !empty(actions) && strwidth(join(actions + ['Esc 关闭'], '  ')) > panel.width
    remove(actions, -1)
  endwhile
  return join(actions + ['Esc 关闭'], '  ')
enddef

def Location(item: dict<any>, width: number): string
  # Only shape the visible end of deep project paths on each key repeat.
  var offset = max([0, strchars(item.label, true) - width - 1])
  var file = Card.Display(strcharpart(item.label, offset, width + 1, true))
  return Card.Clip(printf('%s:%d:%d', file, item.lnum, item.character + 1), width, true)
enddef

# Filtering replaces the list. Reuse its column layout while stepping
# through results and scrolling the excerpt, even for a 512-hit page.
def Layout(panel: dict<any>)
  if get(panel, 'layout_rows', null_list) is panel.rows
    return
  endif
  panel.layout_rows = panel.rows
  panel.multiple_files = false
  var room = panel.width - strwidth('› ')
  var limit = room * 3 / 5
  var span = room / 3
  for item in panel.rows
    if item.label !=# panel.rows[0].label
      panel.multiple_files = true
    endif
    if span < limit && !empty(get(item, 'text', ''))
      var length = strwidth(item.label) + strlen(printf(':%d:%d', item.lnum, item.character + 1))
      span = max([span, length])
    endif
    if panel.multiple_files && span >= limit
      break
    endif
  endfor
  panel.span = min([span, limit])
enddef

def Summary(item: dict<any>, width: number): dict<any>
  var text = item.text
  var needle = get(item, 'needle', '')
  var column = get(item, 'text_col', 0)
  if column > 0 && !empty(needle) && strpart(text, column - 1, strlen(needle)) ==# needle
    return Focus(text, {col: column, length: strlen(needle)}, width)
  endif
  return {text: Card.Clip(Card.Display(text), width), offset: 0, length: 0}
enddef

def Result(item: dict<any>, width: number, span: number, selected: bool): dict<any>
  var prefix = selected ? '› ' : repeat(' ', strwidth('› '))
  var room = width - strwidth(prefix)
  var show = !empty(get(item, 'text', '')) && room >= 40
  var path = Location(item, show ? span : room)
  var label = prefix .. (show ? View.Pad(path, span) .. '  ' : path)
  var snippet = show ? Summary(item, room - span - 2) : {}
  var text = label .. get(snippet, 'text', '')
  if selected
    return View.Line(View.Pad(text, width), 'PmenuSel')
  endif
  var row = View.Line(text)
  View.Mark(row, 'Comment', strlen(prefix) + 1, strridx(path, '/') + 1)
  if show
    View.Mark(row, 'Title', strlen(label) + snippet.offset + 1, snippet.length)
  endif
  return row
enddef

# Locations are byte ranges. Clip around the complete hit before translating
# tabs or control characters, preserving combining marks with their bases.
def Focus(source: string, site: dict<any>, width: number): dict<any>
  var start = site.col - 1
  var last = min([strlen(source), start + max([1, get(site, 'length', 1)])])
  var at = start < strlen(source) ? charidx(source, start) : strchars(source, true)
  var stop = last > start ? charidx(source, last - 1) + 1 : at
  var hit = stop == at ? ' ' : Card.Display(strcharpart(source, at, min([width + 1, stop - at]), true))
  var before = Card.Display(strcharpart(source, max([0, at - width]), min([at, width]), true))
  var after = Card.Display(strcharpart(source, stop, width + 1, true))
  if strwidth(before .. hit .. after) > width
    hit = Card.Clip(hit, width)
    var room = width - strwidth(hit)
    before = Card.Clip(before, max([room - strwidth(after), min([width / 3, room])]), true)
    after = Card.Clip(after, room - strwidth(before))
  endif
  return {text: before .. hit .. after, offset: strlen(before), length: strlen(hit)}
enddef

def Excerpt(panel: dict<any>, rows: list<dict<any>>, height: number)
  var site = panel.snapshot
  var width = panel.width
  if empty(site)
    add(rows, View.Line(Card.Clip(Card.Display(panel.error), width), 'WarningMsg'))
    return
  endif
  # Offset zero is the centered page, already adjusted at file edges.
  # Clamp relative to it so reversing direction always moves immediately.
  var count = min([height, len(site.lines)])
  var last = len(site.lines) - count
  var center = max([0, min([last, site.lnum - site.first - count / 2])])
  var first = max([0, min([last, center + panel.scroll])])
  panel.scroll = first - center
  var top = site.first + first
  var end = top + count - 1
  # A background edit must not attach colors from newer text to this page.
  var buf = get(site, 'buf', 0)
  if buf > 0 && (!bufloaded(buf) || getbufvar(buf, 'changedtick') != get(site, 'tick', -1))
    buf = 0
    add(rows, View.Line(Card.Clip('目标已变化  ^R 刷新', width), 'WarningMsg'))
  else
    var modified = buf > 0 && getbufvar(buf, '&modified')
    var range = printf('%s%d–%d', modified ? '[+]  ' : '', top, end)
    var room = width - strwidth(range) - 1
    var label = room >= 12 ? View.Pad(Location(panel.rows[panel.at], room), room) .. ' ' .. range
      : Location(panel.rows[panel.at], width)
    add(rows, View.Line(label, 'Identifier'))
  endif
  panel.preview_top = len(rows) + 1
  panel.preview_count = count
  var digits = max([3, strlen(string(end))])
  for lnum in range(top, end)
    var selected = lnum == site.lnum
    var source = site.lines[lnum - site.first]
    var gutter = printf('%s %*d │ ', selected ? '▶' : repeat(' ', strwidth('▶')), digits, lnum)
    var available = width - strwidth(gutter)
    if selected
      var focus = Focus(source, site, available)
      var row = View.Line(View.Pad(gutter .. focus.text, width), 'CursorLine')
      View.Mark(row, 'Title', 1, strlen(gutter))
      View.Mark(row, 'IncSearch', strlen(gutter) + focus.offset + 1, focus.length)
      add(rows, row)
    else
      add(rows, View.SourceLine(lnum, gutter, source, available, buf))
    endif
  endfor
enddef

export def Draw(panel: dict<any>, previous: number = -1)
  var count = len(panel.rows)
  var width = panel.width
  Layout(panel)
  var rows: list<dict<any>> = [Heading(panel)]
  var height = min([25, &lines - 4])
  if !empty(panel.message) && !empty(panel.all) && height >= 4
    add(rows, View.Line(Card.Clip(Card.Display(panel.message), width), 'WarningMsg'))
  endif
  var top = len(rows) + 1
  var room = height - top
  var preview = room >= 6 && width >= 24 && count > 0
  panel.list_height = min([9, preview ? room * 2 / 5 : room])
  panel.preview_top = 0
  panel.preview_count = 0
  var first = View.First(panel.at, count, panel.list_height, previous)
  var visible = min([count, panel.list_height])
  if count == 0
    var notice = empty(panel.all) ? panel.message : '没有匹配的位置，Ctrl-U 清空筛选'
    add(rows, View.Line(Card.Clip(Card.Display(notice), width), 'Comment'))
  else
    for index in range(first, first + visible - 1)
      add(rows, Result(panel.rows[index], width, panel.span, index == panel.at))
    endfor
  endif
  if preview
    var size = min([13, room - visible - 1])
    Excerpt(panel, rows, size)
  elseif count > 0 && !empty(panel.error) && room > visible
    add(rows, View.Line(Card.Clip(Card.Display(panel.error), width), 'WarningMsg'))
  endif
  add(rows, View.Line(Hints(panel), 'Type'))
  # Keep results stationary as the pointer moves between short and long files.
  var extent = preview && count > 1 ? min([height, top + visible + 14]) : len(rows)
  popup_move(panel.id, {line: max([1, (&lines - extent - 2) / 2 + 1])})
  View.Draw(panel, rows, count > 0 ? top + panel.at - first : top, first, top, visible)
enddef
