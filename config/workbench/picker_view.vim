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
    if has('textprop')
      for style in STYLES
        var priority = style ==# 'IncSearch' ? 30 : style ==# 'CursorLine' ? 5 : 10
        prop_type_add('JVidePicker' .. style, {bufnr: winbufnr(id), highlight: style,
          priority: priority, combine: false})
      endfor
    endif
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
    # Keep an already selected row in the same frame. Repainting here can
    # invalidate the second press even though nothing on screen changed.
    if hit.first + offset != hit.at
      Move(hit.first + offset, hit.first)
    endif
    panel.hit.step = 1
  elseif step == expected && hit.first + offset == hit.at
    if step == len(CLICK) - 1
      return "\<CR>"
    endif
    hit.step = step + 1
  endif
  return ''
enddef

# Store the callback on its popup. Closing the menu releases both the
# selection and the callback, including on reload or an external close.
export def OnResize(id: number, Callback: func)
  setwinvar(id, 'VimrcMenuResize', Callback)
enddef

def ResizeMenus()
  for id in popup_list()
    var Callback = getwinvar(id, 'VimrcMenuResize', null_function)
    if Callback != null_function
      Callback()
    endif
  endfor
enddef

augroup vimrc_menu_resize
  autocmd!
  autocmd VimResized * call ResizeMenus()
augroup END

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
  else
    return key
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
export def MenuRows(id: number, rows: list<string>, current: number, height: number)
  popup_settext(id, rows)
  var first = 1 + First(current - 1, len(rows), height, -1)
  win_execute(id, printf("call winrestview({'lnum': %d, 'col': 0, 'topline': %d})", current, first))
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
