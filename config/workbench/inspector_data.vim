vim9script

# Run in the *source* window. Optional providers only supply detached,
# bounded caches. A pane refresh must never request a diff or wake an LSP.
const LIMIT = 128
const TOOLS = [
  ['simple_quick_open', '快速导航'],
  ['simple_actions', '命令面板'],
  ['simple_problems', '项目问题'],
  ['simple_test_setup', '配置测试运行器'],
  ['simple_test_results', '测试结果与日志'],
  ['simple_task_log', '任务输出'],
  ['simple_finder_loclist', '窗口位置列表'],
  ['simple_finder_quickfix', '筛选 quickfix'],
  ['simple_git_review', '审阅 Git 改动'],
  ['simple_treesitter_pick', '搜索全部符号'],
  ['simple_tree_reveal', '在文件树中定位'],
  ['simple_terminal_project', '项目终端'],
  ['simple_timeline', '文件时间线'],
]

export def Identity(): list<any>
  return !&diff && g:VimrcLocalProjectSource() && !empty(g:VimrcWorkbenchCapabilities(['simple_inspector']))
    ? [win_getid(), bufnr(), b:changedtick, expand('%:p'), g:VimrcCachedRoot()] : []
enddef

def Snapshot(name: string, args: list<any>): dict<any>
  if exists('*' .. name)
    try
      var data: any = call(name, args)
      if type(data) == v:t_dict && type(get(data, 'items', 0)) == v:t_list
        return data
      endif
    catch
      # Never preserve an old selection when the provider disappears.
    endtry
  endif
  return {items: []}
enddef

def Clean(text: string): string
  return substitute(strcharpart(text, 0, 256), '[[:cntrl:]]', ' ', 'g')
enddef

def Group(key: string, title: string, rows: list<dict<any>>, partial: bool = false): dict<any>
  return {key: key, title: title, rows: rows, partial: partial}
enddef

def Tools(): dict<any>
  var rows: list<dict<any>> = []
  var available = g:VimrcWorkbenchCapabilities(mapnew(TOOLS, (_, tool) => tool[0]))
  var task = g:VimrcTaskSummary()
  for [id, title] in TOOLS
    if index(available, id) < 0
      continue
    endif
    var row: dict<any> = {action: id, label: title, icon: '›', style: 'Identifier'}
    if id ==# 'simple_task_log'
      if get(task, 'id', 0) <= 0
        continue
      endif
      row.task = task.id
      row.label ..= ' · ' .. task.phase
    endif
    add(rows, row)
  endfor
  return Group('o', '工具', rows)
enddef

const MARKS = {error: 'E', warning: 'W', info: 'I', hint: 'H'}
const STYLES = {error: 'VimrcInspectorError', warning: 'WarningMsg', info: 'Type', hint: 'Comment'}
const PHASES = {setup: '○', stale: '↻', running: '…', done: '✓', failed: '✗', timeout: '!', cancelled: '–'}

# The same projection is used again at dispatch, even when changedtick
# is identical. Diagnostics and hunk boundaries can change independently.
export def Section(key: string): dict<any>
  if key ==# 'o'
    return Tools()
  endif
  var rows: list<dict<any>> = []
  var data: dict<any>
  var title: string
  if key ==# 'd'
    data = Snapshot('simplecc#DiagnosticSnapshot',
      exists('*simplecc#DiagnosticCurrent') ? [bufnr(), true] : [bufnr()])
    title = '诊断'
  elseif key ==# 'h'
    data = Snapshot('simplegit#HunkSnapshot', [bufnr(), LIMIT])
    title = 'Git 改动'
  elseif key ==# 't'
    data = g:VimrcTestIndex(true)
    title = '测试 · ' .. (empty(get(data, 'runner', '')) ? '未配置' : data.runner)
  else
    data = Snapshot('simpletreesitter#SymbolSnapshot', [bufnr(), LIMIT])
    title = '符号'
  endif
  var items = get(data, 'items', [])
  for item in items[: LIMIT - 1]
    if type(item) != v:t_dict
      continue
    endif
    var lnum = get(item, key ==# 'd' ? 'line' : 'lnum', 0)
    var column = get(item, 'column', 1)
    if type(lnum) != v:t_number || lnum < 1 || lnum > line('$')
        || type(column) != v:t_number || column < 1 || !get(item, 'fresh', true)
      continue
    endif
    var row: dict<any> = {lnum: lnum, column: column, target: item}
    if key ==# 'd'
      if !has_key(MARKS, get(item, 'kind', '')) || type(get(item, 'text', 0)) != v:t_string
        continue
      endif
      var code = get(item, 'code', '')
      row.label = Clean((empty(code) ? '' : code .. ' ') .. item.text)
      row.icon = MARKS[item.kind]
      row.style = STYLES[item.kind]
    elseif key ==# 't'
      row.runner = data.runner
      row.revision = data.revision
      row.label = Clean(item.label)
      var text = getline(lnum)
      var start = stridx(text, split(item.label, '::')[-1])
      row.column = 1 + (start >= 0 ? start : max([0, match(text, '\S')]))
      row.icon = get(PHASES, item.phase, '▷')
      row.style = item.phase ==# 'done' ? 'MoreMsg'
        : index(['failed', 'timeout'], item.phase) >= 0 ? 'VimrcInspectorError' : 'Special'
    elseif key ==# 'h'
      row.icon = item.new_count == 0 ? '−' : item.old_count == 0 ? '+' : '~'
      row.style = item.new_count == 0 ? 'WarningMsg' : item.old_count == 0 ? 'MoreMsg' : 'Type'
      row.label = printf('+%d −%d  %s', item.new_count, item.old_count,
        trim(Clean(getline(lnum))))
    else
      row.icon = toupper(strcharpart(item.kind, 0, 1))
      row.style = 'Function'
      var parent = get(item, 'container_name', '')
      row.label = Clean(empty(parent) ? item.name : parent .. '.' .. item.name)
    endif
    add(rows, row)
  endfor
  return Group(key, title, rows, get(data, 'partial', false)
    || max([len(items), get(data, 'total', 0)]) > LIMIT)
enddef

export def Model(): dict<any>
  var identity = Identity()
  if empty(identity)
    return {}
  endif
  var git = g:VimrcWorkbenchGit()
  var details = empty(git.head) ? &filetype : printf('%s   +%d ~%d −%d',
    git.head, git.added, git.changed, git.removed)
  return {identity: identity, file: Clean(expand('%:t')) .. (&modified ? '  [+]' : ''),
    details: details, groups: mapnew(['d', 't', 'h', 's', 'o'], (_, key) => Section(key))}
enddef
