vim9script

import '../workbench/inspector_card.vim' as Card
import '../workbench/picker_view.vim' as View
import './peek_view.vim' as Peek

const KINDS = {Function: '函数', Method: '方法', Constructor: '构造器',
  Class: '类', Interface: '接口', Struct: '结构体', Module: '模块',
  Namespace: '命名空间', Variable: '变量', Property: '属性', Field: '字段',
  Operator: '运算符', File: '文件', Event: '事件', Constant: '常量'}

# Keep the work per wheel event bounded even for long qualified names and
# deep paths. Include one extra character so Clip can insert its ellipsis.
def Tail(text: string, width: number): string
  var start = max([0, strchars(text, true) - width - 1])
  return Card.Clip(Card.Display(strcharpart(text, start, width + 1, true)), width, true)
enddef

def Heading(panel: dict<any>): dict<any>
  var count = len(panel.rows)
  var size = printf('%d/%d%s', count > 0 ? panel.at + 1 : 0, count, panel.limited ? '+' : '')
  var direction = panel.direction ==# 'incoming' ? '调用者' : '被调用者'
  if panel.skipped > 0
    var skipped = printf('跳过 %d   ', panel.skipped)
    if strwidth(skipped .. size .. direction) + 12 <= panel.width
      size = skipped .. size
    endif
  endif
  var room = panel.width - strwidth(size) - 1
  if room < strwidth(direction)
    return View.Line(direction, 'Title')
  endif
  # A direction switch affects the current level only. Keep the navigation
  # history neutral and the current root visible when the path gets long.
  var trail = panel.roots ? '选择起点' : join(panel.trail, ' / ')
  var name = direction .. ' · '
  var available = room - strwidth(name)
  var title = empty(trail) || available < 3 ? direction : name .. Tail(trail, available)
  return View.Line(View.Pad(title, room) .. ' ' .. size, 'Title')
enddef

def Filter(panel: dict<any>): dict<any>
  var state = ''
  if !panel.roots && !empty(panel.rows)
    var count = len(panel.rows[panel.at].sites)
    state = panel.definition || count == 0 ? '声明' : printf('调用点 %d/%d', panel.site + 1, count)
  endif
  var room = panel.width - strwidth(state) - 1
  if empty(state) || room < 10
    state = ''
    room = panel.width
  endif
  var field = empty(panel.query) ? '输入筛选▏' : '筛选 ' .. Card.Display(panel.query) .. '▏'
  var prompt = Card.Clip(field, room, true)
  var row = View.Line(empty(state) ? prompt : View.Pad(prompt, room) .. ' ' .. state)
  View.Mark(row, empty(panel.query) ? 'Comment' : 'Special', 1, strlen(prompt))
  View.Mark(row, 'Identifier', strlen(row.text) - strlen(state) + 1, strlen(state))
  return row
enddef

def Result(panel: dict<any>, index: number): dict<any>
  var item = panel.rows[index]
  var selected = index == panel.at
  var prefix = selected ? '› ' : repeat(' ', strwidth('› '))
  var room = panel.width - strwidth(prefix)
  var file = ''
  if room >= 22
    var path = printf('%s:%d:%d', item.label, item.lnum, item.character + 1)
    file = Tail(path, room * 2 / 5)
    file = repeat(' ', room * 2 / 5 - strwidth(file) + 2) .. file
  endif
  var sites = ''
  if !panel.roots && room >= 30
    var count = empty(item.sites) ? '' : printf('%d 处', len(item.sites))
    sites = View.Pad(count, 8)
  endif
  var kind = ''
  if room >= 46
    kind = View.Pad(Card.Display(get(KINDS, item.kind, item.kind)), 8) .. '  '
  endif
  var gap = empty(sites) && empty(kind) ? '' : '  '
  var span = room - strwidth(file .. sites .. kind .. gap)
  var name = Tail(item.name, span)
  var label = name
  var detail = get(item, 'detail', '')
  if !empty(detail) && detail !=# item.label && span - strwidth(name) >= 12
    label ..= '  ' .. Card.Display(detail)
  endif
  var left = prefix .. View.Pad(label, span) .. gap
  var text = left .. kind .. sites .. file
  if selected
    return View.Line(text, 'PmenuSel')
  endif
  var row = View.Line(text)
  View.Mark(row, 'Function', strlen(prefix) + 1, strlen(name))
  View.Mark(row, 'Comment', strlen(prefix .. name) + 1, strlen(left .. kind) - strlen(prefix .. name))
  View.Mark(row, 'MoreMsg', strlen(left .. kind) + 1, strlen(sites))
  return row
enddef

def Hints(panel: dict<any>): string
  if panel.width < 20
    return !empty(panel.rows) ? 'Enter  Esc' : !empty(panel.query) ? '^U  Esc' : 'Esc'
  endif
  var actions: list<string> = []
  var back = !empty(get(panel, 'parent', {})) || len(panel.trail) > 1
  if !empty(panel.rows)
    if panel.roots
      add(actions, 'Enter 选择起点')
    else
      extend(actions, ['Enter 跳转', '→ 深入'])
      if back
        add(actions, '← 返回')
      endif
      var count = len(panel.rows[panel.at].sites)
      if count > 1
        add(actions, '^J/^K 换调用点')
      endif
      if count > 0
        add(actions, panel.definition ? '^F 调用点' : '^F 声明')
      endif
    endif
  elseif back
    add(actions, '← 返回')
  endif
  if !empty(panel.query)
    add(actions, '^U 清空')
  endif
  add(actions, '^T 方向')
  if !empty(panel.rows) && !panel.roots
    extend(actions, ['^V 分屏', '^Q 导出', '^L 位置'])
  endif
  add(actions, '^R 刷新')
  if panel.preview_count > 0 && panel.preview_count < len(panel.snapshot.lines)
    add(actions, '^D/^Y 滚动')
  endif
  while !empty(actions) && strwidth(join(actions + ['Esc 关闭'], '  ')) > panel.width
    remove(actions, -1)
  endwhile
  return join(actions + ['Esc 关闭'], '  ')
enddef

export def Draw(panel: dict<any>, previous: number = -1)
  var count = len(panel.rows)
  var width = panel.width
  var height = min([24, &lines - 4])
  var rows: list<dict<any>> = [Heading(panel)]
  if height >= 4
    add(rows, Filter(panel))
  elseif !empty(panel.query)
    rows[0] = Filter(panel)
  endif
  if count > 0 && !empty(panel.message) && height >= 5
    add(rows, View.Line(Card.Clip(Card.Display(panel.message), width), 'WarningMsg'))
  endif
  var top = len(rows) + 1
  var room = height - top
  var preview = room >= 6 && width >= 24 && count > 0
  panel.list_height = min([8, preview ? room * 2 / 5 : room])
  panel.preview_top = 0
  panel.preview_count = 0
  var first = View.First(panel.at, count, panel.list_height, previous)
  var visible = min([count, panel.list_height])
  if count == 0
    var message = empty(panel.message) ? '没有匹配项，^U 清空筛选' : panel.message
    add(rows, View.Line(Card.Clip(Card.Display(message), width), 'Comment'))
  else
    for index in range(first, first + visible - 1)
      add(rows, Result(panel, index))
    endfor
  endif
  if preview
    Peek.Excerpt(panel, rows, min([11, room - visible - 1]), panel.target)
  elseif count > 0 && !empty(panel.error) && room > visible
    add(rows, View.Line(Card.Clip(Card.Display(panel.error), width), 'WarningMsg'))
  endif
  add(rows, View.Line(Hints(panel), 'Type'))
  # Keep rows under the pointer when a different site has a shorter excerpt.
  var extent = preview && count > 1 ? min([height, top + visible + 12]) : len(rows)
  popup_move(panel.id, {line: max([1, (&lines - extent - 2) / 2 + 1])})
  View.Draw(panel, rows, count > 0 ? top + panel.at - first : top, first, top, visible)
enddef
