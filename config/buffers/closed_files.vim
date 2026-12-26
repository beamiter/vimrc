vim9script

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
  return g:VimrcDirectTerminal() && empty(win_gettype()) && empty(&buftype) && buflisted(bufnr())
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
  var tail = strwidth(row.at) + 2
  var room = width - tail - strwidth(prefix)
  if room < 8 || (width < 34 && strwidth(row.path) > room)
    var mark = row.missing && width >= 5 ? '! ' : ''
    return mark .. FitPath(row.path, width - strwidth(mark))
  endif
  return prefix .. View.Pad(FitPath(row.path, room), room) .. '  ' .. row.at
enddef

def Render(id: number, menu: dict<any>, current: number = 1)
  menu.pressed = ''
  if View.ShowGuide(menu, id, current)
    return
  endif
  var width = max([1, min([76, &columns - 5])])
  menu.width = width
  menu.name = width >= 34 ? '最近关闭' : '重开'
  menu.step = 0
  menu.rows = copy(menu.all)
  for word in split(tolower(menu.query))
    filter(menu.rows, (_, row) => stridx(tolower(row.path), word) >= 0)
  endfor
  var lines = mapnew(menu.rows, (_, row) => Label(row, width))
  menu.hints = empty(lines) ? EMPTY_HINTS : empty(menu.query) ? HINTS : FILTER_HINTS
  if empty(lines)
    add(lines, Card.Clip('无匹配  Ctrl-U 清空', width))
  endif
  View.MenuColors(id, [['WarningMsg', '\%(缺失 \|! \|无匹配 \)'], ['LineNr', '.*  \zs\d\+:\d\+$']])
  var at = max([1, min([len(lines), current])])
  View.MenuList(menu, id, lines, at, max([1, min([12, &lines - 5])]))
enddef

def Current(menu: dict<any>): bool
  return Editor() && menu.source == [win_getid(), bufnr(), b:changedtick]
enddef

def Available(row: dict<any>): bool
  return indexof(g:vimrc_closed_buffers, (_, entry) =>
    entry.serial == row.serial && entry.name ==# row.name) >= 0
enddef

# A preview may have stayed open through a refresh or a change of focus.
def Active(menu: dict<any>, id: number, row: dict<any>): bool
  if !getwinvar(id, 'vimrc_closed_files', false) || !Current(menu)
      || get(menu.rows, line('.', id) - 1, {}) !=# row || !Available(row)
    g:VimrcWarn('关闭记录已变化，请重新打开历史')
    return false
  endif
  return true
enddef

def Reopen(menu: dict<any>, id: number, row: dict<any>, split: string = '', Place: func = null_function)
  if !Active(menu, id, row)
    return
  endif
  try
    g:VimrcReopenBuffer(row.serial, split)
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
    g:VimrcWarn(row.missing ? '文件已不存在，可按 Ctrl-D 移除记录' : v:exception)
  finally
    redrawtabline
  endtry
enddef

def Preview(menu: dict<any>, id: number, at: number, previous: number = 0): number
  var row = menu.rows[at - 1]
  if !Available(row)
    g:VimrcWarn('关闭记录已变化，请重新打开历史')
    return 0
  endif
  var browse: dict<any> = len(menu.rows) > 1
    ? {at: at, count: len(menu.rows), previous: previous, Move: function(Browse, [menu, id, row])} : {}
  return g:VimrcShowTextPreview(row.name, row.lnum, row.column,
    function(Reopen, [menu, id, row]), '最近关闭', browse)
enddef

def Browse(menu: dict<any>, id: number, row: dict<any>, preview: number, delta: number)
  if !Active(menu, id, row)
    return
  endif
  var count = len(menu.rows)
  var at = (line('.', id) - 1 + delta + count) % count + 1
  # Keep the old preview and selection until the next snapshot passes
  # the same validation as Ctrl-L. Browsing never consumes a record.
  if Preview(menu, id, at, preview) > 0
    Render(id, menu, at)
    popup_close(preview)
  endif
enddef

def Activate(menu: dict<any>, id: number, action: string)
  var at = line('.', id)
  var row = get(menu.rows, at - 1, {})
  if action ==# '^U'
    # Clearing the filter should leave the last previewed file selected.
    var selected = empty(row) ? 1 : index(menu.all, row) + 1
    if View.EditQuery(menu, "\<C-U>")
      Render(id, menu, selected)
    endif
  elseif empty(row)
    return
  elseif action ==# 'Ctrl-L'
    Preview(menu, id, at)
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
    Reopen(menu, id, row, get({'Ctrl-V': 'vsplit', 'Ctrl-X': 'split', 'Ctrl-T': 'tabedit'}, action, ''))
  endif
enddef

const ACTIONS = {"\<CR>": 'Enter', "\<kEnter>": 'Enter', "\<C-D>": 'Ctrl-D', "\<C-U>": '^U',
  "\<C-L>": 'Ctrl-L', "\<C-V>": 'Ctrl-V', "\<C-X>": 'Ctrl-X', "\<C-T>": 'Ctrl-T'}

def Handle(menu: dict<any>, id: number, event: string): bool
  if !Current(menu)
    popup_close(id)
    return true
  endif
  if View.GuideKey(menu, id, event, GUIDE)
    return true
  endif
  var key = View.MenuKey(menu, id, event)
  if empty(key)
    return true
  elseif key ==# "\<Esc>" || key ==# "\<C-C>"
    popup_close(id)
  elseif has_key(ACTIONS, key)
    Activate(menu, id, ACTIONS[key])
  elseif View.EditQuery(menu, key)
    Render(id, menu)
  endif
  return true
enddef

def Open()
  if !Editor()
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
  var menu = {all: mapnew(g:vimrc_closed_buffers, (_, entry) => Describe(entry, loaded)),
    source: [win_getid(), bufnr(), b:changedtick], query: '', prompt: '> ',
    Activate: Activate, controls: [['Ctrl-L', ' 预览'], ['Enter', ' 重开'], ['^U', ' 清空']]}
  var id = popup_menu([''], {filter: function(Handle, [menu]), mapping: false, drag: false, wrap: false})
  setwinvar(id, 'vimrc_closed_files', true)
  View.SetupMenu(id, menu, function(Render, [id, menu]))
  Render(id, menu)
enddef

if exists(':VimrcClosedFiles') != 2
  command VimrcClosedFiles call Open()
endif
