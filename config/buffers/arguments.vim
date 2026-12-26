vim9script

import '../workbench/inspector_card.vim' as Card

export const HINTS = ['Ctrl-L 预览  Enter 打开  Ctrl-Q 导出  ^U 清空  F1 帮助  Esc 返回',
  'Ctrl-L 预览  Enter 打开  Ctrl-Q 导出  ^U 清空  F1', 'Ctrl-L 预览  Enter 打开  F1',
  'Ctrl-L 预览  F1', 'F1']
export const GUIDE = ['输入   按路径筛选', '↑ ↓    选择参数', 'Enter  打开第 N 项', '双击   打开第 N 项',
  'Ctrl-L 预览位置', '[ ]    在预览中切换参数', 'Ctrl-V 左右分屏', 'Ctrl-X 上下分屏',
  'Ctrl-T 新标签页', 'Ctrl-Q 导出筛选到 quickfix', 'Ctrl-U 清空筛选', 'Esc    返回']

# A file may be visible at several positions (e.g. --tabs a:2 a:50).
# The argument index belongs to the window, not the buffer. A window
# can also have moved to an unrelated buffer with :edit.
def LivePositions(): dict<dict<any>>
  var positions: dict<dict<any>> = {}
  for win in getwininfo()
    if arglistid(win.winnr, win.tabnr) != arglistid() || !empty(getbufvar(win.bufnr, '&buftype'))
      continue
    endif
    var key = trim(win_execute(win.winid, 'echo argidx()'))
    var name = fnamemodify(bufname(win.bufnr), ':p')
    if (win.winid == win_getid() || !has_key(positions, key)) && name ==# fnamemodify(argv(str2nr(key)), ':p')
      positions[key] = {point: getcurpos(win.winid)[1 : 2], buf: win.bufnr, tick: getbufvar(win.bufnr, 'changedtick')}
    endif
  endfor
  return positions
enddef

# Index loaded buffers once. Never open a file just to populate this list.
export def Rows(files: list<string>): list<dict<any>>
  var live = LivePositions()
  var saved: dict<dict<any>> = {}
  for info in getbufinfo({bufloaded: 1})
    var view = g:VimrcSavedBufferView(win_getid(), info.bufnr)
    if !empty(view)
      saved[info.name] = {point: [view.lnum, view.col + 1], buf: info.bufnr, tick: info.changedtick}
    endif
  endfor
  var rows: list<dict<any>> = []
  var pending = arglistid() == 0 ? get(g:, 'jvide_argument_points', {}) : {}
  var start = empty(pending) ? 0 : index(v:argv, '--') + 1
  for i in range(len(files))
    var file = files[i]
    var name = file =~# '^\a[[:alnum:]+.-]*://' ? file : fnamemodify(file, ':p')
    var pos = get(live, string(i), get(saved, name, {}))
    if has_key(pending, string(i)) && g:JVideOriginalArgument(i, name, start)
      pos = {point: pending[string(i)]}
    endif
    var point = get(pos, 'point', [])
    var label = printf('%s%d', i == argidx() ? '>' : ' ', i + 1)
    add(rows, {name: name, path: Card.Display(fnamemodify(file, ':~:.')), index: i, pos: pos,
      note: label, at: join(point, ':'), lnum: get(point, 0, 1), column: get(point, 1, 1)})
  endfor
  return rows
enddef

export def Available(menu: dict<any>): bool
  return arglistid() == menu.listid && getcwd() ==# menu.cwd && argv() ==# menu.files
enddef

# Pass only a number to Ex. :sargument inherits local lists and keeps
# :next/:previous relative to the chosen occurrence, even for duplicates.
export def Visit(row: dict<any>, split: string): bool
  if empty(split) && argidx() == row.index && expand('%:p') ==# row.name
    return true
  endif
  var command = get({vsplit: 'rightbelow vertical sargument', split: 'rightbelow sargument',
    tabedit: 'tab sargument'}, split, 'argument')
  execute command .. ' ' .. (row.index + 1)
  # With 'confirm', cancelling a save may simply return from :argument.
  # Do not apply a preview selection to a different occurrence of the file.
  if argidx() != row.index || expand('%:p') !=# row.name
    return false
  endif
  g:JVideFinishArgument()
  if get(row.pos, 'buf', -1) == bufnr() && row.pos.tick == b:changedtick
    cursor(row.lnum, row.column)
    normal! zvzz
  endif
  return true
enddef

export def Export(menu: dict<any>, at: number)
  var items = mapnew(menu.rows, (_, row) => ({filename: row.name, lnum: row.lnum,
    col: row.column, text: '参数 ' .. (row.index + 1)}))
  g:VimrcPublishResults(false, {title: 'JVideArgs ' .. menu.query, items: items, idx: at})
enddef
