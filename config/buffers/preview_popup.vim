vim9script

import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card

const HINTS = ['↑↓ 翻看  Enter 打开  F1 帮助  Esc 返回', 'Enter 打开  F1  Esc 返回',
  'Enter 打开  Esc', 'Enter  Esc', 'Esc']
const GUIDE = ['Enter  打开原位置', 'j/k    向下或向上滚动', '滚轮   滚动一行',
  'PgUp/Dn 翻页', 'Home/End 首尾', '.      回到标记行', 'Esc    返回列表', 'F1     返回预览']

def Title(menu: dict<any>, last: number): string
  var width = menu.width
  var range = printf('%d–%d/%d', menu.first, last, len(menu.lines))
  var name = (width >= 72 ? menu.label : '') .. '预览' .. menu.modified
  var room = width - strwidth(name .. menu.position .. range) - 8
  if room < 8
    range = ''
    room = width - strwidth(name .. menu.position) - 4
  endif
  if room > 3
    name ..= ' ' .. Card.Clip(menu.name, max([4, room - (room > 26 ? 14 : 0)]), true)
  endif
  return View.MenuTitle(menu, name .. ' ' .. menu.position, width, range, HINTS)
enddef

# Scrolling changes only this snapshot's viewport. Keep the original line
# and byte column marked, including on tabs, wide text and clipped lines.
def Render(id: number, menu: dict<any>, current: number = 1)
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
    var room = menu.width - strwidth(prefix)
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
  popup_setoptions(id, {title: Title(menu, last)})
  setwinvar(id, 'vimrc_preview_first', menu.first)
enddef

def Activate(menu: dict<any>, id: number, _: string)
  popup_close(id)
  menu.Accept()
enddef

def Handle(menu: dict<any>, id: number, key: string): bool
  if View.GuideKey(menu, id, key, GUIDE)
    return true
  endif
  if index(["\<Esc>", "\<C-C>", "\<C-L>", 'P', 'q'], key) >= 0
    popup_close(id)
  elseif index(["\<CR>", "\<kEnter>"], key) >= 0
    Activate(menu, id, 'Enter')
  else
    var first = menu.first
    var wheel = keytrans(key)
    if index(['j', "\<Down>", "\<C-N>"], key) >= 0 || wheel =~# 'ScrollWheelDown>$'
      first += 1
    elseif index(['k', "\<Up>", "\<C-P>"], key) >= 0 || wheel =~# 'ScrollWheelUp>$'
      first = max([1, first - 1])
    elseif key ==# "\<PageDown>" || key ==# "\<PageUp>"
      first = max([1, first + (key ==# "\<PageDown>" ? 1 : -1) * max([1, menu.height - 1])])
    elseif key ==# "\<Home>" || key ==# "\<End>"
      first = key ==# "\<Home>" ? 1 : len(menu.lines)
    elseif key ==# '.'
      first = 0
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
    lnum: row, column: col, position: printf('%d:%d', row, col), first: 0,
    controls: [['Enter', ' 打开']], Activate: Activate, Accept: Accept}
  var id = popup_create([''], {filter: function(Handle, [menu]), zindex: 250, mapping: false,
    drag: false, wrap: false, scrollbar: false, border: [], highlight: 'Pmenu',
    moved: [line('.'), 1, col('$')]})
  try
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
