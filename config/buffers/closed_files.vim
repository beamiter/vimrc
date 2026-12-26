vim9script

import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card

const HINTS = ['Enter 重开  Ctrl-D 移除记录  F1 帮助  Esc 返回', 'Enter 重开  F1  Esc', 'F1  Esc', 'Esc']
const GUIDE = ['输入   按路径筛选', '↑ ↓    选择文件', 'Enter  重开选中文件', '双击   重开选中文件',
  'Ctrl-D 仅移除记录', 'Ctrl-U 清空筛选', 'Esc    返回']

def Editor(): bool
  return g:VimrcDirectTerminal() && empty(win_gettype()) && empty(&buftype) && buflisted(bufnr())
    && !&diff && !&previewwindow
enddef

def Describe(entry: dict<any>, loaded: dict<bool>): dict<any>
  var remote = entry.name =~# '^remote://'
  var path = Card.Display(remote ? entry.name : fnamemodify(entry.name, ':~:.'))
  var missing = !remote && !has_key(loaded, entry.name) && !filereadable(entry.name)
  var note = missing ? '缺失' : remote ? '远程' : get(loaded, entry.name, false) ? '已打开' : ''
  var at = printf('%d:%d', entry.view.lnum, entry.view.col + 1)
  return {path: path, serial: entry.serial, missing: missing, note: note, at: at}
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
  if empty(lines)
    add(lines, Card.Clip('无匹配  Ctrl-U 清空', width))
  endif
  View.MenuColors(id, [['WarningMsg', '\%(缺失 \|! \|无匹配 \)'], ['LineNr', '.*  \zs\d\+:\d\+$']])
  var at = max([1, min([len(lines), current])])
  View.MenuList(menu, id, lines, at, max([1, min([12, &lines - 5])]))
enddef

def Handle(menu: dict<any>, id: number, event: string): bool
  if !Editor() || menu.source != [win_getid(), bufnr(), b:changedtick]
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
  elseif index(["\<CR>", "\<kEnter>", "\<C-D>"], key) >= 0
    var at = line('.', id)
    var row = get(menu.rows, at - 1, {})
    if empty(row)
      return true
    endif
    if key ==# "\<C-D>"
      # Never delete a buffer or a file. A delayed callback can change the
      # stack, so remove only the record associated with the selected row.
      filter(g:vimrc_closed_buffers, (_, entry) => entry.serial != row.serial)
      filter(menu.all, (_, entry) => entry.serial != row.serial)
      if empty(menu.all)
        popup_close(id)
      else
        Render(id, menu, at)
      endif
      redrawtabline
    else
      try
        g:VimrcReopenBuffer(row.serial)
        popup_close(id)
      catch
        g:VimrcWarn(row.missing ? '文件已不存在，可按 Ctrl-D 移除记录' : v:exception)
      finally
        redrawtabline
      endtry
    endif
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
    source: [win_getid(), bufnr(), b:changedtick], query: '', prompt: '> ', hints: HINTS}
  var id = popup_menu([''], {filter: function(Handle, [menu]), mapping: false, drag: false, wrap: false})
  setwinvar(id, 'vimrc_closed_files', true)
  View.SetupMenu(id, menu, function(Render, [id, menu]))
  Render(id, menu)
enddef

if exists(':VimrcClosedFiles') != 2
  command VimrcClosedFiles call Open()
endif
