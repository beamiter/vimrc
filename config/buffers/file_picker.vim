vim9script

import './arguments.vim' as Args
import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card

const HINTS = ['Ctrl-L 预览  Enter 重开  Ctrl-D 移除记录  F1 帮助  Esc 返回',
  'Ctrl-L 预览  Enter 重开  F1  Esc', 'Ctrl-L 预览  F1  Esc', 'F1  Esc', 'Esc']
const FILTER_HINTS = ['Ctrl-L 预览  Enter 重开  ^U 清空  F1 帮助  Esc 返回',
  'Ctrl-L 预览  Enter 重开  ^U 清空  F1', 'Ctrl-L 预览  ^U 清空  F1', 'Ctrl-L 预览  ^U', '^U  F1', 'F1']
const EMPTY_HINTS = ['^U 清空  F1 帮助  Esc 返回', '^U 清空  F1  Esc', '^U 清空', '^U']
const GUIDE = ['输入   按路径筛选', '↑ ↓    选择文件', 'Enter  重开选中文件', '双击   重开选中文件',
  'Ctrl-L 预览关闭位置', '[ ]    在预览中切换文件', 'Ctrl-V 左右分屏重开', 'Ctrl-X 上下分屏重开',
  'Ctrl-T 新标签页重开', 'Ctrl-D 仅移除记录', 'Ctrl-U 清空筛选', 'Esc    返回']

def Editor(): bool
  return empty(win_gettype()) && empty(&buftype) && buflisted(bufnr())
    && !&diff && !&previewwindow
enddef

def Describe(entry: dict<any>, loaded: dict<bool>): dict<any>
  var remote = entry.name =~# '^remote://'
  var path = Card.Display(remote ? entry.name : fnamemodify(entry.name, ':~:.'))
  var missing = !remote && !has_key(loaded, entry.name)
    && (getftype(resolve(entry.name)) !=# 'file' || !filereadable(entry.name))
  var note = missing ? '缺失' : remote ? '远程' : get(loaded, entry.name, false) ? '已打开' : ''
  var at = printf('%d:%d', entry.view.lnum, entry.view.col + 1)
  return {path: path, name: entry.name, serial: entry.serial, missing: missing, note: note, at: at,
    lnum: entry.view.lnum, column: entry.view.col + 1}
enddef

# Retain both ends so src/account.txt and tests/account.txt stay distinct.
# This menu also runs without the bundled runtime on 'runtimepath'.
def FitPath(path: string, width: number): string
  if strwidth(path) <= width
    return path
  endif
  var head = ''
  for ch in split(path, '\zs')
    if strwidth(head .. ch) > width / 3
      break
    endif
    head ..= ch
  endfor
  return head .. Card.Clip(path, width - strwidth(head), true)
enddef

def Label(row: dict<any>, width: number): string
  var prefix = empty(row.note) ? '' : row.note .. ' '
  if get(row, 'marked', false)
    prefix = '*' .. prefix
  endif
  var tail = strwidth(row.at) + 2
  var room = width - tail - strwidth(prefix)
  if has_key(row, 'index') && room < 8
    return Card.Clip(prefix, width) .. FitPath(row.path, max([0, width - strwidth(prefix)]))
  endif
  if !has_key(row, 'index') && (room < 8 || (width < 34 && strwidth(row.path) > room))
    var mark = row.missing && width >= 5 ? '! ' : ''
    return mark .. FitPath(row.path, width - strwidth(mark))
  endif
  return prefix .. View.Pad(FitPath(row.path, room), room) .. '  ' .. row.at
enddef

def Render(id: number, menu: dict<any>, current: number = 1, keep: dict<any> = {})
  menu.pressed = ''
  if View.ShowGuide(menu, id, current)
    return
  endif
  var width = max([1, min([76, &columns - 5])])
  menu.width = width
  menu.name = menu.args ? '参数列表' : width >= 34 ? '最近关闭' : '重开'
  menu.step = 0
  var previous = get(get(menu, 'rows', []), line('.', id) - 1, {})
  menu.rows = copy(menu.all)
  if menu.args
    if !empty(menu.file)
      filter(menu.rows, (_, row) => row.name ==# menu.file)
    endif
    if menu.marked == 0
      menu.only_marked = false
    elseif menu.only_marked
      filter(menu.rows, (_, row) => row.marked)
    endif
  endif
  for word in split(tolower(menu.query))
    filter(menu.rows, (_, row) => stridx(row.folded, word) >= 0)
  endfor
  # Filtering and moving between previews often reuse almost every label.
  var lines: list<string> = []
  for row in menu.rows
    if get(row, 'width', 0) != width
      row.label = Label(row, width)
      row.width = width
    endif
    add(lines, row.label)
  endfor
  if menu.args && menu.marked > 0
    menu.name = printf(menu.only_marked ? '仅标记 %d' : '已选 %d', menu.marked)
    menu.hints = menu.local ? Args.EXCERPTS : Args.MARKED
  elseif menu.args
    menu.hints = Args.HINTS
  else
    menu.hints = empty(menu.query) ? HINTS : FILTER_HINTS
  endif
  if menu.args && (!empty(menu.file) || menu.only_marked)
    if !empty(menu.file)
      menu.name = menu.marked > 0 ? '本文件 · ' .. menu.name : '本文件'
    endif
    menu.hints = menu.local && menu.marked > 0
      ? ['Ctrl-L 预览  Ctrl-Y 复制  Ctrl-Q 导出  ^U 清空  F1', 'Ctrl-Y 复制  ^U 清空  F1'] + Args.SCOPED
      : Args.SCOPED
  endif
  if menu.args && menu.git
    menu.hints = (menu.marked > 0 ? Args.GIT_MARKED : Args.GIT_HINTS) + menu.hints
    if get(menu, 'skipped', 0) > 0
      menu.name ..= printf(' · 跳过 %d 纯删', remove(menu, 'skipped'))
    endif
  endif
  if empty(lines)
    menu.hints = menu.args && menu.marked > 0 ? ['Ctrl-Q 导出  Ctrl-K 位置列表  ^U 清空  F1',
      'Ctrl-Q 导出  ^U 清空  F1'] + EMPTY_HINTS : EMPTY_HINTS
    add(lines, Card.Clip('无匹配  Ctrl-U 清空', width))
  endif
  View.MenuColors(id, [['WarningMsg', '\%(缺失 \|! \|无匹配 \)'], ['LineNr', '.*  \zs\d\+[:–]\d\+$']])
  var at = max([1, min([len(lines), current])])
  # An empty intersection has only a placeholder. Keep the last actual
  # occurrence across further edits, toggles and redraws until rows return.
  var anchor = keep
  if menu.args && empty(menu.rows) && !empty(previous)
    menu.hidden = previous
  elseif !empty(menu.rows) && has_key(menu, 'hidden')
    anchor = remove(menu, 'hidden')
  endif
  if !empty(anchor) && !empty(menu.rows)
    # When a row disappears, prefer the next surviving occurrence.
    var next = indexof(menu.rows, (_, row) => row.index >= anchor.index)
    at = next < 0 ? len(menu.rows) : next + 1
  endif
  View.MenuList(menu, id, lines, at, max([1, min([12, &lines - 5])]))
  if !empty(menu.blocked)
    Notice(menu, id, menu.blocked)
  endif
enddef

# Only a deliberate edit, retry or dismissal ends a failed batch. Timer
# events, idle input, mouse motion and resize can all redraw the picker.
def Update(id: number, menu: dict<any>, at: number, keep: dict<any> = {})
  menu.blocked = ''
  Render(id, menu, at, keep)
enddef

def Current(menu: dict<any>): bool
  return Editor() && menu.source == [win_getid(), bufnr(), b:changedtick]
enddef

def Available(menu: dict<any>, row: dict<any>): bool
  if menu.args
    return Args.Available(menu)
  endif
  return indexof(g:vimrc_closed_buffers, (_, entry) =>
    entry.serial == row.serial && entry.name ==# row.name) >= 0
enddef

# A preview may have stayed open through a refresh or a change of focus.
def Active(menu: dict<any>, id: number, row: dict<any>): bool
  if !getwinvar(id, menu.flag, false) || !Current(menu)
      || get(menu.rows, line('.', id) - 1, {}) !=# row || !Available(menu, row)
    g:VimrcWarn(menu.args ? '参数列表已变化，请重新打开' : '关闭记录已变化，请重新打开历史')
    return false
  endif
  return true
enddef

def Visit(menu: dict<any>, id: number, row: dict<any>, split: string = '', Place: func = null_function)
  if !Active(menu, id, row)
    return
  endif
  try
    if menu.args
      if !Args.Visit(row, split, Place != null_function)
        return
      endif
    else
      g:VimrcReopenBuffer(row.serial, split)
    endif
    # Vim resolves tab-local popup IDs only in their original tab. Wait
    # for a successful open so a missing file keeps the filtered list.
    if split ==# 'tabedit'
      win_execute(menu.source[0], 'call popup_close(' .. id .. ')')
    else
      popup_close(id)
    endif
    if Place != null_function
      Place()
    endif
  catch /^Vim\%((\a\+)\)\=:E36:/
    g:VimrcWarn('没有足够空间分屏')
  catch
    g:VimrcWarn(!menu.args && row.missing ? '文件已不存在，可按 Ctrl-D 移除记录' : v:exception)
  finally
    redrawtabline
  endtry
enddef

def Pick(menu: dict<any>, id: number, row: dict<any>, preview: number,
    lnum: number, column: number, snapshot: dict<any>)
  if !getwinvar(preview, 'vimrc_text_preview', false) || !Active(menu, id, row)
    return
  endif
  Args.Pick(menu, row, lnum, column, snapshot)
  popup_close(preview)
  Update(id, menu, line('.', id))
enddef

def Preview(menu: dict<any>, id: number, at: number, previous: number = 0): number
  var row = menu.rows[at - 1]
  if !(menu.args && previous > 0) && !Available(menu, row)
    g:VimrcWarn(menu.args ? '参数列表已变化，请重新打开' : '关闭记录已变化，请重新打开历史')
    return 0
  endif
  var browse: dict<any> = len(menu.rows) > 1
    ? {at: at, count: len(menu.rows), previous: previous, Move: function(Browse, [menu, id, row])} : {}
  if menu.args
    browse.Pick = function(Pick, [menu, id, row])
    browse.anchor = row.anchor
    browse.anchor_column = row.anchor_column
    if has_key(row.pos, 'hunk')
      browse.hunk = row.pos.hunk
      browse.hunk_digest = row.pos.hunk_digest
    endif
    browse.digest = row.digest
    browse.key = string(row.index)
    browse.quiet = previous > 0
  endif
  return g:VimrcShowTextPreview(row.name, row.lnum, row.column,
    function(Visit, [menu, id, row]), menu.args ? '参数列表' : '最近关闭', browse)
enddef

def Browse(menu: dict<any>, id: number, row: dict<any>, preview: number, delta: number)
  if !Active(menu, id, row)
    return
  endif
  var count = len(menu.rows)
  # An argument list from Git can include missing files or assets.
  # Match the tree's four-file read limit. Active() already verified the
  # argument list. Keep the old selection until a snapshot succeeds.
  var start = line('.', id) - 1
  for step in range(1, menu.args ? min([count - 1, 4]) : 1)
    var at = (start + step * delta + count) % count + 1
    if Preview(menu, id, at, preview) > 0
      Render(id, menu, at)
      popup_close(preview)
      return
    endif
  endfor
  if menu.args
    g:VimrcWarn('相邻参数无法预览，请返回列表选择')
  endif
enddef

# Keep the query editable after a notice. Narrow titles may have no
# room for a caret, so remove hidden click targets until the next edit.
def Notice(menu: dict<any>, id: number, note: string)
  if strwidth(note) + 12 > menu.width
    menu.buttons = {}
    menu.field.hits = []
    popup_setoptions(id, {title: Card.Clip(note, menu.width)})
  else
    popup_setoptions(id, {title: View.MenuTitle(menu, note, menu.width, '', ['F1'], menu.prompt)})
  endif
enddef

def Activate(menu: dict<any>, id: number, action: string)
  var at = line('.', id)
  var row = get(menu.rows, at - 1, {})
  if !empty(menu.blocked) && index(['Ctrl-Y', 'Ctrl-Q', 'Ctrl-K'], action) >= 0
    Notice(menu, id, menu.blocked)
    return
  elseif action ==# '^U'
    # Clearing the filter should leave the last previewed file selected.
    var scoped = menu.args && (!empty(menu.file) || menu.only_marked)
    if menu.args
      menu.file = ''
      menu.only_marked = false
    endif
    var selected = empty(row) ? 1 : index(menu.all, row) + 1
    if View.EditQuery(menu, "\<C-U>") || scoped
      Update(id, menu, selected)
    endif
  elseif action ==# 'Ctrl-F' || action ==# 'Ctrl-R'
    if !menu.args
      return
    endif
    if action ==# 'Ctrl-F'
      menu.file = empty(menu.file) ? get(row, 'name', '') : ''
    elseif menu.marked > 0
      menu.only_marked = !menu.only_marked
    else
      g:VimrcInfo('请先按 Ctrl-D 标记参数')
      return
    endif
    Update(id, menu, 1, row)
  elseif action ==# 'Ctrl-S'
    if menu.args && menu.git && Active(menu, id, row)
      var error = Args.SelectHunks(menu)
      if !empty(error)
        menu.blocked = error
        Notice(menu, id, error)
      else
        Update(id, menu, at, row)
      endif
    endif
  elseif action ==# 'Ctrl-Y'
    if menu.args && menu.local && Active(menu, id, row)
      Notice(menu, id, Args.CopyMarked(menu))
    endif
  elseif action ==# 'Ctrl-Q' || action ==# 'Ctrl-K'
    if menu.args && (menu.marked > 0 || !empty(row)) && Active(menu, id, row)
      Args.Export(menu, id, row, action ==# 'Ctrl-K')
    endif
  elseif empty(row)
    return
  elseif action ==# 'Ctrl-L'
    Preview(menu, id, at)
  elseif action ==# 'Ctrl-B' || (menu.args && action ==# 'Ctrl-D')
    if menu.args
      Args.Toggle(menu, row, action ==# 'Ctrl-B')
      Update(id, menu, at, menu.only_marked ? row : {})
    endif
  elseif action ==# 'Ctrl-D'
    # Only the keyboard can forget a record. The hint is not a button.
    filter(g:vimrc_closed_buffers, (_, entry) => entry.serial != row.serial)
    filter(menu.all, (_, entry) => entry.serial != row.serial)
    if empty(menu.all)
      popup_close(id)
    else
      Render(id, menu, at)
    endif
    redrawtabline
  else
    Visit(menu, id, row, get({'Ctrl-V': 'vsplit', 'Ctrl-X': 'split', 'Ctrl-T': 'tabedit'}, action, ''))
  endif
enddef

const ACTIONS = {"\<C-B>": 'Ctrl-B', "\<C-K>": 'Ctrl-K', "\<C-S>": 'Ctrl-S',
  "\<C-F>": 'Ctrl-F', "\<C-R>": 'Ctrl-R', "\<C-Y>": 'Ctrl-Y',
  "\<C-Q>": 'Ctrl-Q', "\<CR>": 'Enter', "\<kEnter>": 'Enter', "\<C-D>": 'Ctrl-D', "\<C-U>": '^U',
  "\<C-L>": 'Ctrl-L', "\<C-V>": 'Ctrl-V', "\<C-X>": 'Ctrl-X', "\<C-T>": 'Ctrl-T'}

def Handle(menu: dict<any>, id: number, event: string): bool
  if !Current(menu)
    popup_close(id)
    return true
  endif
  var key = View.GuideKey(menu, id, event, menu.help) ? '' : View.MenuKey(menu, id, event)
  if empty(key)
    # Both caret movement and menu navigation can replace the title.
    if !empty(menu.blocked) && !has_key(menu, 'guide') && !empty(popup_getpos(id))
      Notice(menu, id, menu.blocked)
    endif
    return true
  elseif key ==# "\<Esc>" && !empty(menu.blocked)
    Update(id, menu, line('.', id))
  elseif key ==# "\<Esc>" || key ==# "\<C-C>"
    popup_close(id)
  elseif has_key(ACTIONS, key)
    Activate(menu, id, ACTIONS[key])
  elseif View.EditQuery(menu, key)
    Update(id, menu, 1)
  endif
  return true
enddef

def Show(menu: dict<any>, at: number)
  for row in menu.all
    row.folded = tolower(row.path)
  endfor
  menu.source = [win_getid(), bufnr(), b:changedtick]
  menu.prompt = '> '
  menu.blocked = ''
  menu.Activate = Activate
  menu.help = GUIDE
  menu.controls = [['Ctrl-L', ' 预览'], ['Enter', menu.args ? ' 打开' : ' 重开'], ['^U', ' 清空']]
  if menu.args
    menu.local = g:VimrcLocalTerminal()
    menu.git = menu.local && has_key(menu.all[0].pos, 'hunk')
    menu.help = !menu.local ? Args.GUIDE : menu.git ? Args.GIT_GUIDE : Args.LOCAL_GUIDE
    menu.marked = 0
    menu.file = ''
    menu.only_marked = false
    extend(menu.controls, [['Ctrl-Q', ' 导出'], ['Ctrl-K', ' 位置列表'], ['Ctrl-D', ' 标记'], ['Ctrl-Y', ' 复制']])
    if menu.git
      add(menu.controls, ['Ctrl-S', ' 选块'])
    endif
  endif
  var id = popup_menu([''], {filter: function(Handle, [menu]), mapping: false, drag: false, wrap: false})
  setwinvar(id, menu.flag, true)
  View.SetupMenu(id, menu, function(Render, [id, menu]))
  Render(id, menu, at)
enddef

def Navigate(step: number, count: number, group: bool)
  if !Editor()
    g:VimrcWarn('请在普通编辑窗切换参数')
    return
  endif
  try
    Args.Move(step, count, group)
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Arguments(query: string)
  if !Editor()
    g:VimrcWarn('请在普通编辑窗查看参数列表')
  elseif argc() == 0
    g:VimrcInfo('当前窗口的参数列表为空')
  else
    var files = argv()
    Show({args: true, flag: 'jvide_arguments', all: Args.Rows(files), files: files,
      listid: arglistid(), cwd: getcwd(), query: query}, empty(query) ? argidx() + 1 : 1)
  endif
enddef

def Open()
  if !g:VimrcDirectTerminal() || !Editor()
    g:VimrcWarn('请在普通编辑窗查看最近关闭的文件')
    return
  elseif !g:VimrcCanReopenBuffer()
    g:VimrcInfo('还没有关闭的文件')
    return
  endif
  var loaded: dict<bool> = {}
  for info in getbufinfo({bufloaded: 1})
    loaded[info.name] = !!info.listed
  endfor
  Show({args: false, flag: 'vimrc_closed_files', query: '',
    all: mapnew(g:vimrc_closed_buffers, (_, entry) => Describe(entry, loaded))}, 1)
enddef

if g:VimrcDirectTerminal() && exists(':VimrcClosedFiles') != 2
  command VimrcClosedFiles call Open()
endif
if exists(':JVideArgs') != 2
  command -nargs=* JVideArgs call Arguments(<q-args>)
endif
for [suffix, step, key] in [['Next', '1', ']'], ['Prev', '-1', '[']]
  var command = 'JVideArg' .. suffix
  if exists(':' .. command) != 2
    execute 'command -bang -count=1 ' .. command .. ' call Navigate(' .. step .. ', <count>, <bang>0 ? true : false)'
    for [letter, bang] in [['a', ''], ['A', '!']]
      if empty(mapcheck(key .. letter, 'n'))
        execute 'nnoremap <silent> ' .. key .. letter .. ' <Cmd>execute v:count1 .. "' .. command .. bang .. '"<CR>'
      endif
    endfor
  endif
endfor
