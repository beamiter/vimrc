vim9script

import '../workbench/inspector_card.vim' as Card
import '../workbench/picker_view.vim' as View

def Editing(panel: dict<any>): bool
  return get(panel, 'kind', '') ==# 'text' && get(panel, 'editing', false)
enddef

def Replacement(panel: dict<any>, width: number): string
  var value = empty(panel.replacement) ? '▏(空值删除)' : Card.Display(panel.replacement) .. '▏'
  var prompt = '替换 ' .. Card.Display(panel.symbol)
  var arrow = ' → '
  var room = width - strwidth(arrow) - min([strwidth(value), max([8, width * 2 / 3])])
  if room < 5
    return empty(panel.replacement) ? (width >= 8 ? '空值删除' : '删除') : Card.Clip(value, width, true)
  endif
  var label = Card.Clip(prompt, room) .. arrow
  var field = label .. Card.Clip(value, width - strwidth(label), !empty(panel.replacement))
  if !empty(panel.query) && width - strwidth(field) >= 16
    field ..= '    筛选 ' .. Card.Clip(Card.Display(panel.query), width - strwidth(field) - 9)
  endif
  return field
enddef

# Like JVideFile, keep the entire page in a single unscrolled popup. The
# renderer can then reproduce both scroll regions from Vim text properties.
def Heading(panel: dict<any>): dict<any>
  var count = len(panel.rows)
  var size = printf('%d/%d%s', count > 0 ? panel.at + 1 : 0, count, panel.limited ? '+' : '')
  var editing = Editing(panel)
  if panel.toggle_width > 0 && (editing || get(panel, 'included', count) < count)
    var included = get(panel, 'included', count)
    var selected = printf('已选 %d   ', included)
    if strwidth(selected .. size) + 10 <= panel.width
      size = selected .. size
    elseif !editing && strwidth(printf('选%d ', included) .. size) < panel.width
      size = printf('选%d ', included) .. size
    else
      size = printf('选%d', included)
    endif
  endif
  if panel.skipped > 0
    var skipped = printf('跳过 %d   ', panel.skipped)
    if strwidth(skipped .. size) + 12 <= panel.width
      size = skipped .. size
    endif
  endif
  var width = panel.width - strwidth(size) - 1
  if editing
    return View.Line(View.Pad(Replacement(panel, width), width) .. ' ' .. size, 'Title')
  endif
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
  var text = panel.toggle_width > 0
  var included = text ? get(panel, 'included', len(panel.rows)) : len(panel.rows)
  if Editing(panel)
    if included == 0
      return panel.width >= 33 ? '^X 勾选  ^B 同文件  Esc 返回' : '^X  ^B  Esc'
    endif
    for hint in ['Enter 预览替换  ^U 清空  ↑↓ 移动  ^X 勾选  ^B 同文件  Esc 返回',
        'Enter 预览替换  ^U 清空  Esc 返回', 'Enter 预览  Esc 返回', 'Enter / Esc']
      if strwidth(hint) <= panel.width
        return hint
      endif
    endfor
    return 'Esc'
  endif
  var semantic = get(panel, 'semantic_title', '引用')
  var actions: list<string> = empty(panel.rows) ? [] : ['Enter 跳转']
  if text
    if panel.width < 40
      var compact = included > 0 ? '^E  ^X' : '^X  ^B'
      return (panel.width >= 20 ? 'Enter  ' : '') .. compact .. '  Esc'
    endif
    if included > 0
      add(actions, '^E 替换')
    endif
    add(actions, get(panel.rows[panel.at], 'excluded', false) ? '^X 勾选' : '^X 排除')
  endif
  if included > 0
    add(actions, '^Q 导出')
  endif
  if get(panel, 'selectable', 0) > 0
    add(actions, printf('^A 本文件多选(%d)', panel.selectable))
  endif
  if text
    add(actions, '^B 同文件')
  endif
  if !empty(semantic)
    add(actions, panel.title ==# '项目文本' ? '^T ' .. semantic : '^T 文本')
  endif
  if included > 0
    add(actions, '^L 位置')
  endif
  if !empty(panel.rows)
    add(actions, '^V 分屏')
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
  var toggle = get(panel, 'kind', '') ==# 'text' && !empty(panel.rows) ? 3 : 0
  if get(panel, 'layout_rows', null_list) is panel.rows && get(panel, 'toggle_width', -1) == toggle
    return
  endif
  panel.toggle_width = toggle
  panel.layout_rows = panel.rows
  panel.multiple_files = false
  var room = panel.width - strwidth('› ') - (toggle > 0 ? toggle + 1 : 0)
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

def Result(panel: dict<any>, index: number): dict<any>
  var item = panel.rows[index]
  var width = panel.width
  var span = panel.span
  var selected = index == panel.at
  var excluded = panel.toggle_width > 0 && get(item, 'excluded', false)
  var box = panel.toggle_width > 0 ? (excluded ? '[ ] ' : '[x] ') : ''
  var prefix = box .. (selected ? '› ' : repeat(' ', strwidth('› ')))
  var room = width - strwidth(prefix)
  var show = !empty(get(item, 'text', '')) && room >= 40
  var path = Location(item, show ? span : room)
  var label = prefix .. (show ? View.Pad(path, span) .. '  ' : path)
  var snippet = show ? Summary(item, room - span - 2) : {}
  var text = label .. get(snippet, 'text', '')
  if selected
    return View.Line(View.Pad(text, width), 'PmenuSel')
  endif
  if excluded
    return View.Line(text, 'Comment')
  endif
  var row = View.Line(text)
  View.Mark(row, 'MoreMsg', 1, panel.toggle_width)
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

def SameLine(a: dict<any>, b: dict<any>): bool
  return a.lnum == b.lnum && a.label ==# b.label
enddef

# The text provider sorts by path, line and UTF-16 column. Rebuild just
# the target line using the checked, filtered occurrences on it. A literal
# replacement may itself contain the search term, backslashes or ampersands.
def After(panel: dict<any>, source: string, gutter: string, room: number): dict<any>
  var active = panel.rows[panel.at]
  if get(active, 'excluded', false)
    return View.Line(Card.Clip('此项已排除，不参与替换', panel.width), 'Comment')
  endif
  var site = panel.snapshot
  var length = get(site, 'length', 0)
  var needle = strpart(source, site.col - 1, length)
  var first = panel.at
  while first > 0 && SameLine(active, panel.rows[first - 1])
    first -= 1
  endwhile
  var pieces: list<string> = []
  var offset = 0
  var units = 0
  var step = utf16idx(needle, length, true)
  var column = site.col
  for index in range(first, len(panel.rows) - 1)
    var item = panel.rows[index]
    if !SameLine(active, item)
      break
    endif
    if get(item, 'excluded', false)
      continue
    endif
    # Avoid rescanning a long Unicode prefix for every hit on the line.
    var pos = index == panel.at ? site.col - 1
      : offset + byteidxcomp(strpart(source, offset), item.character - units, true)
    if length <= 0 || pos < offset || strpart(source, pos, length) !=# needle
      return View.Line(Card.Clip('匹配已变化  ^R 刷新', panel.width), 'WarningMsg')
    endif
    add(pieces, strpart(source, offset, pos - offset))
    add(pieces, panel.replacement)
    if index < panel.at
      column += strlen(panel.replacement) - length
    endif
    offset = pos + length
    units = item.character + step
  endfor
  add(pieces, strpart(source, offset))
  var focus = Focus(join(pieces, ''), {col: column, length: strlen(panel.replacement)}, room)
  var row = View.Line(View.Pad(gutter .. focus.text, panel.width), 'CursorLine')
  View.Mark(row, 'MoreMsg', 1, strlen(gutter))
  if !empty(panel.replacement)
    View.Mark(row, 'MoreMsg', strlen(gutter) + focus.offset + 1, focus.length)
  endif
  return row
enddef

# A call site can belong to a different file than its list entry.
export def Excerpt(panel: dict<any>, rows: list<dict<any>>, height: number, location: dict<any>)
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
  var stale = buf > 0 && (!bufloaded(buf) || getbufvar(buf, 'changedtick') != get(site, 'tick', -1))
  if stale
    buf = 0
    add(rows, View.Line(Card.Clip('目标已变化  ^R 刷新', width), 'WarningMsg'))
  else
    var modified = buf > 0 && getbufvar(buf, '&modified')
    var range = printf('%s%d–%d', modified ? '[+]  ' : '', top, end)
    var room = width - strwidth(range) - 1
    var label = room >= 12 ? View.Pad(Location(location, room), room) .. ' ' .. range
      : Location(location, width)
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
      if Editing(panel) && !stale
        var added = '+' .. repeat(' ', digits + strwidth('▶')) .. ' │ '
        add(rows, After(panel, source, added, available))
        panel.preview_count += 1
      endif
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
      add(rows, Result(panel, index))
    endfor
  endif
  if preview
    var size = min([13, room - visible - 1 - (Editing(panel) ? 1 : 0)])
    Excerpt(panel, rows, size, panel.rows[panel.at])
  elseif count > 0 && !empty(panel.error) && room > visible
    add(rows, View.Line(Card.Clip(Card.Display(panel.error), width), 'WarningMsg'))
  endif
  add(rows, View.Line(Hints(panel), 'Type'))
  # Keep results stationary as the pointer moves between short and long files.
  var extent = preview && count > 1 ? min([height, top + visible + (Editing(panel) ? 15 : 14)]) : len(rows)
  popup_move(panel.id, {line: max([1, (&lines - extent - 2) / 2 + 1])})
  View.Draw(panel, rows, count > 0 ? top + panel.at - first : top, first, top, visible)
enddef
