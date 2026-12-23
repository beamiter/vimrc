vim9script

# One first-keystroke router for the native workbenches and ordinary Vim.
# Providers own subsequent typing, previews, history, cancellation and jobs.
# Queries are data throughout, including pasted bars, quotes and backslashes.
const ROUTES = [
  ['', '文件   文件名或路径:行:列', 'simple_files', 'simplefinder#Files'],
  ['[', '当前文件诊断、测试、改动与符号', 'simple_file_items', 'JVideFile'],
  [':', '跳到行列   :42:8 或 :+5', '', 'line'],
  ['>', '动作面板', '', 'actions'],
  ['@', '当前文件符号', 'simple_treesitter_pick', 'simpletreesitter#PickSymbol'],
  ['#', '工作区符号 · LSP', 'simple_workspace_symbols', 'simplecc#WorkspaceSymbolLive'],
  ['#', '项目符号', 'simple_finder_symbols', 'simplefinder#Symbols'],
  ['~', '跨标签页搜索窗口', 'simple_finder_windows', 'simplefinder#Windows'],
  [']', '与分支或标签对比', 'simple_git_pick_diff', 'simplegit#PickDiff'],
  ['*', '配套测试、实现与头文件', 'simple_finder_related', 'simplefinder#Related'],
  ['$', '项目提交历史', 'simple_git_pick_log', 'simplegit#PickLog'],
  [',', '最近编辑位置', 'simple_finder_changes', 'simplefinder#Changes'],
  ['^', '项目代码待办', 'simple_todos', 'VimrcTodos'],
  ['+', '搜索 Git 改动文件', 'simple_git_grep_changed', 'simplegit#GrepChanged'],
  ['=', '项目问题与诊断', 'simple_problems', 'problems'],
  ['&', '快速修复列表', 'simple_finder_quickfix', 'simplefinder#QuickfixList'],
  [';', '搜索任务日志', 'simple_task_find', 'VimrcTaskFind'],
  ['!!', '项目文本预览 · 包含未保存改动', 'simple_peek_text', 'JVidePeek'],
  ['!', '项目全文搜索', 'simple_grep', 'simplefinder#IGrep'],
  ['%', '已打开的缓冲区', 'simple_buffers', 'simplefinder#Buffers'],
  ["'", '最近文件', 'simple_recent', 'simplefinder#RecentFiles'],
  ['?', '快捷键', 'simple_key_search', 'simplewhichkey#Search'],
]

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

def Jump(query: string): bool
  var target = Location(query)
  if empty(target)
    g:VimrcWarn('请输入有效的行号和字节列，例如 :42:8 或 :+5')
    return false
  endif
  normal! m'
  cursor(target[0], target[1])
  normal! zvzz
  return true
enddef

def Preview(win: number, query: string)
  var target = Location(query)
  var lines: list<string> = []
  var mark: list<number> = []
  if empty(target)
    add(lines, printf('行号 1–%d   :行:字节列   :+5   :-5', line('$')))
  else
    # Read at most five lines of the live buffer. Keep the target character
    # in view even when its byte column is far beyond the popup width.
    for i in range(max([1, target[0] - 2]), min([line('$'), target[0] + 2]))
      var text = getline(i)
      var prefix = printf('%s%5d  ', i == target[0] ? '>' : ' ', i)
      if i == target[0] && !empty(text)
        var offset = charidx(text, min([target[1] - 1, strlen(text) - 1]))
        var room = max([0, (winwidth(win) - strdisplaywidth(prefix) - 4) / 4])
        var start = max([0, offset - room])
        var before = (start > 0 ? '…' : '') .. strcharpart(text, start, offset - start, 1)
        var cell = strcharpart(text, offset, 1, 1)
        mark = [len(lines) + 1, strlen(prefix .. before) + 1, strlen(cell)]
        add(lines, prefix .. before .. cell .. strcharpart(text, offset + 1, 64, 1))
      else
        add(lines, prefix .. strcharpart(text, 0, 64, 1))
      endif
    endfor
  endif
  popup_setoptions(win, {title: ' 跳转 :' .. query .. '   Enter 确认   Esc 取消 ', cursorline: false})
  popup_settext(win, lines)
  if !empty(mark) && has('textprop')
    var buf = winbufnr(win)
    if empty(prop_type_get('VimrcGoTarget', {bufnr: buf}))
      prop_type_add('VimrcGoTarget', {bufnr: buf, highlight: 'IncSearch'})
    endif
    prop_add(mark[0], mark[1], {bufnr: buf, type: 'VimrcGoTarget', length: mark[2]})
  endif
enddef

def Dispatch(prefix: string, query: string, native: bool = false): bool
  if prefix ==# ':'
    return Jump(query)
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

def Select(menu: dict<any>, win: number, key: string): bool
  if key ==# "\<Esc>" || key ==# "\<C-C>"
    popup_close(win)
    return true
  endif
  if menu.source !=# Source()
    popup_close(win)
    g:VimrcWarn('源窗口、光标或内容已变化，请重新打开快速导航')
    return true
  endif
  var enter = key ==# "\<CR>" || key ==# "\<kEnter>"
  if menu.line
    if enter
      if !empty(Location(menu.query))
        popup_close(win)
        Jump(menu.query)
      endif
      return true
    elseif key ==# "\<BS>" || key ==# "\<C-H>" || key ==# "\<Del>"
      menu.query = strpart(menu.query, 0, max([0, strlen(menu.query) - 1]))
    elseif key ==# "\<C-U>"
      menu.query = ''
    elseif key =~# '^[-+:0-9]$' && strlen(menu.query) < 20
      menu.query ..= key
    else
      return true
    endif
    Preview(win, menu.query)
    return true
  endif
  # The interactive menu must dispatch ! immediately to live grep. Use
  # Ctrl-T for the text preview route that takes !! in a complete query.
  if key ==# "\<C-T>" && indexof(menu.rows, (_, row) => row[0] ==# '!!') >= 0
    popup_close(win)
    Dispatch('!!', '')
    return true
  elseif index(["\<Up>", "\<C-P>", "\<S-Tab>"], key) >= 0
    return popup_filter_menu(win, "\<Up>")
  elseif index(["\<Down>", "\<C-N>", "\<Tab>"], key) >= 0
    return popup_filter_menu(win, "\<Down>")
  elseif !enter && key !~# '^[[:print:]]$'
    return true
  endif
  var prefix = enter ? menu.rows[line('.', win) - 1][0] : key
  var query = ''
  if prefix ==# ':'
    menu.line = true
    Preview(win, '')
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

def Open(query: string)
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
  var menu = {rows: rows, source: Source(), query: '', line: false}
  var items = mapnew(rows, (_, route) => printf('  %-3s %s', empty(route[0]) ? '↵' : route[0] ==# '!!' ? '^T' : route[0], route[1]))
  var width = max([1, min([52, &columns - 5])])
  var win = popup_menu(items, {
    title: ' 快速导航   输入搜索   ↑↓ 选择   Esc 取消 ',
    minwidth: width, maxwidth: width, maxheight: max([1, &lines - 5]),
    filter: function(Select, [menu]), mapping: false, drag: false, wrap: false,
  })
  setwinvar(win, 'vimrc_go', true)
enddef

Close()
command! -nargs=* VimrcGo call Open(<q-args>)
