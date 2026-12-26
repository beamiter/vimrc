vim9script

import './inspector_card.vim' as Card

# One opaque, Vim-owned window. Selection, headings, and source marks
# are real text properties, so Vim and the host paint the same rows.
const STYLES = ['Title', 'PmenuSel', 'Comment', 'Identifier', 'Special', 'MoreMsg',
  'WarningMsg', 'VimrcInspectorError', 'IncSearch', 'Type', 'Function', 'CursorLine', 'LineNr']

export def Changed()
  if exists('#User#JTermVim9PopupChanged')
    silent! doautocmd <nomodeline> User JTermVim9PopupChanged
  endif
enddef

export def Width(limit: number = 96): number
  return max([1, min([limit, &columns - 8])])
enddef

def Styles(id: number, names: list<string>)
  if has('textprop')
    for style in names
      var priority = style ==# 'IncSearch' ? 30 : style ==# 'CursorLine' ? 5 : 10
      prop_type_add('JVidePicker' .. style, {bufnr: winbufnr(id), highlight: style,
        priority: priority, combine: false})
    endfor
  endif
enddef

export def Open(name: string, width: number, Handler: func, Closed: func): number
  if &columns < 20 || &lines < 7
    g:VimrcWarn('请先扩大编辑窗口')
    return 0
  endif
  var id = popup_create([''], {minwidth: width, maxwidth: width, maxheight: &lines - 4,
    zindex: 200, mapping: false, filter: Handler, callback: Closed,
    padding: [1, 2, 1, 2], wrap: false, drag: false, scrollbar: false, highlight: 'Pmenu'})
  if id <= 0
    return 0
  endif
  try
    setwinvar(id, name, true)
    win_execute(id, 'noautocmd setlocal nonumber norelativenumber nowrap nolist nospell nofoldenable foldcolumn=0 signcolumn=no conceallevel=0')
    Styles(id, STYLES)
    if get(g:, 'jterm_vim9_popup_keys', false)
      setwinvar(id, 'jterm_native_popup_keys', 1)
      if get(g:, 'vimrc_native_picker', true)
        setwinvar(id, 'jterm_native_popup_kind', 'picker')
        setwinvar(id, 'jterm_native_popup', 1)
      endif
    endif
  catch
    popup_close(id)
    throw 'JVide picker: ' .. v:exception
  endtry
  return id
enddef

export def Mark(row: dict<any>, style: string, column: number = 1, length: number = -1)
  var room = strlen(row.text) - column + 1
  if has('textprop') && room > 0 && length != 0
    add(row.props, {type: 'JVidePicker' .. style, col: column, length: length < 0 ? room : min([length, room])})
  endif
enddef

export def Line(text: string, style: string = ''): dict<any>
  var row: dict<any> = {text: text, props: []}
  if !empty(style)
    Mark(row, style)
  endif
  return row
enddef

export def Pad(text: string, width: number): string
  var left = Card.Clip(text, max([0, width]))
  return left .. repeat(' ', max([0, width - strwidth(left)]))
enddef

export def Aligned(left: string, right: string, width: number): string
  var tail = strwidth(right)
  return tail + 10 < width ? Pad(left, width - tail - 1) .. ' ' .. right : Card.Clip(left, width)
enddef

# first is the controller's index of the first displayed item. top is its
# one-based popup buffer line. Replace the hit map on every redraw, so a
# refreshed test, debugger stop or filter invalidates an unfinished click.
export def Draw(panel: dict<any>, rows: list<dict<any>>, cursorline: number,
    first: number, top: number, count: number)
  popup_settext(panel.id, rows)
  win_execute(panel.id, printf('call cursor(%d, 1)', cursorline))
  panel.hit = {first: first, top: top, count: count, at: first + cursorline - top, step: 0}
  Changed()
enddef

const CLICK = ["\<LeftMouse>", "\<LeftRelease>", "\<2-LeftMouse>", "\<2-LeftRelease>"]
# Vim can carry a previous mouse click count over to the next wheel event.
const WHEEL = {
  "\<ScrollWheelDown>": 1, "\<2-ScrollWheelDown>": 1, "\<3-ScrollWheelDown>": 1, "\<4-ScrollWheelDown>": 1,
  "\<ScrollWheelUp>": -1, "\<2-ScrollWheelUp>": -1, "\<3-ScrollWheelUp>": -1, "\<4-ScrollWheelUp>": -1,
}

# Vim decodes double clicks using 'mousetime' and resolves the topmost popup
# and its padding. Only a complete gesture on one row can become Enter.
export def Pointer(panel: dict<any>, key: string, Move: func, Scroll: func = null_function): string
  if index(["\<Ignore>", "\<CursorHold>", "\<MouseMove>"], key) >= 0
    return ''
  endif
  var hit = panel.hit
  var expected = hit.step
  hit.step = 0
  var step = index(CLICK, key)
  var wheel = get(WHEEL, key, 0)
  if step < 0 && wheel == 0
    return key
  endif
  var mouse = getmousepos()
  var offset = mouse.line - hit.top
  if mouse.winid != panel.id
    return ''
  endif
  if offset < 0 || offset >= hit.count
    if wheel != 0 && Scroll != null_function
      Scroll(mouse.line, wheel)
    endif
  elseif wheel != 0
    Move(hit.at + wheel, hit.first)
  elseif step == 0
    if get(hit, 'columns', false)
      # Only the line preview accepts columns. Keep the press coordinate
      # across its redraw, even if the new focus clips a long line.
      Move(hit.first + offset, hit.first, mouse.screencol - popup_getpos(panel.id).core_col)
      panel.hit.press = mouse.screencol
    elseif hit.first + offset != hit.at
      Move(hit.first + offset, hit.first)
    endif
    panel.hit.step = 1
  elseif step == expected && hit.first + offset == hit.at && get(hit, 'press', mouse.screencol) == mouse.screencol
    if step == len(CLICK) - 1
      return "\<CR>"
    endif
    hit.step = step + 1
  endif
  return ''
enddef

# The border title and the scrollbar never consume a selectable buffer
# row. Use the user's colors and fall back to ASCII on double-width boxes.
export def SetupMenu(id: number, menu: dict<any>, Callback: func, preview: bool = false)
  var border = strwidth('─│┌┐┘└') == 6 ? '─│─│┌┐┘└' : '-|-|++++'
  popup_setoptions(id, {borderchars: split(border, '\zs'),
    borderhighlight: ['Title', 'LineNr', 'LineNr', 'LineNr']})
  win_execute(id, 'noautocmd setlocal scrolloff=0')
  setwinvar(id, 'VimrcMenuResize', Callback)
  setwinvar(id, 'VimrcMenuTty', g:VimrcDirectTerminal())
  if getwinvar(id, 'VimrcMenuTty', false) && has_key(menu, 'query')
    menu.caret = strchars(menu.query, true)
  endif
  if preview
    Styles(id, ['LineNr', 'Title', 'CursorLine', 'WarningMsg'])
  endif
enddef

def ResizeMenus()
  for id in popup_list()
    var Callback = getwinvar(id, 'VimrcMenuResize', null_function)
    if Callback != null_function
      Callback(line('.', id))
    endif
  endfor
enddef

augroup vimrc_menu_resize
  autocmd!
  autocmd VimResized * call ResizeMenus()
augroup END

# The physical TUI cursor is still in the source window. Avoid its whole
# character, including a wide glyph. Never override t_ve: popup_clear()
# and some exit paths bypass popup callbacks and cannot restore it.
export def MenuFrame(id: number, width: number, height: number, count: number,
    cursorline: bool, preview: bool = false): number
  var pad = &lines >= 22 ? 1 : 0
  var limit = height
  var options: dict<any> = {minwidth: width, maxwidth: width, cursorline: cursorline}
  if getwinvar(id, 'VimrcMenuTty', false)
    var cur = screenpos(win_getid(), line('.'), col('.'))
    var wide = width + 4 + (!preview && count > height ? 1 : 0)
    var tall = min([count, height]) + 2 + pad * 2
    var top = (&lines - tall) / 2 + 1
    var left = (&columns - wide) / 2 + 1
    # Zero keeps the corresponding axis centered, also after reflow.
    options.pos = 'topleft'
    options.line = 0
    options.col = 0
    if cur.row >= top && cur.row < top + tall && cur.endcol >= left && cur.col < left + wide
      var above = cur.row - 1
      var below = &lines - cur.row - &cmdheight
      var room = max([above, below])
      if cur.endcol + wide <= &columns
        options.col = cur.endcol + 1
      elseif cur.col > wide
        options.col = cur.col - wide
      elseif room >= 3
        # Retain all rows if possible, spending padding before reducing
        # the viewport. A preview must slice the buffer to this same size.
        if tall > room
          pad = 0
          limit = min([limit, room - 2])
          tall = min([count, limit]) + 2
        endif
        options.line = above > below ? cur.row - tall : cur.row + 1
      endif
    endif
  endif
  options.padding = [pad, 1, pad, 1]
  options.minheight = min([count, limit])
  options.maxheight = limit
  popup_setoptions(id, options)
  return limit
enddef

# In direct terminal sessions the popup title is the input field. Keep a
# character index in the query, with each combining mark part of its base.
# Widths here and in the title hit map are screen cells, not byte offsets.
def QueryHeading(menu: dict<any>, label: string, prompt: string, width: number): string
  var caret = strwidth('▏') == 1 ? '▏' : '|'
  var lead = width >= strwidth(label .. prompt) + 8 ? label .. '  ' : ''
  # Even a seven-cell title can show one CJK glyph on each side, the
  # insertion point and both clipping marks if we drop the prompt.
  if width >= 8 || strwidth(prompt .. menu.query) + 1 <= width
    lead ..= prompt
  endif
  var room = width - strwidth(lead) - 1
  var left = strcharpart(menu.query, 0, menu.caret, true)
  var right = strpart(menu.query, strlen(left))
  var before = Card.Clip(left, max([room / 2, room - strwidth(right)]), true)
  var after = Card.Clip(right, room - strwidth(before))
  # Clicking the two cells of a CJK glyph places the caret on the near
  # side. The marker itself occupies a cell without consuming a character.
  var hits: list<number> = []
  var marker = strchars(before, true)
  for [i, glyph] in items(split(before, '\zs') + [caret] + split(after, '\zs'))
    var at = menu.caret + i - marker - (i > marker ? 1 : 0)
    add(hits, at)
    if strwidth(glyph) == 2
      add(hits, at + 1)
    endif
  endfor
  menu.field.start = 1 + strwidth(lead)
  menu.field.hits = hits
  return lead .. before .. caret .. after
enddef

# Fit whole hints even when the counter gains a digit. In a narrow window
# prioritize the insertion point over the label, then the result count.
export def MenuTitle(menu: dict<any>, name: string, width: number, counter: string, hints: list<string>,
    prompt: string = ''): string
  menu.buttons = {}
  menu.field = {}
  var heading = ' ' .. name
  if !empty(prompt) && has_key(menu, 'caret')
    menu.field = {name: name, width: width, counter: counter, hints: hints, prompt: prompt}
    var room = width - strwidth(counter) - 1
    if get(menu, 'history_index', 0) > 0
      var note = printf('  历史 %d/%d', menu.history_index, len(menu.query_history))
      if strwidth(heading .. note .. prompt) + max([8, strwidth(menu.query) + 3]) <= room
        heading ..= note
      endif
    endif
    if room < 5 || (room < 8 && strwidth(prompt .. menu.query) + 1 > room)
      return QueryHeading(menu, heading, prompt, width)
    endif
    heading = QueryHeading(menu, heading, prompt, room)
  elseif !empty(prompt)
    var query = prompt .. menu.query
    var room = width - strwidth(heading .. counter) - 4
    if room >= 6
      heading ..= '  ' .. Card.Clip(query, room, true)
    elseif strwidth(query .. counter) + 1 <= width
      heading = query
    else
      return Card.Clip(query, width, true)
    endif
  endif
  # A static heading can itself switch context. Match its complete cell
  # range separately from the hints, including spaces inside a path.
  if empty(prompt) && has_key(menu, 'heading_action') && strwidth(heading) <= width
    menu.buttons[menu.heading_action] = [2, 2 + strwidth(name)]
  endif
  var pad = !empty(menu.field) && width < 26 ? 0 : 1
  for hint in hints
    var prefix = heading .. (width < 26 ? ' ' : '  ')
    var left = prefix .. hint
    if strwidth(left .. counter) + pad + 1 <= width
      # Only the hints are buttons, never "F1" or "Esc" in a search.
      for [key, label] in [['F1', ' 帮助'], ['Esc', ' 返回']] + get(menu, 'controls', [])
        # Match whole keys so the s in Esc is never a launch button.
        var offset = stridx(' ' .. hint .. ' ', ' ' .. key .. ' ')
        if offset >= 0
          var start = 1 + strwidth(prefix .. strpart(hint, 0, offset))
          var text = stridx(hint, key .. label) == offset ? key .. label : key
          menu.buttons[key] = [start, start + strwidth(text)]
        endif
      endfor
      return Pad(left, width - strwidth(counter) - pad) .. counter .. repeat(' ', pad)
    endif
  endfor
  if strwidth(heading .. counter) + 1 <= width
    return Pad(heading, width - strwidth(counter)) .. counter
  endif
  return Card.Clip(heading, width, true)
enddef

# Remember only confirmed input. Re-rank actions against the live catalog
# and resolve relative line addresses from the new source on every recall.
export def RememberQuery(menu: dict<any>)
  if !has_key(menu, 'caret') || empty(trim(menu.query))
    return
  endif
  var entries = menu.query_history
  filter(entries, (_, query) => query !=# menu.query)
  insert(entries, menu.query)
  if len(entries) > 20
    remove(entries, -1)
  endif
enddef

# Index zero is the in-progress draft. Keep that draft local to this popup.
export def RecallQuery(menu: dict<any>, key: string): bool
  # Some hosts reserve modified arrows for scrolling their own viewport.
  var older = key ==# "\<C-Up>" || key ==# "\<C-R>"
  if !has_key(menu, 'caret') || (!older && key !=# "\<C-Down>" && key !=# "\<C-Y>")
    return false
  endif
  var entries = menu.query_history
  var at = get(menu, 'history_index', 0)
  var next = at + (older ? 1 : -1)
  if next < 0 || next > len(entries)
    return false
  endif
  if at == 0
    menu.draft = {query: menu.query, caret: menu.caret}
  endif
  menu.history_index = next
  menu.query = next == 0 ? menu.draft.query : entries[next - 1]
  menu.caret = next == 0 ? menu.draft.caret : strchars(menu.query, true)
  return true
enddef

# Match the host and SimpleFinder convention of 1-based byte columns.
# Vim aligns cursor() inside a UTF-8 character to the character's start.
export def Address(query: string, anchor: number, last: number): list<number>
  if query !~# '^[+-]\=\d\{1,9}\%(:\d\{1,9}\)\=$'
    return []
  endif
  var parts = split(query, ':')
  var row = str2nr(parts[0])
  if query =~# '^[+-]'
    row += anchor
  endif
  var column = str2nr(get(parts, 1, '1'))
  return row > 0 && row <= last && column > 0 ? [row, column] : []
enddef

# In a line address the separator between fields takes the place of a space.
def PreviousWord(left: string, line: bool): string
  return substitute(left, line ? '[^:]*:*$' : '\S*\s*$', '', '')
enddef

# Moving the caret must not rerank, scroll or reset the selected result.
def MoveCaret(menu: dict<any>, id: number, key: string, action: string): bool
  var field = menu.field
  if empty(field)
    return false
  endif
  var at = menu.caret
  if stridx(action, 'caret:') == 0
    at = str2nr(strpart(action, 6))
  elseif key ==# "\<Left>" || key ==# "\<Right>"
    at += key ==# "\<Left>" ? -1 : 1
  elseif key ==# "\<C-A>" || key ==# "\<C-E>"
    at = key ==# "\<C-A>" ? 0 : strchars(menu.query, true)
  elseif key ==# "\<C-Left>"
    at = strchars(PreviousWord(strcharpart(menu.query, 0, at, true), get(menu, 'line', false)), true)
  elseif key ==# "\<C-Right>"
    var right = strcharpart(menu.query, at, strchars(menu.query), true)
    at += strchars(matchstr(right, get(menu, 'line', false) ? '^:*[^:]*' : '^\s*\S*'), true)
  else
    return false
  endif
  menu.step = 0
  if has_key(menu, 'hit')
    menu.hit.step = 0
  endif
  menu.caret = max([0, min([at, strchars(menu.query, true)])])
  popup_setoptions(id, {title: MenuTitle(menu, field.name, field.width, field.counter, field.hints, field.prompt)})
  return true
enddef

export def EditQuery(menu: dict<any>, key: string, line: bool = false): bool
  var editable = has_key(menu, 'caret')
  var at = get(menu, 'caret', strchars(menu.query, true))
  var left = strcharpart(menu.query, 0, at, true)
  var right = strpart(menu.query, strlen(left))
  if key ==# "\<Del>" && editable
    right = strcharpart(right, 1, strchars(right), true)
  elseif key ==# "\<BS>" || key ==# "\<C-H>" || key ==# "\<Del>"
    left = strcharpart(left, 0, max([0, at - 1]), true)
  elseif key ==# "\<C-W>" && (editable || !line)
    left = PreviousWord(left, line)
  elseif key ==# "\<C-U>"
    left = ''
    right = ''
  elseif line ? key =~# '^[-+:0-9]$' && strlen(menu.query) < 20
      : key =~# '^[[:print:]]$' && strchars(menu.query) < 80
    left ..= key
  else
    return false
  endif
  if editable && left .. right ==# menu.query
    return false
  endif
  if editable
    menu.caret = strchars(left, true)
    menu.history_index = 0
  endif
  menu.query = left .. right
  return true
enddef

def MenuPosition(menu: dict<any>, id: number, at: number)
  var count = len(menu.rows)
  var counter = count == 0 ? '0' : printf('%d/%d', at, count)
  # The action offered by a title button can depend on the selected row.
  # Update it on keyboard and wheel navigation as well as on a full render.
  var hints = has_key(menu, 'Hints') ? menu.Hints(menu, at) : menu.hints
  var title = MenuTitle(menu, menu.name, menu.width, counter, hints, get(menu, 'prompt', ''))
  popup_setoptions(id, {title: title})
enddef

# Exclude the cursor row so PopupSelected remains readable with any
# colorscheme. Only the currently visible rows incur matching work.
export def MenuColors(id: number, patterns: list<list<string>>)
  if getwinvar(id, 'VimrcMenuPatterns', []) ==# patterns
    return
  endif
  for old in getwinvar(id, 'VimrcMenuColors', [])
    silent! matchdelete(old, id)
  endfor
  var matches: list<number> = []
  for [style, pattern] in patterns
    var start = style ==# 'WarningMsg' ? '^' : '^\%#\@!'
    add(matches, matchadd(style, start .. pattern, 10, -1, {window: id}))
  endfor
  setwinvar(id, 'VimrcMenuColors', matches)
  setwinvar(id, 'VimrcMenuPatterns', patterns)
enddef

# popup_menu() owns scrolling. getmousepos().line is its buffer line, even
# when several pages of results precede the first visible row.
def MenuMove(id: number, count: number, at: number, _: number)
  var target = max([1, min([count, at + 1])])
  win_execute(id, 'call cursor(' .. target .. ', 1)')
enddef

export def MenuKey(menu: dict<any>, id: number, event: string): string
  var count = len(menu.rows)
  var at = line('.', id) - 1
  var hit = {first: 0, top: 1, count: count, at: at, step: get(menu, 'step', 0)}
  var key = Pointer({id: id, hit: hit}, event, function(MenuMove, [id, count]))
  menu.step = hit.step
  if index(["\<Down>", "\<C-N>", "\<Tab>"], key) >= 0
    popup_filter_menu(id, "\<Down>")
  elseif index(["\<Up>", "\<C-P>", "\<S-Tab>"], key) >= 0
    popup_filter_menu(id, "\<Up>")
  elseif key ==# "\<PageDown>" || key ==# "\<PageUp>"
    var page = max([1, winheight(id) - 1])
    MenuMove(id, count, at + (key ==# "\<PageDown>" ? page : -page), 0)
  elseif key ==# "\<Home>" || key ==# "\<End>"
    MenuMove(id, count, key ==# "\<Home>" ? 0 : count - 1, 0)
  elseif !empty(key)
    return key
  endif
  if line('.', id) != at + 1
    MenuPosition(menu, id, line('.', id))
  endif
  return ''
enddef

# Keyboard navigation recenters. Pointer navigation keeps rows under the
# pointer and scrolls only when the selection crosses a viewport edge.
export def First(at: number, count: number, size: number, previous: number): number
  var start = previous < 0 ? at - size / 2 : max([at - size + 1, min([previous, at])])
  return max([0, min([start, count - size])])
enddef

# A taller terminal can show rows above the old firstline. Restore both
# cursor and viewport after reflowing the list, even at the very last item.
export def MenuRows(id: number, rows: list<any>, current: number, height: number)
  popup_settext(id, rows)
  var first = 1 + First(current - 1, len(rows), height, -1)
  win_execute(id, printf("call winrestview({'lnum': %d, 'col': 0, 'topline': %d})", current, first))
enddef

export def MenuList(menu: dict<any>, id: number, rows: list<string>, current: number, height: number)
  var size = MenuFrame(id, menu.width, height, len(rows), !empty(menu.rows))
  MenuRows(id, rows, current, size)
  MenuPosition(menu, id, current)
enddef

# A short, scrollable reference in the same popup. No secondary window can
# outlive the picker. Keep its hit map independent from the suspended list.
export def ShowGuide(menu: dict<any>, id: number, current: number): bool
  if !has_key(menu, 'guide')
    return false
  endif
  var guide = menu.guide
  guide.width = max([1, min([32, &columns - 5])])
  guide.step = 0
  MenuColors(id, [['Title', '\s*\zs\S\+']])
  MenuList(guide, id, mapnew(guide.rows, (_, row) => Card.Clip(row, guide.width)), current,
    max([1, min([len(guide.rows), &lines - 5])]))
  return true
enddef

def MenuButton(view: dict<any>, id: number): string
  var mouse = getmousepos()
  var pos = popup_getpos(id)
  var x = mouse.screencol - pos.col
  var y = mouse.screenrow - pos.line
  if x < 0 || x >= pos.width + pos.scrollbar || y < 0 || y >= pos.height
    return 'outside'
  endif
  if y == 0 && popup_locate(mouse.screenrow, mouse.screencol) == id
    if !empty(view.field) && x >= view.field.start
      var at = get(view.field.hits, x - view.field.start, -1)
      if at >= 0
        return 'caret:' .. at
      endif
    endif
    for [key, bounds] in items(view.buttons)
      if x >= bounds[0] && x < bounds[1]
        return key
      endif
    endfor
  endif
  return ''
enddef

# A title click can open a different popup under the pointer, e.g.
# closed files -> preview. Vim counts clicks across those windows.
var title_click = false

# Keep the popup alive through release so a click cannot also move the
# source cursor. A drag, intervening key or crossing the frame cancels it.
def MenuGesture(menu: dict<any>, id: number, key: string): string
  if index(["\<Ignore>", "\<CursorHold>", "\<MouseMove>"], key) >= 0
    return ''
  endif
  var pressed = get(menu, 'pressed', '')
  # Some terminals report motion in the press cell when Wayland batches
  # pointer motion and button events. Only leaving that cell is a drag.
  if !empty(pressed) && pressed !=# 'outside' && (key ==# "\<LeftDrag>" || key ==# "\<2-LeftDrag>")
    var mouse = getmousepos()
    if get(menu, 'pressed_cell', []) == [mouse.screenrow, mouse.screencol]
      return 'held'
    endif
  endif
  menu.pressed = ''
  var justActivated = title_click
  title_click = false
  var step = index(CLICK, key)
  if step < 0 || !getwinvar(id, 'VimrcMenuTty', false)
    return ''
  endif
  var view = get(menu, 'guide', menu)
  var target = MenuButton(view, id)
  if empty(pressed) && empty(target)
    return ''
  endif
  view.step = 0
  if has_key(view, 'hit')
    view.hit.step = 0
  endif
  # The first click can replace a title button under the pointer (e.g.
  # Clear becomes Execute). Vim may also carry a count across actual
  # editing, so only suppress an immediate repeat without intervening keys.
  if step == 2 && justActivated
    return 'held'
  endif
  if step % 2 == 0
    menu.pressed = target
    var mouse = getmousepos()
    menu.pressed_cell = [mouse.screenrow, mouse.screencol]
  elseif !empty(target) && pressed ==# target
    return target
  endif
  return 'held'
enddef

const EDIT_GUIDE = ['← →    移光标', 'Ctrl-←→ 按词', 'Ctrl-A 开头', 'Ctrl-E 末尾',
  'Del    向后删', '点查询 定位']
const HISTORY_GUIDE = ['Ctrl-R/Y 翻历史', 'Ctrl-↑↓ 同上']

export def GuideKey(menu: dict<any>, id: number, key: string, rows: list<string>): bool
  var action = MenuGesture(menu, id, key)
  if action ==# 'held'
    return true
  elseif !empty(action) && has_key(menu, 'Activate') && has_key(menu.buttons, action)
      && index(['Esc', 'F1'], action) < 0 && !has_key(menu, 'guide')
    # Send title shortcuts through the original source and ID validation.
    menu.Activate(menu, id, get(get(menu, 'title_keys', {}), action, action))
    # Activate may send a synthetic key through GuideKey again.
    title_click = true
    return true
  endif
  if !empty(action)
    title_click = true
  endif
  if action ==# 'Esc' && !has_key(menu, 'guide') && has_key(menu, 'Cancel')
    menu.Cancel(menu)
    return true
  elseif action ==# 'outside' || (action ==# 'Esc' && !has_key(menu, 'guide'))
    popup_close(id)
    return true
  endif
  var toggle = key ==# "\<F1>" || key ==# "\<C-G>" || action ==# 'F1' || action ==# 'Esc'
  if !has_key(menu, 'guide')
    if !toggle
      return MoveCaret(menu, id, key, action)
    endif
    var history = has_key(menu, 'query_history') ? HISTORY_GUIDE : []
    var guide = empty(menu.field) ? rows : rows[: 1] + EDIT_GUIDE + history + rows[2 :]
    menu.guide = {name: '按键', hints: ['↑↓ 查看  Esc 返回', 'Esc 返回', 'Esc'],
      rows: guide, saved: line('.', id)}
    return ShowGuide(menu, id, 1)
  endif
  if key ==# "\<C-C>"
    popup_close(id)
  elseif toggle || key ==# "\<Esc>" || index(["\<CR>", "\<kEnter>"], MenuKey(menu.guide, id, key)) >= 0
    var Restore = getwinvar(id, 'VimrcMenuResize')
    Restore(remove(menu, 'guide').saved)
  endif
  return true
enddef

# Reuse Tree-sitter's existing source colors on surrounding lines. Never
# copy virtual text, diagnostics, IDs or local property types into the card.
# A tab occupies two spaces here, so source byte offsets need translation.
def SourceColors(row: dict<any>, lnum: number, gutter: number, prefix: string, visible: number, buf: number)
  if buf <= 0 || !has('textprop') || visible <= 0 || getbufvar(buf, 'vimrc_large_file', false)
    return
  endif
  for prop in prop_list(lnum, {bufnr: buf})
    if len(row.props) >= 48
      break
    endif
    if get(prop, 'type', '') !~# '^SimpleTreeSitter_TS' || get(prop, 'type_bufnr', 0) != 0
        || has_key(prop, 'text') || prop.col < 1 || prop.col > strlen(prefix) || prop.length <= 0
      continue
    endif
    var offset = strlen(Card.Display(strpart(prefix, 0, prop.col - 1)))
    var length = strlen(Card.Display(strpart(prefix, prop.col - 1, prop.length)))
    if offset < visible && length > 0
      add(row.props, {type: prop.type, col: gutter + offset + 1, length: min([length, visible - offset])})
    endif
  endfor
enddef

# Pass zero for disk excerpts or when the buffer changed since the snapshot.
export def SourceLine(lnum: number, gutter: string, source: string, room: number,
    buf: number = bufnr()): dict<any>
  var prefix = strcharpart(source, 0, room + 1, true)
  var expanded = Card.Display(prefix)
  var text = Card.Clip(expanded, room)
  var row = Line(gutter .. text)
  # A slanted comment face breaks the vertical rule between rows.
  Mark(row, 'LineNr', 1, strlen(gutter))
  if strlen(source) <= 4096
    SourceColors(row, lnum, strlen(gutter), prefix,
      strlen(text) - (text ==# expanded ? 0 : strlen('…')), buf)
  endif
  return row
enddef

export def Excerpt(rows: list<dict<any>>, width: number, height: number, item: dict<any>,
    failed: bool, start: number = 0): number
  var target = item.lnum
  var first = max([1, min([start > 0 ? start : target - height / 2, line('$') - height + 1])])
  var digits = max([3, strlen(string(first + height - 1))])
  for [i, source] in items(getline(first, first + height - 1))
    var line = first + i
    var gutter = printf('%s %*d │ ', line == target ? '▶' : repeat(' ', strwidth('▶')), digits, line)
    var room = width - strwidth(gutter)
    if line == target
      var focus = Card.Focus(source, item.column, room)
      var row = Line(Pad(gutter .. focus.text, width), 'CursorLine')
      if failed
        # Many runners supply only a line. Show the failing statement in
        # that case instead of highlighting a space in the indentation.
        Mark(row, 'VimrcInspectorError', 1, strlen(gutter .. focus.text))
      else
        Mark(row, 'Title', 1, strlen(gutter))
      endif
      if !failed || item.column > 1
        Mark(row, 'IncSearch', strlen(gutter) + focus.offset + 1, focus.length)
      endif
      add(rows, row)
    else
      add(rows, SourceLine(line, gutter, source, room))
    endif
  endfor
  return first
enddef
