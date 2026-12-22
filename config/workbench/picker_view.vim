vim9script

import './inspector_card.vim' as Card

# One opaque, keyboard-owned window. Selection, headings, and source marks
# are real text properties, so Vim and the host paint the same rows.
const STYLES = ['Title', 'PmenuSel', 'Comment', 'Identifier', 'Special', 'MoreMsg',
  'WarningMsg', 'VimrcInspectorError', 'IncSearch', 'Type', 'Function', 'CursorLine']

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

export def Draw(id: number, rows: list<dict<any>>, cursorline: number)
  popup_settext(id, rows)
  win_execute(id, printf('call cursor(%d, 1)', cursorline))
  Changed()
enddef

export def Excerpt(rows: list<dict<any>>, width: number, height: number, item: dict<any>, failed: bool)
  var target = item.lnum
  var first = max([1, min([target - height / 2, line('$') - height + 1])])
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
      var text = Card.Clip(Card.Display(strcharpart(source, 0, room + 1, true)), room)
      var row = Line(gutter .. text)
      Mark(row, 'Comment', 1, strlen(gutter))
      add(rows, row)
    endif
  endfor
enddef
