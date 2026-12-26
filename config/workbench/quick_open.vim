vim9script

import './picker_view.vim' as View
import './inspector_card.vim' as Card

# One first-keystroke router for the native workbenches and ordinary Vim.
# Providers own subsequent typing, previews, history, cancellation and jobs.
# Queries are data throughout, including pasted bars, quotes and backslashes.
const ROUTES = [
  ['', '文件', 'simple_files', 'simplefinder#Files', '文件名或路径:行:列'],
  ['[', '当前文件', 'simple_file_items', 'JVideFile', '诊断、测试、改动与符号'],
  [':', '跳到行列', '', 'line', ':42:8 或 :+5   预览后跳转'],
  ['>', '动作面板', '', 'actions', '按名称、命令或快捷键搜索'],
  ['@', '文件符号', 'simple_treesitter_pick', 'simpletreesitter#PickSymbol', '当前文件中的定义'],
  ['#', '工作区符号', 'simple_workspace_symbols', 'simplecc#WorkspaceSymbolLive', 'LSP 实时查询'],
  ['#', '项目符号', 'simple_finder_symbols', 'simplefinder#Symbols', '按关键字查找定义'],
  ['~', '窗口', 'simple_finder_windows', 'simplefinder#Windows', '跨标签页搜索'],
  [']', '版本对比', 'simple_git_pick_diff', 'simplegit#PickDiff', '选择分支或标签'],
  ['*', '关联文件', 'simple_finder_related', 'simplefinder#Related', '配套测试、实现与头文件'],
  ['$', '提交历史', 'simple_git_pick_log', 'simplegit#PickLog', '搜索项目 Git 提交'],
  [',', '编辑位置', 'simple_finder_changes', 'simplefinder#Changes', '跳回最近改动的位置'],
  ['^', '代码待办', 'simple_todos', 'VimrcTodos', '查找 TODO、FIXME 等注释'],
  ['+', '改动文件', 'simple_git_grep_changed', 'simplegit#GrepChanged', '只搜索 Git 改动范围内的文件'],
  ['=', '项目问题', 'simple_problems', 'problems', '浏览错误、警告与诊断'],
  ['&', '快速修复列表', 'simple_finder_quickfix', 'simplefinder#QuickfixList', '筛选当前 quickfix 列表'],
  [';', '任务日志', 'simple_task_find', 'VimrcTaskFind', '搜索项目任务的输出'],
  ['!!', '项目文本预览', 'simple_peek_text', 'JVidePeek', '包含未保存改动'],
  ['!', '项目全文搜索', 'simple_grep', 'simplefinder#IGrep', '输入关键字实时搜索'],
  ['%', '缓冲区', 'simple_buffers', 'simplefinder#Buffers', '切换已打开的文件'],
  ["'", '最近文件', 'simple_recent', 'simplefinder#RecentFiles', '从打开记录中查找'],
  ['?', '快捷键', 'simple_key_search', 'simplewhichkey#Search', '搜索键位与插件动作'],
]

var query_history: list<string> = []
const HINTS = ['输入搜索  ↑↓ 选择  Enter 打开  F1 帮助  Esc', '↑↓ 选择   Enter 打开   F1 帮助',
  '↑↓  Enter  F1  Esc', 'F1 帮助', 'F1']
const LINE_HINTS = ['↑↓ 预览  Enter 跳转  ^V 左右  ^X 上下  ^T 标签  F1',
  'Enter 跳转  ^V 左右  ^X 上下  ^T 标签  F1', 'Enter  ^V 左右  ^X 上下  ^T 标签  F1',
  '↑↓  Enter  ^V ^X ^T  F1', 'Enter  F1 帮助', 'F1']
const INVALID_HINTS = ['^U 清空  F1 帮助  Esc', '^U 清空  F1', '^U 清空', '^U']
const TITLE_KEYS = {Enter: "\<CR>", '^U': "\<C-U>", '^V': "\<C-V>", '^X': "\<C-X>",
  '^T': "\<C-T>", BS: "\<BS>"}
const GUIDE = ['F1     返回', '↑↓     选择', 'Tab    下一项', 'Enter  打开',
  '双击   打开', '滚轮   选择', 'PgUp   上一页', 'PgDn   下一页', 'Home   首项',
  'End    末项', ':42    预览行', ':+5    后五行', ':-5    前五行', 'Ctrl-G 返回', 'Ctrl-C 关闭面板']
const LINE_GUIDE = ['F1/Ctrl-G 返回', 'Enter  跳转', '↑↓     预览', 'Ctrl-V 左右分屏', 'Ctrl-X 上下分屏',
  'Ctrl-T 新标签页', 'Ctrl-U 清空', 'BS     退格', '双击   跳转', '滚轮   预览',
  'PgUp/Dn 翻页', 'Home/End 首尾', '42:8   字节列 8', 'Ctrl-C 关闭面板']
const COLUMN_GUIDE = ['点正文 选字符', '点行号 保留列', 'Tab/S-Tab 选字']

const PREFIXES = join(mapnew(ROUTES, (_, route) => route[0]), '')
const ROUTE_IDS = ['simple_quick_open'] + mapnew(ROUTES, (_, route) => route[2])

def Choices(native: bool = false): list<list<string>>
  var available = g:VimrcWorkbenchCapabilities(ROUTE_IDS)
  if native && index(available, 'simple_quick_open') < 0
    return []
  endif
  var choices: list<list<string>> = []
  var lsp = false
  for route in ROUTES
    if !empty(route[2]) && index(available, route[2]) < 0
      continue
    endif
    if route[3] ==# 'simplecc#WorkspaceSymbolLive'
      if !get(g:, 'simplecc_workspace_symbol_live_query', 0)
          || !exists('*simplecc#WorkbenchSupports')
          || !call('simplecc#WorkbenchSupports', ['workspace_symbol'])
        continue
      endif
      lsp = true
    elseif (route[0] ==# '#' && lsp)
        || (route[0] ==# '>' && empty(available) && empty(g:VimrcWorkbenchCapabilities()))
      continue
    endif
    add(choices, route)
  endfor
  return choices
enddef

def Close()
  g:VimrcCloseFileItems()
  if has('popupwin')
    for win in popup_list()
      if getwinvar(win, 'vimrc_go', false)
        popup_close(win)
      endif
    endfor
  endif
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), bufname(), b:changedtick, line('.'), col('.'), getcwd()]
enddef

# Match the host and SimpleFinder convention of 1-based byte columns.
# Vim aligns cursor() inside a UTF-8 character to the character's start.
def Location(query: string): list<number>
  if query !~# '^[+-]\=\d\{1,9}\%(:\d\{1,9}\)\=$'
    return []
  endif
  var parts = split(query, ':')
  var row = str2nr(parts[0])
  if query =~# '^[+-]'
    row += line('.')
  endif
  var column = str2nr(get(parts, 1, '1'))
  return row > 0 && row <= line('$') && column > 0 ? [row, column] : []
enddef

def Jump(target: list<number>, key: string = ''): bool
  if empty(target)
    g:VimrcWarn('请输入有效的行号和字节列，例如 :42:8 或 :+5')
    return false
  endif
  # Resolve relative locations in the original view. A split shares the
  # live buffer, including edits that haven't been written to disk.
  if index(["\<C-V>", "\<C-X>", "\<C-T>"], key) >= 0
    if &buftype != '' || &diff || &scrollbind || &cursorbind || &previewwindow
      g:VimrcWarn('请在未绑定的普通编辑窗口中打开分屏')
      return false
    endif
    var origin = win_getid()
    var buf = bufnr()
    var tick = b:changedtick
    try
      if key ==# "\<C-V>"
        rightbelow vsplit
      elseif key ==# "\<C-X>"
        rightbelow split
      else
        tab split
      endif
    catch /^Vim\%((\a\+)\)\=:E36:/
      # The E36 message itself gets truncated on a narrow screen.
      echohl WarningMsg
      echomsg key ==# "\<C-V>" ? '窗口太窄' : '窗口太矮'
      echohl None
      return false
    catch
      g:VimrcWarn('无法打开新视图：' .. v:exception)
      return false
    endtry
    if win_getid() == origin || bufnr() != buf || b:changedtick != tick
      g:VimrcWarn('窗口或内容已变化，已取消跳转')
      return false
    endif
  endif
  normal! m'
  cursor(target[0], target[1])
  normal! zvzz
  return true
enddef

def ShowChoices(menu: dict<any>, win: number)
  menu.line = false
  menu.step = 0
  menu.controls = [['Enter', ' 打开']]
  var height = max([1, min([len(menu.items), &lines - 5])])
  View.MenuColors(win, [['Title', '\s*\zs\S\+'], ['Comment', '\s*\S\+\s\+\S\+\s\+\zs.*']])
  View.MenuList(menu, win, menu.items, menu.choice, height)
enddef

def Preview(menu: dict<any>, win: number, previous: number = -1)
  var target = Location(menu.query)
  var lines: list<dict<any>> = []
  var mark: list<number> = []
  var first = 1
  var at = line('.')
  var gutter = 0
  var invalid = empty(target) && !empty(menu.query)
  menu.height = View.MenuFrame(win, menu.width, max([1, min([9, &lines - 5])]),
    invalid ? 1 : line('$'), false, true)
  if invalid
    add(lines, View.Line(Card.Clip(printf('行号 1–%d   :行:字节列   :+5   :-5', line('$')),
      menu.width), 'WarningMsg'))
  else
    # Inspect a bounded window in the unsaved buffer. Keep a clicked row
    # under the pointer until the selection reaches a viewport boundary.
    if empty(target)
      target = [at, col('.')]
    endif
    at = target[0]
    first = 1 + View.First(at - 1, line('$'), menu.height, previous - 1)
    var last = min([line('$'), first + menu.height - 1])
    var digits = strlen(string(last))
    for i in range(first, last)
      var text = getline(i)
      var pointer = i == at ? '>' : ' '
      var prefix = printf('%s%5d  ', pointer, i)
      # Leave room for a clipped prefix and one double-width target.
      if menu.width < max([5, digits]) + 6
        prefix = menu.width >= digits + 5 ? printf('%s%*d ', pointer, digits, i) : pointer
      endif
      gutter = strwidth(prefix)
      var room = menu.width - gutter
      if i == at
        var focus = Card.Focus(text, target[1], room)
        if strwidth(focus.text) <= room
          mark = [len(lines) + 1, strlen(prefix) + focus.offset + 1, focus.length]
        endif
        var selected = View.Line(View.Pad(prefix .. focus.text, menu.width), 'CursorLine')
        View.Mark(selected, 'Title', 1, strlen(prefix))
        add(lines, selected)
      else
        add(lines, View.SourceLine(i, prefix, text, room))
      endif
    endfor
  endif
  var counter = empty(target) ? '1–' .. line('$') : printf('%d/%d', at, line('$'))
  var hints = LINE_HINTS
  if has_key(menu, 'Activate')
    # Keep the split buttons visible as the address or counter grows.
    # An invalid address offers correction only, never a jump.
    var reset = empty(menu.query) ? 'BS 返回' : '^U 清空'
    menu.controls = [['Enter', ' 跳转'], ['^V', ' 左右'], ['^X', ' 上下'],
      ['^T', ' 标签'], ['^U', ' 清空'], ['BS', ' 返回']]
    hints = invalid ? INVALID_HINTS : [
      'Enter 跳转 ^V 左右 ^X 上下 ^T 标签 ' .. reset .. ' F1',
      'Enter 跳转  ^V 左右  ^X 上下  ^T 标签  F1',
      'Enter 跳转  ^V ^X ^T  ' .. reset .. '  F1',
      'Enter  ^V ^X ^T  F1', 'Enter  F1', 'F1']
  endif
  var title = View.MenuTitle(menu, '跳转', menu.width, counter, hints, ':')
  popup_setoptions(win, {title: title})
  View.MenuRows(win, lines, 1, menu.height)
  menu.hit = {first: first, top: 1, count: empty(target) ? 0 : len(lines), at: at, step: 0,
    columns: has_key(menu, 'caret'), gutter: gutter, column: get(target, 1, 1)}
  if !empty(mark) && has('textprop')
    var buf = winbufnr(win)
    if empty(prop_type_get('VimrcGoTarget', {bufnr: buf}))
      prop_type_add('VimrcGoTarget', {bufnr: buf, highlight: 'IncSearch', priority: 30})
    endif
    prop_add(mark[0], mark[1], {bufnr: buf, type: 'VimrcGoTarget', length: mark[2]})
  endif
enddef

def SetLocation(menu: dict<any>, win: number, row: number, column: number, previous: number)
  menu.query = string(max([1, min([line('$'), row])])) .. (column > 1 ? ':' .. column : '')
  if has_key(menu, 'caret')
    menu.caret = strlen(menu.query)
    menu.history_index = 0
  endif
  Preview(menu, win, previous)
enddef

def MoveLine(menu: dict<any>, win: number, row: number, previous: number, cell: number = -1)
  var hit = menu.hit
  var column = hit.column
  if cell >= hit.gutter
    # The active row can be clipped at either end. Other rows show the
    # beginning of the source. A gutter or padding click keeps the column.
    var point = Card.Focus(getline(row), row == hit.at ? column : 1,
      menu.width - hit.gutter, cell - hit.gutter)
    if point.column > 0
      column = point.column
    endif
  endif
  if cell >= 0 && row == hit.at && column == hit.column
    return
  endif
  SetLocation(menu, win, row, column, previous)
enddef

def MoveCharacter(menu: dict<any>, win: number, delta: number)
  var hit = menu.hit
  if hit.count == 0
    return
  endif
  var text = getline(hit.at)
  if empty(text)
    return
  endif
  var index = charidx(text, min([hit.column - 1, strlen(text) - 1])) + delta
  var offset = index < 0 ? -1 : byteidx(text, index)
  if offset >= 0 && offset < strlen(text)
    SetLocation(menu, win, hit.at, offset + 1, hit.first)
  endif
enddef

def LineKey(menu: dict<any>, win: number, event: string)
  var key = View.Pointer(menu, event, function(MoveLine, [menu, win]))
  if index(["\<CR>", "\<kEnter>", "\<C-V>", "\<C-X>", "\<C-T>"], key) >= 0
    var target = empty(menu.query) ? [line('.'), col('.')] : Location(menu.query)
    if !empty(target)
      popup_close(win)
      if Jump(target, key)
        View.RememberQuery(menu)
      endif
    endif
    return
  elseif empty(menu.query) && index(["\<BS>", "\<C-H>", "\<Del>"], key) >= 0
    ShowChoices(menu, win)
    return
  elseif menu.hit.columns && (key ==# "\<Tab>" || key ==# "\<S-Tab>")
    MoveCharacter(menu, win, key ==# "\<Tab>" ? 1 : -1)
    return
  elseif index(["\<Down>", "\<C-N>", "\<Up>", "\<C-P>", "\<PageDown>", "\<PageUp>"], key) >= 0
    var step = key ==# "\<PageDown>" || key ==# "\<PageUp>" ? max([1, menu.height - 1]) : 1
    var forward = index(["\<Down>", "\<C-N>", "\<PageDown>"], key) >= 0
    MoveLine(menu, win, menu.hit.at + (forward ? step : -step), -1)
    return
  elseif key ==# "\<Home>" || key ==# "\<End>"
    MoveLine(menu, win, key ==# "\<Home>" ? 1 : line('$'), -1)
    return
  elseif View.RecallQuery(menu, key) || View.EditQuery(menu, key, true)
    Preview(menu, win)
  endif
enddef

def Dispatch(prefix: string, query: string, native: bool = false): bool
  if prefix ==# ':'
    return Jump(Location(query))
  endif
  # Resolve again at selection time. The server or a per-action opt-out
  # may have changed while the launcher was visible.
  for route in Choices(native)
    if prefix !=# route[0]
      continue
    endif
    if empty(query) && !empty(route[2])
      # The regular action already wakes the picker and refreshes the host.
      return g:VimrcWorkbenchAction(route[2])
    elseif prefix ==# '!!'
      if !g:JVidePeek(query)
        return false
      endif
    elseif prefix ==# '['
      if !g:JVideFile(query)
        return false
      endif
    elseif route[3] ==# 'actions'
      g:VimrcOpenActions(query)
    elseif route[3] ==# 'problems'
      g:VimrcOpenProblems('all', query)
    elseif prefix ==# '&'
      call(route[3], [false, query])
    elseif prefix ==# '^'
      if !g:VimrcTodos(query)
        return false
      endif
    elseif prefix ==# ';'
      if !g:VimrcTaskFind(query)
        return false
      endif
    elseif index(['%', "'"], prefix) >= 0 && !get(g:, 'simplefinder_initial_query', 0)
      g:VimrcWarn('请更新 SimpleFinder 以使用预填搜索')
      return false
    else
      call(route[3], [query])
    endif
    if native
      g:VimrcWorkbenchDidRun()
    endif
    return true
  endfor
  if !native
    g:VimrcWarn('当前窗口不支持该入口，请用 :VimrcGo 查看可用项')
  endif
  return false
enddef

# A bridge negotiates the picker vocabulary by hook name. Keep it separate
# from PREFIXES: file, line and command queries belong to the native host.
const QUERY_PREFIXES = '@#!=~%^,;*'
const QUERY_PREFIXES_V2 = QUERY_PREFIXES .. "]$+&'?"

def WorkbenchQuery(input: string, prefixes: string): bool
  if empty(input) || strlen(input) > 1024 || strchars(input) > 256
      || input =~# '[\x00-\x1f\x7f-\x9f]'
    return false
  endif
  var prefix = strcharpart(input, 0, 1)
  if stridx(prefixes, prefix) < 0 || (prefix ==# '~' && stridx(input, '/') > 0)
    return false
  endif
  # Only an adjacent pair selects literal preview. '! !foo' continues to
  # search for '!foo' in the existing live grep picker.
  if stridx(input, '!!') == 0 && !empty(g:VimrcWorkbenchCapabilities(['simple_peek_text']))
    prefix = '!!'
  endif
  return Dispatch(prefix, trim(strpart(input, strlen(prefix)), ' ', 1), true)
enddef

def g:VimrcWorkbenchQuery(input: string): bool
  return WorkbenchQuery(input, QUERY_PREFIXES)
enddef

# A v17 host may show a small local quickfix preview. Disabling this
# opt-in leaves the SimpleFinder picker (including & queries) available.
def g:VimrcWorkbenchResultsV2(): bool
  return !!get(g:, 'vimrc_native_quickfix', true) && g:VimrcLocalProjectSource()
enddef

def g:VimrcWorkbenchQueryV2(input: string): bool
  return WorkbenchQuery(input, QUERY_PREFIXES_V2)
enddef

def g:VimrcWorkbenchQueryV3(input: string): bool
  return WorkbenchQuery(input, QUERY_PREFIXES_V2 .. '[')
enddef

def Select(menu: dict<any>, win: number, event: string): bool
  if (event ==# "\<Esc>" && !has_key(menu, 'guide')) || event ==# "\<C-C>"
    popup_close(win)
    return true
  endif
  if menu.source !=# Source()
    popup_close(win)
    g:VimrcWarn('源窗口、光标或内容已变化，请重新打开快速导航')
    return true
  endif
  if View.GuideKey(menu, win, event, menu.line ? menu.line_guide : GUIDE)
    return true
  endif
  if menu.line
    LineKey(menu, win, event)
    return true
  endif
  var key = View.MenuKey(menu, win, event)
  var enter = key ==# "\<CR>" || key ==# "\<kEnter>"
  # The interactive menu must dispatch ! immediately to live grep. Use
  # Ctrl-T for the text preview route that takes !! in a complete query.
  if key ==# "\<C-T>" && indexof(menu.rows, (_, row) => row[0] ==# '!!') >= 0
    popup_close(win)
    Dispatch('!!', '')
    return true
  elseif !enter && key !~# '^[[:print:]]$'
    return true
  endif
  var prefix = enter ? menu.rows[line('.', win) - 1][0] : key
  var query = ''
  if prefix ==# ':'
    menu.line = true
    menu.choice = line('.', win)
    View.MenuColors(win, [])
    Preview(menu, win)
    return true
  elseif !enter && stridx(PREFIXES, key) < 0
    prefix = ''
    query = key
  endif
  popup_close(win)
  try
    Dispatch(prefix, query)
  catch
    g:VimrcWarn(v:exception)
  endtry
  return true
enddef

def ChoiceLine(route: list<string>, width: number): string
  var key = empty(route[0]) ? 'Enter' : route[0] ==# '!!' ? '^T' : route[0]
  if width < 22
    return Card.Clip(printf('%-3S %s', key ==# 'Enter' ? 'CR' : key, route[1]), width)
  endif
  var label = printf(' %-6S %s', key, route[1])
  return width < 34 ? label : Card.Clip(View.Pad(label, 24) .. route[4], width)
enddef

def Layout(menu: dict<any>, win: number, current: number)
  menu.pressed = ''
  if View.ShowGuide(menu, win, current)
    return
  endif
  var width = max([1, min([64, &columns - 5])])
  menu.width = width
  menu.name = width < 22 ? '导航' : '快速导航'
  menu.items = mapnew(menu.rows, (_, route) => ChoiceLine(route, width))
  if menu.line
    View.MenuColors(win, [])
    Preview(menu, win)
  else
    menu.choice = max([1, current])
    ShowChoices(menu, win)
  endif
enddef

def Open(query: string, start_line: bool = false)
  Close()
  if query =~# '[[:cntrl:]]' || strlen(query) > 4096
    g:VimrcWarn('快速导航只接受单行短查询')
    return
  endif
  if !empty(query)
    var prefix = stridx(query, '!!') == 0 ? '!!' : strcharpart(query, 0, 1)
    if stridx(PREFIXES, prefix) < 0 || (prefix ==# '~' && stridx(query, '/') > 0)
      Dispatch('', query)
    else
      Dispatch(prefix, trim(strpart(query, strlen(prefix)), ' ', 1))
    endif
    return
  endif
  if !has('popupwin')
    g:VimrcWarn('请在 :VimrcGo 后直接输入查询，例如 :VimrcGo :42')
    return
  endif
  var rows = Choices()
  var menu = {rows: rows, source: Source(), query: '', query_history: query_history,
    line: start_line, choice: 1, hints: HINTS}
  var win = popup_menu([''], {
    filter: function(Select, [menu]), mapping: false, drag: false, wrap: false,
  })
  menu.id = win
  setwinvar(win, 'vimrc_go', true)
  View.SetupMenu(win, menu, function(Layout, [menu, win]), true)
  if has_key(menu, 'caret') && get(g:, 'jvide_terminal_mouse', true)
    menu.title_keys = TITLE_KEYS
    menu.Activate = Select
  endif
  menu.line_guide = LINE_GUIDE + (has_key(menu, 'caret') ? COLUMN_GUIDE : ['单击   预览'])
  Layout(menu, win, 1)
enddef

Close()
command! -nargs=* VimrcGo call Open(<q-args>)
command! VimrcGoLine call Open('', true)
