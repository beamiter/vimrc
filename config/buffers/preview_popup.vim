vim9script

import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card

def Hints(tip: string): list<string>
  return [tip .. '  Enter 打开  ^V 左右  ^X 上下  F1 帮助  Esc 返回',
    tip .. ' Enter 打开 ^V 左右 ^X 上下 F1 Esc', tip .. '  Enter 打开  ^V ^X  F1  Esc',
    tip .. ' Enter 打开 F1 Esc', tip .. '  Enter 打开', 'Enter 打开  Esc', 'Enter  Esc', 'Esc']
enddef

const HINTS = Hints('单击选字')
const SELECTED = Hints('. 原位')
const GUIDE = ['单击   选择源码字符', '行号   选择首个非空字符', '双击   打开选中位置',
  'Enter  打开', 'Ctrl-V 左右分屏', 'Ctrl-X 上下分屏', 'J/K    选下一行或上一行',
  '← →    逐字选择', '.      恢复原位置', 'j/k    向下或向上滚动', '滚轮   滚动一行',
  'PgUp/Dn 翻页', 'Home/End 首尾', 'Esc    返回列表', 'F1     返回预览']
const TITLE_KEYS = {Enter: "\<CR>", '^V': "\<C-V>", '^X': "\<C-X>"}

def Title(menu: dict<any>, last: number): string
  var width = menu.width
  var range = printf('%d–%d/%d', menu.first, last, len(menu.lines))
  var name = (width >= 72 ? menu.label : '') .. '预览' .. menu.modified
  var location = printf('%d:%d', menu.lnum, menu.column)
  var position = (menu.selected ? '选中 ' : '') .. location
  if strwidth(name .. position) + 2 > width
    return View.MenuTitle(menu, strwidth(position) < width ? position : location, width, '', ['Esc'])
  endif
  var room = width - strwidth(name .. position .. range) - 8
  if room < 8
    range = ''
    room = width - strwidth(name .. position) - 4
  endif
  if room > 3
    name ..= ' ' .. Card.Clip(menu.name, room > 26 ? max([16, room - 46]) : room, true)
  endif
  return View.MenuTitle(menu, name .. ' ' .. position, width, range, menu.selected ? SELECTED : HINTS)
enddef

# Scrolling moves only the viewport. Keep the destination and the
# original position separate so browsing never commits a jump.
def Render(id: number, menu: dict<any>, current: number = 1)
  menu.pressed = ''
  if View.ShowGuide(menu, id, current)
    return
  endif
  View.MenuColors(id, [])
  menu.width = View.Width(104)
  var count = len(menu.lines)
  menu.height = View.MenuFrame(id, menu.width, max([1, min([17, &lines - 5])]), count, false, true)
  var first = menu.first == 0 ? menu.lnum - menu.height / 2 : menu.first
  menu.first = max([1, min([first, count - menu.height + 1])])
  var last = min([count, menu.first + menu.height - 1])
  var digits = strlen(string(count))
  var gutter = 0
  var rows: list<dict<any>> = []
  var buf = menu.buf > 0 && getbufvar(menu.buf, 'changedtick', -1) == menu.tick ? menu.buf : 0
  for n in range(menu.first, last)
    var target = n == menu.lnum
    var prefix = printf('%s %*d │ ', target ? '>' : ' ', digits, n)
    # Leave room for a wide glyph and clipped text on both sides, even
    # with five-digit line numbers in a narrow vertical split.
    if menu.width - strwidth(prefix) < 4
      prefix = (target ? '>' : ' ') .. (menu.width >= digits + 6 ? printf('%*d ', digits, n) : '')
    endif
    gutter = strwidth(prefix)
    var room = menu.width - gutter
    var text = menu.lines[n - 1]
    if target && room >= 4
      var focus = Card.Focus(text, menu.column, room)
      var row = View.Line(View.Pad(prefix .. focus.text, menu.width), 'CursorLine')
      View.Mark(row, 'Title', 1, strlen(prefix))
      View.Mark(row, 'IncSearch', strlen(prefix) + focus.offset + 1, focus.length)
      add(rows, row)
    else
      add(rows, View.SourceLine(n, prefix, text, room, buf))
    endif
  endfor
  View.MenuRows(id, rows, 1, menu.height)
  menu.hit = {first: menu.first, top: 1, count: len(rows), at: menu.lnum, step: 0, columns: true,
    gutter: gutter}
  popup_setoptions(id, {title: Title(menu, last)})
  setwinvar(id, 'vimrc_preview_first', menu.first)
enddef

def Select(menu: dict<any>, row: number, column: number)
  menu.selected = true
  menu.lnum = row
  menu.column = column
  menu.first = View.First(row - 1, len(menu.lines), menu.height, menu.first - 1) + 1
  Render(menu.id, menu)
enddef

def Pick(menu: dict<any>, row: number, _: number, cell: number)
  # A double-click on padding or an ellipsis must not accept the old mark.
  menu.hit.picked = false
  if cell < 0 || cell >= menu.width
    return
  endif
  var text = menu.lines[row - 1]
  var gutter = menu.hit.gutter
  var column = cell < gutter || (empty(text) && cell == gutter) ? max([1, match(text, '\S') + 1])
    : Card.Focus(text, row == menu.lnum ? menu.column : 1, menu.width - gutter, cell - gutter).column
  if column > 0
    Select(menu, row, column)
    menu.hit.picked = true
  endif
enddef

def Reset(menu: dict<any>)
  menu.lnum = menu.original[0]
  menu.column = menu.original[1]
  menu.first = 0
  menu.selected = false
  Render(menu.id, menu)
enddef

# The owning picker resolves its own window first. An autocommand handling
# the open can still redirect the edit or change the text under the mark.
def Place(menu: dict<any>)
  if !empty(&buftype) || expand('%:p') !=# menu.path || line('$') < menu.lnum
      || getline(menu.lnum) !=# menu.lines[menu.lnum - 1]
    g:VimrcWarn('打开的内容已变化，未移动光标')
    return
  endif
  normal! m'
  cursor(menu.lnum, menu.column)
  normal! zvzz
enddef

def Activate(menu: dict<any>, id: number, action: string)
  if action ==# '.'
    Reset(menu)
    return
  endif
  var split = get({"\<C-V>": 'vsplit', "\<C-X>": 'split'}, action, '')
  popup_close(id)
  if !menu.selected && empty(split)
    # An ordinary Enter still reuses a newer live view.
    menu.Accept()
  elseif g:VimrcPreviewText(menu.path).lines !=# menu.lines
    g:VimrcWarn('文件内容已变化，请重新预览')
  else
    menu.Accept(split, function(Place, [menu]))
  endif
enddef

def Handle(menu: dict<any>, id: number, event: string): bool
  if View.GuideKey(menu, id, event, GUIDE)
    return true
  endif
  var wheel = keytrans(event)
  var scrolling = wheel =~# 'ScrollWheel\%(Up\|Down\)>$'
  var key = scrolling ? event : View.Pointer(menu, event, function(Pick, [menu]))
  if event ==# "\<LeftMouse>" && !get(menu.hit, 'picked', false)
    menu.hit.step = 0
  endif
  if index(["\<Esc>", "\<C-C>", "\<C-L>", 'P', 'q'], key) >= 0
    popup_close(id)
  elseif index(["\<CR>", "\<kEnter>", "\<C-V>", "\<C-X>", '.'], key) >= 0
    Activate(menu, id, key)
  elseif key ==# 'J' || key ==# 'K'
    var row = min([len(menu.lines), max([1, menu.lnum + (key ==# 'J' ? 1 : -1)])])
    Select(menu, row, max([1, match(menu.lines[row - 1], '\S') + 1]))
  elseif index(["\<Left>", "\<Right>", "\<Tab>", "\<S-Tab>"], key) >= 0
    var text = menu.lines[menu.lnum - 1]
    var delta = key ==# "\<Right>" || key ==# "\<Tab>" ? 1 : -1
    var index = charidx(text, menu.column - 1) + delta
    var offset = index < 0 ? -1 : byteidx(text, index)
    if offset >= 0 && offset < strlen(text)
      Select(menu, menu.lnum, offset + 1)
    endif
  else
    var first = menu.first
    if scrolling
      menu.hit.step = 0
    endif
    if index(['j', "\<Down>", "\<C-N>"], key) >= 0 || wheel =~# 'ScrollWheelDown>$'
      first += 1
    elseif index(['k', "\<Up>", "\<C-P>"], key) >= 0 || wheel =~# 'ScrollWheelUp>$'
      first = max([1, first - 1])
    elseif key ==# "\<PageDown>" || key ==# "\<PageUp>"
      first = max([1, first + (key ==# "\<PageDown>" ? 1 : -1) * max([1, menu.height - 1])])
    elseif key ==# "\<Home>" || key ==# "\<End>"
      first = key ==# "\<Home>" ? 1 : len(menu.lines)
    endif
    if first != menu.first
      menu.first = first
      Render(id, menu)
    endif
  endif
  return true
enddef

# A separate, higher popup leaves the source picker and its query intact.
# The caller owns navigation and checks that its selection is still valid.
def g:VimrcShowTextPreview(path: string, lnum: number, column: number, Accept: func, label: string = ''): number
  if &columns < 20 || &lines < 7
    g:VimrcWarn('请先扩大编辑窗口')
    return 0
  endif
  var snapshot = g:VimrcPreviewText(path)
  if !empty(snapshot.error)
    g:VimrcWarn(snapshot.error)
    return 0
  endif
  var buf = snapshot.buf
  var row = max([1, min([len(snapshot.lines), lnum])])
  var text = snapshot.lines[row - 1]
  var col = empty(text) ? 1 : byteidx(text, charidx(text, max([0, min([strlen(text), column]) - 1]))) + 1
  var menu: dict<any> = {lines: snapshot.lines, buf: buf, tick: buf > 0 ? getbufvar(buf, 'changedtick') : 0,
    name: Card.Display(fnamemodify(path, ':~:.')), label: empty(label) ? '' : label .. ' · ',
    modified: buf > 0 && getbufvar(buf, '&modified') ? ' [+]' : '',
    path: path, lnum: row, column: col, original: [row, col], selected: false, first: 0,
    controls: [['Enter', ' 打开'], ['^V', ' 左右'], ['^X', ' 上下'], ['.', ' 原位']],
    title_keys: TITLE_KEYS, Activate: Activate, Accept: Accept}
  var id = popup_create([''], {filter: function(Handle, [menu]), zindex: 250, mapping: false,
    drag: false, wrap: false, scrollbar: false, border: [], highlight: 'Pmenu',
    moved: [line('.'), 1, col('$')]})
  try
    menu.id = id
    setwinvar(id, 'vimrc_text_preview', 1)
    View.SetupMenu(id, menu, function(Render, [id, menu]), true)
    if has('textprop')
      prop_type_add('JVidePickerIncSearch', {bufnr: winbufnr(id), highlight: 'IncSearch', priority: 30})
    endif
    Render(id, menu)
  catch
    popup_close(id)
    throw 'JVide preview: ' .. v:exception
  endtry
  return id
enddef
