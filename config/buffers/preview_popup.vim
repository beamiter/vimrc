vim9script

import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card
import './preview_search.vim' as Search

def Hints(tip: string): list<string>
  return [tip .. '  / 查找  * 取词  Enter 打开  ^V 左右  ^X 上下  F1  Esc',
    tip .. '  / 查找  Enter 打开  ^V 左右  ^X 上下  F1  Esc',
    tip .. ' / 查找 Enter 打开 ^V 左右 ^X 上下 F1 Esc',
    tip .. ' Enter 打开 ^V 左右 ^X 上下 F1 Esc', tip .. ' Enter 打开 / 查找 F1 Esc',
    tip .. ' Enter 打开 F1 Esc', '/ 查找  Enter 打开', 'Enter 打开  Esc', 'Enter  Esc', 'Esc']
enddef

const HINTS = Hints('单击选字')
const SELECTED = Hints('. 原位')
const BROWSE = ['[ 上个  ] 下个  / 查找  * 取词  Enter 打开  ^V 左右  ^X 上下  F1  Esc',
  '[ 上个 ] 下个 / 查找 * 取词 Enter 打开 ^V 左右 ^X 上下 F1',
  '[ 上个 ] 下个 / 查找 * 取词 Enter 打开 F1',
  '[ 上个  ] 下个  / 查找  Enter 打开  F1  Esc', '[ 上个 ] 下个 / 查找 Enter 打开',
  '[ 上个 ] 下个 Enter 打开', '[ 上个 ] 下个', '[ ]  Enter', '[ ]']
const BROWSE_SELECTED = ['[ 上个  ] 下个  / 查找  * 取词  . 原位  Enter 打开  ^V 左右  ^X 上下  F1  Esc',
  '[ 上个 ] 下个 / 查找 * 取词 . 原位 Enter 打开 F1', '[ 上个 ] 下个 / 查找 . 原位 Enter 打开'] + BROWSE
const BROWSE_FOUND = ['[ 上个  ] 下个  N 上一处  n 下一处  / 查找  Enter 打开  F1  Esc',
  '[ 上个 ] 下个 N 上一处 n 下一处 Enter 打开', '[ ]  N 上一处  n 下一处  Enter 打开',
  '[ 上个 ] 下个 Enter 打开', '[ ]  N n  Enter 打开', '[ ]  Enter 打开', 'Enter 打开', 'Enter']
const BROWSE_MISS = ['[ 上个  ] 下个  / 查找  . 原位  F1  Esc', '[ 上个 ] 下个 / 查找 . 原位',
  '[ ]  / 查找  . 原位', '[ ]  . 原位', '. 原位', '.']
const GUIDE = ['单击   选择源码字符', '行号   选择首个非空字符', '双击   打开选中位置',
  '/      在预览中查找', 'n/N    下一处或上一处',
  '*/#    取词查找下一处或上一处',
  'Enter  打开', 'Ctrl-V 左右分屏', 'Ctrl-X 上下分屏', 'J/K    选下一行或上一行',
  '← →    逐字选择', '.      恢复原位置', 'j/k    向下或向上滚动', '滚轮   滚动一行',
  'PgUp/Dn 翻页', 'Home/End 首尾', 'Esc    返回列表', 'F1     返回预览']
const FIND_GUIDE = ['输入   按字面查找', '大写   区分大小写', '↑ ↓    上一处或下一处', 'Ctrl-U 清空查找',
  'Enter  选中并继续预览', 'Esc    取消查找', 'F1     返回查找']
const FIND_HINTS = ['↑ 上一处  ↓ 下一处  Enter 选中  ^U 清空  F1  Esc 返回',
  '↑ 上一处 ↓ 下一处 Enter 选中 Esc', 'Enter 选中  Esc', 'Enter  Esc', 'Esc']
const FOUND_HINTS = ['N 上一处  n 下一处  / 查找  Enter 打开  ^V 左右  ^X 上下  F1  Esc',
  'N 上一处  n 下一处  / 查找  Enter 打开  F1  Esc', 'N 上一处 n 下一处 Enter 打开', 'Enter 打开', 'Enter']
const TITLE_KEYS = {Enter: "\<CR>", '^V': "\<C-V>", '^X': "\<C-X>", '^U': "\<C-U>",
  '↑': "\<Up>", '↓': "\<Down>"}

def Title(menu: dict<any>, last: number): string
  var width = menu.width
  var range = printf('%d–%d/%d', menu.first, last, len(menu.lines))
  var browsing = !empty(menu.browse)
  var name = (browsing ? printf('预览 %d/%d', menu.browse.at, menu.browse.count)
    : (width >= 72 ? menu.label : '') .. '预览') .. menu.modified
  var location = printf('%d:%d', menu.lnum, menu.column)
  var position = (menu.selected ? '选中 ' : '') .. location
  var find = menu.find
  # Retain file context while moving between previews, but leave the
  # match, its address and the confirmation button usable on narrow screens.
  var term = has_key(menu, 'saved') ? menu.query : get(find, 'query', '')
  var available = width - strwidth(term .. position) - 48
  if browsing && width >= 60
    available = max([12, available])
  endif
  var file = available >= 12 ? Card.Clip(menu.name, min([available, 24]), true) .. ' ' : ''
  if browsing && width >= 36 && width < 60 && !has_key(menu, 'saved')
    # A repeated match can have exactly the same address in every file.
    file = Card.Clip(menu.name, min([12, width - 28]), true) .. ' '
  endif
  if has_key(menu, 'saved')
    menu.controls = [['Enter', ' 选中'], ['↑', ' 上一处'], ['↓', ' 下一处'], ['^U', ' 清空']]
    var counter = find.total > 0 ? printf('%d/%d', find.at, find.total)
      : empty(menu.query) ? '' : '无匹配'
    var hints = find.total > 0 ? FIND_HINTS : ['^U 清空  F1  Esc 返回', '^U 清空  Esc', 'Esc']
    return View.MenuTitle(menu, '查找 ' .. file .. location, width, counter, hints, '/')
  endif
  menu.controls = [['Enter', ' 打开'], ['^V', ' 左右'], ['^X', ' 上下'], ['.', ' 原位'],
    ['[', ' 上个'], [']', ' 下个'], ['/', ' 查找'], ['*', ' 取词'], ['n', ' 下一处'], ['N', ' 上一处']]
  if find.total > 0
    var label = width >= 54 ? position .. '  /' .. Card.Clip(find.query, min([24, width / 4])) : position
    var heading = file .. label
    var counter = printf('%d/%d', find.at, find.total)
    if browsing && ((width >= 94 && strwidth(heading) <= width - 68) || width < 36)
      var progress = printf('%d/%d ', menu.browse.at, menu.browse.count)
      if strwidth(progress .. heading .. counter) + 2 <= width
        heading = progress .. heading
      endif
    endif
    if strwidth(heading .. counter) + 2 > width
      heading = location
    endif
    return View.MenuTitle(menu, heading, width, counter,
      browsing ? BROWSE_FOUND : FOUND_HINTS)
  elseif !empty(term)
    var prefix = width < 52 ? printf('%d/%d', menu.browse.at, menu.browse.count) : name
    var label = prefix .. ' ' .. file .. '/' .. Card.Clip(term, 18)
    if strwidth(label) + 15 > width
      return View.MenuTitle(menu, '无匹配', width, '', BROWSE_MISS)
    endif
    return View.MenuTitle(menu, label, width, '无匹配', BROWSE_MISS)
  endif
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
  return View.MenuTitle(menu, name .. ' ' .. position, width, range,
    browsing ? (menu.selected ? BROWSE_SELECTED : BROWSE) : menu.selected ? SELECTED : HINTS)
enddef

# Highlight the other hits in visible source only. Never search a gutter,
# clipped suffix or the spaces used to paint the rest of the active row.
def Highlight(row: dict<any>, prefix: string, text: string, room: number, find: dict<any>, at: number)
  var excerpt = strcharpart(text, 0, room + 1, true)
  var shown = strpart(row.text, strlen(prefix))
  var source = Card.Display(excerpt)
  var clipped = Card.Clip(source, room)
  if stridx(shown, clipped) != 0
    return
  endif
  var visible = strlen(clipped) - (source ==# clipped ? 0 : strlen('…'))
  for [first, last] in Search.Spans(excerpt, find)
    if first + 1 != at
      var start = strlen(Card.Display(strpart(excerpt, 0, first)))
      var stop = strlen(Card.Display(strpart(excerpt, 0, last)))
      if stop <= visible
        View.Mark(row, 'Search', strlen(prefix) + start + 1, stop - start)
      endif
    endif
  endfor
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
      var length = focus.length
      if menu.find.total > 0
        var match = Card.Display(menu.find.match)
        var visible = strpart(focus.text, focus.offset)
        length = stridx(visible, match) == 0 ? strlen(match) : max([length, strlen(visible) - strlen('…')])
      endif
      if menu.find.total > 0 || empty(get(menu.find, 'query', ''))
        View.Mark(row, 'IncSearch', strlen(prefix) + focus.offset + 1, length)
      endif
      add(rows, row)
    else
      add(rows, View.SourceLine(n, prefix, text, room, buf))
    endif
    if menu.find.total > 0 && menu.find.ends[n] > menu.find.ends[n - 1]
      Highlight(rows[-1], prefix, text, room, menu.find, target ? menu.column : 0)
    endif
  endfor
  View.MenuRows(id, rows, 1, menu.height)
  menu.hit = {first: menu.first, top: 1, count: len(rows), at: menu.lnum, step: 0, columns: true,
    gutter: gutter}
  popup_setoptions(id, {title: Title(menu, last)})
  setwinvar(id, 'vimrc_preview_first', menu.first)
enddef

def Select(menu: dict<any>, row: number, column: number)
  if has_key(menu, 'saved')
    remove(menu, 'saved')
    remove(menu, 'Cancel')
  endif
  menu.find = {total: 0}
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
  menu.find = {total: 0}
  menu.lnum = menu.original[0]
  menu.column = menu.original[1]
  menu.first = 0
  menu.selected = false
  Render(menu.id, menu)
enddef

def CancelFind(menu: dict<any>)
  extend(menu, remove(menu, 'saved'))
  remove(menu, 'Cancel')
  Render(menu.id, menu)
enddef

def StartFind(menu: dict<any>)
  menu.saved = {lnum: menu.lnum, column: menu.column, first: menu.first,
    selected: menu.selected, find: menu.find}
  menu.Cancel = CancelFind
  menu.find = {total: 0}
  menu.query = ''
  menu.caret = 0
  menu.history_index = 0
  Render(menu.id, menu)
enddef

def Step(menu: dict<any>, direction: number)
  if menu.find.total > 0
    Search.Step(menu.lines, menu.find, direction)
    menu.lnum = menu.find.row
    menu.column = menu.find.column
    menu.selected = true
    menu.first = 0
    Render(menu.id, menu)
  endif
enddef

def FindWord(menu: dict<any>, direction: number)
  var word = Search.Word(menu.lines[menu.lnum - 1], menu.column)
  if empty(word)
    g:VimrcInfo('请先选中长度不超过 80 的词')
    return
  endif
  menu.query = word
  menu.find = Search.Index(menu.lines, word, menu.lnum, menu.column, menu.folded)
  # The initial step selects the word under the mark. The second step
  # visits the adjacent occurrence in the requested direction.
  Search.Step(menu.lines, menu.find, 1)
  View.RememberQuery(menu)
  Step(menu, direction)
enddef

# Only a live handoff between two previews can carry search state.
# Remember addresses and a digest, never source text, buffer references
# or callbacks from earlier windows. Limit the trail for large projects.
def Browse(menu: dict<any>, direction: number)
  if empty(menu.browse)
    return
  endif
  var query = get(menu.find, 'query', '')
  filter(menu.views, (_, view) => view.path !=# menu.path)
  insert(menu.views, {path: menu.path, digest: sha256(join(menu.lines, "\n")), query: query,
    lnum: menu.lnum, column: menu.column, selected: menu.selected, first: menu.first})
  if len(menu.views) > 32
    remove(menu.views, -1)
  endif
  setwinvar(menu.id, 'vimrc_preview_trail', {views: menu.views, history: menu.query_history, query: query})
  try
    menu.browse.Move(menu.id, direction)
  finally
    if !empty(popup_getpos(menu.id))
      setwinvar(menu.id, 'vimrc_preview_trail', {})
    endif
  endtry
enddef

def Resume(menu: dict<any>, previous: number)
  var trail = getwinvar(previous, 'vimrc_preview_trail', {})
  if empty(trail)
    return
  endif
  menu.views = trail.views
  menu.query_history = trail.history
  var idx = indexof(menu.views, (_, view) => view.path ==# menu.path && view.query ==# trail.query)
  if idx >= 0
    var view = menu.views[idx]
    if view.digest ==# sha256(join(menu.lines, "\n"))
      menu.lnum = view.lnum
      menu.column = view.column
      menu.first = view.first
      menu.selected = view.selected
    endif
  endif
  if !empty(trail.query)
    menu.find = Search.Index(menu.lines, trail.query, menu.lnum, menu.column, menu.folded)
    if menu.find.total > 0
      Search.Step(menu.lines, menu.find, 1)
      menu.lnum = menu.find.row
      menu.column = menu.find.column
      menu.selected = true
    endif
  endif
enddef

def FindKey(menu: dict<any>, key: string)
  if key ==# "\<Esc>"
    CancelFind(menu)
  elseif key ==# "\<CR>" || key ==# "\<kEnter>"
    if menu.find.total > 0
      View.RememberQuery(menu)
      remove(menu, 'saved')
      remove(menu, 'Cancel')
      Render(menu.id, menu)
    elseif empty(menu.query)
      CancelFind(menu)
    endif
  elseif key ==# "\<Down>" || key ==# "\<C-N>"
    Step(menu, 1)
  elseif key ==# "\<Up>" || key ==# "\<C-P>"
    Step(menu, -1)
  elseif View.RecallQuery(menu, key) || View.EditQuery(menu, key)
    var saved = menu.saved
    menu.find = Search.Index(menu.lines, menu.query, saved.lnum, saved.column, menu.folded)
    if menu.find.total > 0
      Step(menu, 1)
    else
      # No stale target behind an empty or unmatched search.
      menu.lnum = saved.lnum
      menu.column = saved.column
      menu.first = saved.first
      menu.selected = saved.selected
      Render(menu.id, menu)
    endif
  endif
enddef

# The owning picker resolves its own window first. An autocommand handling
# the open can still redirect the edit or change the text under the mark.
def Place(menu: dict<any>)
  # An opening hook may change surrounding lines while leaving a duplicate
  # of the selected line at the same address. Check the whole snapshot.
  if !empty(&buftype) || expand('%:p') !=# menu.path || line('$') != len(menu.lines)
      || ((bufnr() != menu.buf || b:changedtick != menu.tick)
          && g:VimrcPreviewText(menu.path).lines !=# menu.lines)
    g:VimrcWarn('打开的内容已变化，未移动光标')
    return
  endif
  normal! m'
  cursor(menu.lnum, menu.column)
  normal! zvzz
enddef

def Activate(menu: dict<any>, id: number, action: string)
  if has_key(menu, 'saved')
    FindKey(menu, action)
  elseif action ==# '/'
    StartFind(menu)
  elseif action ==# 'n' || action ==# 'N'
    Step(menu, action ==# 'n' ? 1 : -1)
  elseif action ==# '*' || action ==# '#'
    FindWord(menu, action ==# '*' ? 1 : -1)
  elseif action ==# '[' || action ==# ']'
    Browse(menu, action ==# ']' ? 1 : -1)
  elseif action ==# '.'
    Reset(menu)
  else
    Open(menu, id, action)
  endif
enddef

def Open(menu: dict<any>, id: number, action: string)
  if menu.find.total == 0 && !empty(get(menu.find, 'query', ''))
    g:VimrcInfo('无匹配，请重新查找或按 . 复位')
    return
  endif
  if index(["\<CR>", "\<kEnter>", "\<C-V>", "\<C-X>"], action) < 0
    return
  endif
  var split = get({"\<C-V>": 'vsplit', "\<C-X>": 'split'}, action, '')
  popup_close(id)
  var current = g:VimrcPreviewText(menu.path)
  if !empty(current.error)
    # Plain Enter must not create an empty buffer for a vanished file.
    g:VimrcWarn(current.error)
  elseif !menu.selected && empty(split)
    # An ordinary Enter still reuses a newer live view.
    menu.Accept()
  elseif current.lines !=# menu.lines
    g:VimrcWarn('文件内容已变化，请重新预览')
  else
    menu.Accept(split, function(Place, [menu]))
  endif
enddef

def Handle(menu: dict<any>, id: number, event: string): bool
  var guide = has_key(menu, 'saved') ? FIND_GUIDE
    : empty(menu.browse) ? GUIDE : ['[ ]    上个或下个文件'] + GUIDE
  if View.GuideKey(menu, id, event, guide)
    return true
  endif
  var wheel = keytrans(event)
  var scrolling = wheel =~# 'ScrollWheel\%(Up\|Down\)>$'
  var key = scrolling ? event : View.Pointer(menu, event, function(Pick, [menu]))
  if event ==# "\<LeftMouse>" && !get(menu.hit, 'picked', false)
    menu.hit.step = 0
  endif
  if has_key(menu, 'saved') && !scrolling && key !=# "\<C-C>"
    FindKey(menu, key)
  elseif index(["\<Esc>", "\<C-C>", "\<C-L>", 'P', 'q'], key) >= 0
    popup_close(id)
  elseif index(["\<CR>", "\<kEnter>", "\<C-V>", "\<C-X>", '.', '[', ']', '/', 'n', 'N', '*', '#'], key) >= 0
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
def g:VimrcShowTextPreview(path: string, lnum: number, column: number, Accept: func,
    label: string = '', browse: dict<any> = {}): number
  if &columns < 20 || &lines < 7
    g:VimrcWarn('请先扩大编辑窗口')
    return 0
  endif
  var snapshot = g:VimrcPreviewText(path)
  if !empty(snapshot.error)
    if !get(browse, 'quiet', false)
      g:VimrcWarn(snapshot.error)
    endif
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
    browse: browse, views: [], find: {total: 0}, folded: [], query: '', caret: 0, query_history: [],
    title_keys: TITLE_KEYS, Activate: Activate, Accept: Accept}
  if get(browse, 'previous', 0) > 0
    Resume(menu, browse.previous)
  endif
  var id = popup_create([''], {filter: function(Handle, [menu]), zindex: 250, mapping: false,
    drag: false, wrap: false, scrollbar: false, border: [], highlight: 'Pmenu',
    moved: [line('.'), 0, col('$')]})
  try
    menu.id = id
    setwinvar(id, 'vimrc_text_preview', 1)
    View.SetupMenu(id, menu, function(Render, [id, menu]), true)
    if has('textprop')
      prop_type_add('JVidePickerIncSearch', {bufnr: winbufnr(id), highlight: 'IncSearch', priority: 30})
      prop_type_add('JVidePickerSearch', {bufnr: winbufnr(id), highlight: 'Search', priority: 15})
    endif
    Render(id, menu)
  catch
    popup_close(id)
    throw 'JVide preview: ' .. v:exception
  endtry
  return id
enddef
