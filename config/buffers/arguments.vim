vim9script

import '../workbench/inspector_card.vim' as Card
import '../core/terminal_location.vim' as Location
import './git_hunk.vim' as Hunk

export const HINTS = ['Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  Enter 打开  F1',
  'Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  F1', 'Ctrl-L 预览  Ctrl-D 标记  F1',
  'Ctrl-L 预览  Enter 打开  F1', 'Ctrl-L 预览  F1', 'F1']
export const MARKED = ['Ctrl-L 预览 Ctrl-D 标记 Ctrl-Q 导出 Ctrl-K 位置列表 F1',
  'Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  F1', 'Ctrl-D 标记  Ctrl-Q 导出  F1',
  'Ctrl-Q 导出  F1', 'F1']
export const EXCERPTS = ['Ctrl-L 预览 Ctrl-Y 复制 Ctrl-Q 导出 Ctrl-K 位置列表 F1',
  'Ctrl-L 预览  Ctrl-Y 复制  Ctrl-Q 导出  F1', 'Ctrl-Y 复制  Ctrl-Q 导出  F1'] + MARKED
export const SCOPED = ['Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  ^U 清空  F1',
  'Ctrl-L 预览  Ctrl-Q 导出  ^U 清空  F1', 'Ctrl-L 预览  ^U 清空  F1', '^U 清空  F1', 'F1']
export const GIT_HINTS = ['Ctrl-L 预览 Ctrl-S 选块 Ctrl-D 标记 Ctrl-Q 导出 F1',
  'Ctrl-L 预览 Ctrl-S 选块 Ctrl-Q 导出 F1', 'Ctrl-L 预览 Ctrl-S 选块 F1']
export const GIT_MARKED = ['Ctrl-L 预览 Ctrl-S 选块 Ctrl-Y 复制 Ctrl-Q 导出 F1',
  'Ctrl-S 选块 Ctrl-Y 复制 Ctrl-Q 导出 F1', 'Ctrl-S 选块 Ctrl-Y 复制 F1']
const SELECTION = ['输入   按路径筛选', '↑ ↓    选择参数', 'Ctrl-D 标记或取消当前项',
  'Ctrl-F 仅看此文件或返回', 'Ctrl-R 仅看标记项或返回', 'Ctrl-U 清除全部筛选',
  'Ctrl-B 全选或取消筛选结果', 'Ctrl-L 预览，再按带回并标记']
const ACTIONS = ['Ctrl-Q 导出到 quickfix',
  'Ctrl-K 导出到位置列表', '有标记时导出所有标记项', '未标记时导出筛选结果',
  '[ ]    在预览中切换参数', 'Enter  打开第 N 项', '双击   打开第 N 项',
  'Ctrl-V 左右分屏', 'Ctrl-X 上下分屏', 'Ctrl-T 新标签页', 'Esc    返回',
  '普通模式 [a / ]a 上一项/下一项', '普通模式 [A / ]A 跨文件']
export const GUIDE = SELECTION + ACTIONS
const EXCERPT_ACTIONS = ['V 选行后 Ctrl-L 带回整段',
  'Ctrl-Y 复制全部标记为 Markdown', '含隐藏标记，最多 32 段、1 MiB'] + ACTIONS
export const LOCAL_GUIDE = SELECTION + EXCERPT_ACTIONS
export const GIT_GUIDE = SELECTION + ['Ctrl-S 批量选中筛选出的改动块',
  '跳过纯删除，保留手选范围', '每次最多 32 个文件', 'H 在预览中选中整个 Git 改动块'] + EXCERPT_ACTIONS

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

def Path(file: string): string
  return file =~# '^\a[[:alnum:]+.-]*://' ? file : fnamemodify(file, ':p')
enddef

# Only original global arguments may reuse positions from the launcher.
def Matches(): list<list<number>>
  return arglistid() == 0 ? get(g:, 'jvide_search_hits', []) : []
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
  var hits = Matches()
  var git = get(g:, 'jvide_git_hunks', {})
  var start = empty(pending) && empty(hits) ? 0 : index(v:argv, '--') + 1
  for i in range(len(files))
    var file = files[i]
    var name = Path(file)
    var pos = get(live, string(i), get(saved, name, {}))
    var label = printf('%s%d', i == argidx() ? '>' : ' ', i + 1)
    if (i < len(hits) || has_key(pending, string(i))) && g:JVideOriginalArgument(i, name, start)
      pos = i < len(hits) ? {point: hits[i], hit: true} : {point: pending[string(i)]}
      if i < len(hits) && !empty(git)
        var count = git.counts[i]
        pos.hunk = [hits[i][0], count]
        pos.hunk_digest = strpart(git.digests, i * 16, 16)
        label ..= count == 0 ? ' 纯删' : printf(' %d行', count)
      endif
    endif
    var point = get(pos, 'point', [])
    add(rows, {name: name, path: Card.Display(fnamemodify(file, ':~:.')), index: i, pos: pos,
      marked: false, batch: false, digest: '', anchor: 0, anchor_column: 0, note: label, at: join(point, ':'),
      lnum: get(point, 0, 1), column: get(point, 1, 1)})
  endfor
  return rows
enddef

export def Available(menu: dict<any>): bool
  return arglistid() == menu.listid && getcwd() ==# menu.cwd && argv() ==# menu.files
enddef

# Rows are shared between the filtered and full lists. A mark belongs to
# an occurrence, never a path. Clearing it restores the original address.
# Return the count delta. Passing the entire typed menu on every row
# makes older Vim9 versions recheck all its contents on each call.
def Mark(row: dict<any>, value: bool): number
  if row.marked == value
    return 0
  endif
  row.marked = value
  row.width = 0
  if !value && !empty(row.digest)
    var point = get(row.pos, 'point', [])
    row.lnum = get(point, 0, 1)
    row.column = get(point, 1, 1)
    row.at = join(point, ':')
    row.batch = false
    row.digest = ''
    row.anchor = 0
    row.anchor_column = 0
  endif
  return value ? 1 : -1
enddef

export def Toggle(menu: dict<any>, row: dict<any>, batch: bool)
  if !batch
    menu.marked += Mark(row, !row.marked)
    return
  endif
  var select = indexof(menu.rows, (_, item) => !item.marked) >= 0
  for item in menu.rows
    menu.marked += Mark(item, select)
  endfor
enddef

# Keep the moving endpoint for revisiting a preview. External consumers
# always get the first through last line in source order.
def Bounds(row: dict<any>): list<number>
  var anchor = row.anchor > 0 ? row.anchor : row.lnum
  return [min([anchor, row.lnum]), max([anchor, row.lnum])]
enddef

def SetPick(row: dict<any>, lnum: number, column: number,
    anchor: number, anchor_column: number, digest: string, batch: bool): number
  var delta = Mark(row, true)
  row.width = 0
  row.lnum = lnum
  row.column = column
  row.anchor = anchor
  row.anchor_column = anchor_column
  row.at = row.anchor > 0 ? join(Bounds(row), '–') : printf('%d:%d', lnum, column)
  row.digest = digest
  row.batch = batch
  return delta
enddef

export def Pick(menu: dict<any>, row: dict<any>, lnum: number, column: number, snapshot: dict<any>)
  menu.marked += SetPick(row, lnum, column, snapshot.anchor, snapshot.anchor_column,
    sha256(join(snapshot.lines, "\n")), false)
enddef

def Groups(rows: list<dict<any>>): dict<list<number>>
  var groups: dict<list<number>> = {}
  for i in range(len(rows))
    var path = rows[i].name
    if !has_key(groups, path)
      groups[path] = []
    endif
    add(groups[path], i)
  endfor
  return groups
enddef

# Stage only coordinates and checksums. Validate every target, one file at
# a time, before changing any mark. Explicit preview picks take precedence.
export def SelectHunks(menu: dict<any>): string
  var targets: list<dict<any>> = []
  var deletions: list<dict<any>> = []
  for row in menu.rows
    if has_key(row.pos, 'hunk') && (empty(row.digest) || row.batch)
      add(row.pos.hunk[1] == 0 ? deletions : targets, row)
    endif
  endfor
  var groups = Groups(targets)
  if empty(groups)
    return empty(deletions) ? '没有待选的改动块' : '纯删除，无可选行'
  elseif len(groups) > 32
    return '最多选 32 个文件，请先筛选'
  endif
  var picks: list<dict<any>> = []
  for [path, indexes] in items(groups)
    var source = Hunk.Read(path)
    if !empty(source.error)
      return printf('参数 %d %s', targets[indexes[0]].index + 1, source.error)
    endif
    var digest = sha256(join(source.lines, "\n"))
    for i in indexes
      var row = targets[i]
      var [first, count] = row.pos.hunk
      var error = Hunk.Check(source.lines, first, count, row.pos.hunk_digest)
      if !empty(error)
        return printf('参数 %d %s', row.index + 1, error)
      endif
      var last = first + count - 1
      add(picks, {row: row, first: first, last: last, digest: digest,
        start: max([1, match(source.lines[first - 1], '\S') + 1]),
        end: max([1, match(source.lines[last - 1], '\S') + 1])})
    endfor
  endfor
  for pick in picks
    menu.marked += SetPick(pick.row, pick.first, pick.start, pick.last, pick.end, pick.digest, true)
  endfor
  for row in deletions
    menu.marked += Mark(row, false)
  endfor
  menu.skipped = len(deletions)
  return ''
enddef

# Reuse each check across repeated occurrences. Automatic hunk ranges
# must still match the disk, while manual excerpts can use unsaved text.
def Fresh(row: dict<any>, checked: dict<string>): bool
  if empty(row.digest)
    return true
  endif
  var key = (row.batch ? 'disk:' : 'view:') .. row.name
  if !has_key(checked, key)
    var source = row.batch ? Hunk.Read(row.name) : g:VimrcPreviewText(row.name)
    checked[key] = empty(source.error) ? sha256(join(source.lines, "\n")) : ''
  endif
  if checked[key] !=# row.digest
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
  if get(row.pos, 'hit', false) && !filereadable(row.name)
      && indexof(getbufinfo({bufloaded: 1}), (_, info) => info.name ==# row.name) == -1
    g:VimrcWarn('文件已不存在或不可读，请刷新结果')
    return false
  endif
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

# Resolve the whole count before leaving the editor. Each contiguous run
# of one file is a group, even when that path occurs again farther on.
def GroupTarget(at: number, step: number, count: number): number
  var files = argv()
  var i = at
  var remaining = count
  while remaining > 0
    var name = files[i]
    while i >= 0 && i < len(files) && files[i] ==# name
      i += step
    endwhile
    if i < 0 || i >= len(files)
      return -1
    endif
    remaining -= 1
  endwhile
  while step < 0 && i > 0 && files[i - 1] ==# files[i]
    i -= 1
  endwhile
  return i
enddef

# Do not build the popup or enumerate loaded buffers for a single jump.
export def Move(step: number, count: number, group: bool)
  var at = argidx()
  if count < 1 || at < 0 || at >= argc()
    g:VimrcWarn('请选择有效的参数和跳转次数')
    return
  endif
  var i = group ? GroupTarget(at, step, count) : at + step * count
  if i < 0 || i >= argc()
    g:VimrcInfo(step > 0 ? '已超出参数列表末尾' : '已超出参数列表开头')
    return
  endif
  var name = Path(argv(i))
  var hits = Matches()
  var hit = i < len(hits) && g:JVideOriginalArgument(i, name, index(v:argv, '--') + 1)
  var point = hit ? hits[i] : [1, 1]
  if Visit({name: name, index: i, pos: {hit: hit}, digest: '', lnum: point[0], column: point[1]}, '', false)
    # Clear :argument's file message before showing progress on a single command line.
    redraw
    g:VimrcInfo(printf('参数 %d/%d', i + 1, argc()))
  endif
enddef

def Marked(menu: dict<any>): list<dict<any>>
  return filter(copy(menu.all), (_, row) => row.marked)
enddef

# One snapshot per distinct file, never retained in the menu. Validate the
# whole selection before changing any register, even for hidden entries.
export def CopyMarked(menu: dict<any>): string
  if !g:VimrcLocalTerminal()
    return '仅支持本地直连终端'
  elseif menu.marked == 0
    return '请先按 Ctrl-D 标记'
  elseif menu.marked > 32
    return '最多复制 32 段'
  endif
  var rows = Marked(menu)
  var parts = repeat([''], len(rows))
  var size = len(rows) - 1
  for [path, indexes] in items(Groups(rows))
    var batch = indexof(indexes, (_, i) => rows[i].batch) >= 0
    var snapshot = batch ? Hunk.Read(path) : Location.Readable(path) ? g:VimrcPreviewText(path) : {}
    if empty(snapshot) || !empty(snapshot.error)
      return printf('参数 %d 不可复制', rows[indexes[0]].index + 1)
    endif
    var digest = ''
    for i in indexes
      var row = rows[i]
      if !empty(row.digest) && empty(digest)
        digest = sha256(join(snapshot.lines, "\n"))
      endif
      var [first, last] = Bounds(row)
      if first < 1 || last > len(snapshot.lines) || (!empty(row.digest) && digest !=# row.digest)
        return printf('参数 %d 已变化，请重新预览', row.index + 1)
      endif
      parts[i] = Location.Markdown(path, snapshot.lines, first, last)
      size += strlen(parts[i])
      if size > 1024 * 1024
        return '复制内容超过 1 MiB'
      endif
    endfor
  endfor
  Location.CopyText(join(parts, "\n"))
  return printf('已复制 %d 段 Markdown', len(rows))
enddef

export def Export(menu: dict<any>, id: number, selected: dict<any>, local: bool)
  var rows = menu.marked > 0 ? Marked(menu) : menu.rows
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
    if row.anchor > 0
      var [first, last] = Bounds(row)
      item.lnum = first
      item.end_lnum = last
      item.col = 1
    endif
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
