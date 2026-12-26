vim9script

import '../workbench/inspector_card.vim' as Card

export const HINTS = ['Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  Enter 打开  F1',
  'Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  F1', 'Ctrl-L 预览  Ctrl-D 标记  F1',
  'Ctrl-L 预览  Enter 打开  F1', 'Ctrl-L 预览  F1', 'F1']
export const MARKED = ['Ctrl-L 预览 Ctrl-D 标记 Ctrl-Q 导出 Ctrl-K 位置列表 F1',
  'Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  F1', 'Ctrl-D 标记  Ctrl-Q 导出  F1',
  'Ctrl-Q 导出  F1', 'F1']
export const GUIDE = ['输入   按路径筛选', '↑ ↓    选择参数', 'Ctrl-D 标记或取消当前项',
  'Ctrl-B 全选或取消筛选结果', 'Ctrl-L 预览，再按一次带回并标记', 'Ctrl-Q 导出到 quickfix',
  'Ctrl-K 导出到位置列表', '有标记时导出所有标记项', '未标记时导出筛选结果',
  '[ ]    在预览中切换参数', 'Enter  打开第 N 项', '双击   打开第 N 项',
  'Ctrl-V 左右分屏', 'Ctrl-X 上下分屏', 'Ctrl-T 新标签页', 'Ctrl-U 清空筛选', 'Esc    返回']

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
  var hits = arglistid() == 0 ? get(g:, 'jvide_search_hits', []) : []
  var start = empty(pending) && empty(hits) ? 0 : index(v:argv, '--') + 1
  for i in range(len(files))
    var file = files[i]
    var name = file =~# '^\a[[:alnum:]+.-]*://' ? file : fnamemodify(file, ':p')
    var pos = get(live, string(i), get(saved, name, {}))
    if (i < len(hits) || has_key(pending, string(i))) && g:JVideOriginalArgument(i, name, start)
      pos = i < len(hits) ? {point: hits[i], hit: true} : {point: pending[string(i)]}
    endif
    var point = get(pos, 'point', [])
    var label = printf('%s%d', i == argidx() ? '>' : ' ', i + 1)
    add(rows, {name: name, path: Card.Display(fnamemodify(file, ':~:.')), index: i, pos: pos,
      marked: false, digest: '', note: label, at: join(point, ':'), lnum: get(point, 0, 1), column: get(point, 1, 1)})
  endfor
  return rows
enddef

export def Available(menu: dict<any>): bool
  return arglistid() == menu.listid && getcwd() ==# menu.cwd && argv() ==# menu.files
enddef

# Rows are shared between the filtered and full lists. A mark belongs to
# an occurrence, never a path. Clearing it restores the original address.
def Mark(menu: dict<any>, row: dict<any>, value: bool)
  if row.marked == value
    return
  endif
  row.marked = value
  row.width = 0
  menu.marked += value ? 1 : -1
  if !value && !empty(row.digest)
    var point = get(row.pos, 'point', [])
    row.lnum = get(point, 0, 1)
    row.column = get(point, 1, 1)
    row.at = join(point, ':')
    row.digest = ''
  endif
enddef

export def Toggle(menu: dict<any>, row: dict<any>, batch: bool)
  if !batch
    Mark(menu, row, !row.marked)
    return
  endif
  var select = indexof(menu.rows, (_, item) => !item.marked) >= 0
  for item in menu.rows
    Mark(menu, item, select)
  endfor
enddef

export def Pick(menu: dict<any>, row: dict<any>, lnum: number, column: number, snapshot: dict<any>)
  Mark(menu, row, true)
  row.width = 0
  row.lnum = lnum
  row.column = column
  row.at = printf('%d:%d', lnum, column)
  row.digest = sha256(join(snapshot.lines, "\n"))
enddef

# Only explicit preview picks require content validation. Read a repeated
# file once per export, keeping no copies of source text between actions.
def Fresh(row: dict<any>, checked: dict<string>): bool
  if empty(row.digest)
    return true
  endif
  if !has_key(checked, row.name)
    var source = g:VimrcPreviewText(row.name)
    checked[row.name] = empty(source.error) ? sha256(join(source.lines, "\n")) : ''
  endif
  if checked[row.name] !=# row.digest
    g:VimrcWarn(printf('参数 %d 的内容已变化，请重新预览或按 Ctrl-D 取消标记', row.index + 1))
    return false
  endif
  return true
enddef

# Pass only a number to Ex. :sargument inherits local lists and keeps
# :next/:previous relative to the chosen occurrence, even for duplicates.
export def Visit(row: dict<any>, split: string, from_preview: bool): bool
  # An explicit selection in a new preview supersedes a carried position.
  # The preview checks its own snapshot before and after opening the file.
  if !from_preview && !Fresh(row, {})
    return false
  endif
  var exact = !empty(row.digest) || get(row.pos, 'hit', false)
  if empty(split) && argidx() == row.index && expand('%:p') ==# row.name
    if !from_preview && exact
      normal! m'
      cursor(row.lnum, row.column)
      normal! zvzz
    endif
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
  var same_buffer = get(row.pos, 'buf', -1) == bufnr() && row.pos.tick == b:changedtick
  if !from_preview && (exact || same_buffer) && Fresh(row, {})
    cursor(row.lnum, row.column)
    normal! zvzz
  endif
  return true
enddef

export def Export(menu: dict<any>, id: number, selected: dict<any>, local: bool)
  var rows = menu.marked > 0 ? filter(copy(menu.all), (_, row) => row.marked) : menu.rows
  # Vim scans buffers for each distinct filename. Index large exports once,
  # leaving aliases and unknown paths to Vim's normal filename lookup.
  var buffers: dict<number> = {}
  if len(rows) >= 256
    for info in getbufinfo()
      if !empty(info.name)
        buffers[info.name] = info.bufnr
      endif
    endfor
  endif
  var checked: dict<string> = {}
  var items: list<dict<any>> = []
  var at = 1
  for row in rows
    if !Fresh(row, checked)
      return
    endif
    if row is selected
      at = len(items) + 1
    endif
    var item: dict<any> = {lnum: row.lnum, col: row.column, text: '参数 ' .. (row.index + 1)}
    if has_key(buffers, row.name)
      item.bufnr = buffers[row.name]
    else
      item.filename = row.name
    endif
    add(items, item)
  endfor
  var label = menu.marked > 0 ? printf('已选 %d', menu.marked) : menu.query
  if g:VimrcPublishResults(local, {title: 'JVideArgs ' .. label, items: items, idx: at}, menu.source[0])
    popup_close(id)
  endif
enddef
