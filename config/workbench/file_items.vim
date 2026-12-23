vim9script

import './inspector_data.vim' as Data
import './inspector_card.vim' as Card
import './picker_view.vim' as View

# Keep provider objects in Vim. Native previews use a checked identity to
# reopen this picker on the exact row, even after a provider reordered it.
const GROUPS = {d: 'diagnostic', t: 'test', h: 'hunk', s: 'symbol'}
const FILTERS = {
  diagnostic: 'd', error: 'd', warning: 'd', info: 'd', hint: 'd',
  test: 't', failed: 't', done: 't', running: 't', timeout: 't', cancelled: 't',
  git: 'h', hunk: 'h', symbol: 's',
}
const ACTIONS = {
  run: 'simple_test_nearest', log: 'simple_task_log', failure: 'simple_test_results',
  fix: 'simple_fix_preview', code: 'simple_code_action', diff: 'simple_git_hunk',
  setup: 'simple_test_setup', debug: 'simple_debug_test',
}
const ROW_ACTIONS = {t: ['run', 'debug', 'failure', 'log'], d: ['fix', 'code'], h: ['diff']}
var panel: dict<any> = {}

def Identity(): list<any>
  return empty(g:VimrcWorkbenchCapabilities(['simple_file_items'])) ? [] : Data.Identity()
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), b:changedtick, expand('%:p'), line('.'), col('.'), getcwd(), &filetype]
enddef

def Item(identity: list<any>, key: string, row: dict<any>): dict<any>
  var kind = GROUPS[key]
  var context = key ==# 'h' ? 'git' : get(row.target, key ==# 't' ? 'phase' : 'kind', '')
  var label = strcharpart(row.label, 0, 256)
  var detail = strcharpart(trim(kind .. ' ' .. context), 0, 80)
  var public = {kind: kind, line: row.lnum, column: row.column, label: label, detail: detail,
    fingerprint: sha256(string([identity, row]))}
  return {key: key, row: row, public: public,
    search: tolower(printf('%s %s %d:%d', label, detail, row.lnum, row.column))}
enddef

def Collect(identity: list<any>): list<dict<any>>
  if empty(identity)
    return []
  endif
  # Interleave providers so a long list of symbols cannot hide every test.
  var keys = ['d', 't', 'h', 's']
  var groups = mapnew(keys, (_, key) => Data.Section(key).rows)
  var result: list<dict<any>> = []
  for i in range(max(mapnew(groups, (_, group) => len(group))))
    for [j, key] in items(keys)
      if i < len(groups[j]) && !empty(trim(groups[j][i].label))
        add(result, Item(identity, key, groups[j][i]))
        if len(result) == 128
          return result
        endif
      endif
    endfor
  endfor
  return result
enddef

def g:VimrcWorkbenchFileItemsEnabled(): bool
  return !!get(g:, 'vimrc_native_file_items', true) && !empty(Identity())
enddef

def g:VimrcWorkbenchFileItems(): list<dict<any>>
  if !get(g:, 'vimrc_native_file_items', true)
    return []
  endif
  var items = Collect(Identity())
  if !empty(items) && get(g:, 'vimrc_native_file_actions', true)
    # Resolve readiness once per snapshot, even for a file with 128 tests.
    var available = g:VimrcWorkbenchCapabilities(values(ACTIONS))
    for item in items
      var actions = filter(copy(get(ROW_ACTIONS, item.key, [])), (_, op) => Allowed(op, item, available))
      if !empty(actions)
        item.public.actions = actions
      endif
    endfor
  endif
  return mapnew(items, (_, item) => item.public)
enddef

def Closed(id: number, _: any)
  if get(panel, 'id', 0) != id
    return
  endif
  var old = panel
  panel = {}
  if old.timer >= 0
    timer_stop(old.timer)
  endif
  View.Changed()
enddef

def g:VimrcCloseFileItems()
  if !empty(panel)
    popup_close(panel.id)
  endif
enddef

def Current(): bool
  return !empty(panel) && panel.source ==# Source() && panel.identity ==# Identity()
enddef

def Selected(): dict<any>
  return get(panel.visible, panel.at - 1, {})
enddef

def Allowed(action: string, item: dict<any>, available: list<string> = null_list): bool
  if action !=# 'setup'
    if empty(item)
      return false
    endif
    if action ==# 'debug'
      if item.key !=# 't' || item.row.runner !=# 'pytest'
          || (available is null_list ? empty(g:VimrcWorkbenchCapabilities(['simple_test_nearest']))
            : index(available, 'simple_test_nearest') < 0)
        return false
      endif
    elseif action ==# 'diff'
      if item.key !=# 'h' || !exists('*simplegit#HunkPreview')
        return false
      endif
    elseif action ==# 'fix' || action ==# 'code'
      if item.key !=# 'd' || !exists('*simplecc#DiagnosticCurrent')
        return false
      endif
    elseif item.key !=# 't' || empty(item.row.runner) || (action !=# 'run' && (item.row.target.run_id <= 0
        || item.row.target.phase ==# 'running' || (action ==# 'failure' && item.row.target.phase !=# 'failed')))
      return false
    endif
  endif
  return available is null_list ? !empty(g:VimrcWorkbenchCapabilities([ACTIONS[action]]))
    : index(available, ACTIONS[action]) >= 0
enddef

def Hints(item: dict<any>, width: number): string
  var hints: list<string> = []
  if !empty(item)
    for [act, hint] in [['run', '^R 运行'], ['failure', '^E 失败位置'], ['debug', '^B 调试'], ['log', '^L 日志'],
        ['fix', '^X 修复预览'], ['code', '^A 代码操作'], ['diff', '^D 差异']]
      if Allowed(act, item)
        add(hints, hint)
      endif
    endfor
    if item.key ==# 't' && empty(item.row.runner) && Allowed('setup', item)
      add(hints, '^T 选择测试运行器')
    endif
    add(hints, 'Enter 跳转')
    add(hints, '^V 分屏')
  elseif Allowed('setup', {})
    add(hints, '^T 配置测试')
  endif
  # Plain Ctrl-G reaches Vim on all five hosts. F5 belongs to host builds.
  add(hints, '^G 刷新')
  # Keep whole shortcuts, including Cancel, when a split is narrow.
  while !empty(hints) && strwidth(join(hints + ['Esc 取消'], '  ')) > width
    remove(hints, -1)
  endwhile
  return join(hints + ['Esc 取消'], '  ')
enddef

def Failure(item: dict<any>): dict<any>
  if !Allowed('failure', item)
    return {}
  endif
  var test = item.row.target
  var key = string(test.run_id)
  if !has_key(panel.failures, key)
    panel.failures[key] = g:VimrcIndexedFailure(test.run_id, item.row.runner, test.label)
  endif
  return panel.failures[key]
enddef

def Paint(at: number, previous: number = 0)
  var width = panel.width
  var count = len(panel.visible)
  var height = max([3, &lines - 4])
  var preview = &lines >= 14 && width >= 27 && count > 0 ? min([7, height - 7]) : 0
  var limit = min([9, max([1, height - 2 - (preview > 0 ? preview + 1 : 0)])])
  panel.at = max([1, min([at, count])])
  panel.list_height = limit
  var first = View.First(panel.at - 1, count, limit, previous - 1) + 1
  var selected = Selected()
  var hints = Hints(selected, width)
  var size = printf('%d / %d', count == 0 ? 0 : panel.at, count)
  var query = empty(panel.query) ? '输入筛选' : Card.Clip(panel.query, width - 12, true)
  var heading = (panel.symbols ? '符号' : '当前文件') .. '   ' .. query .. '▏'
  var rows: list<dict<any>> = [View.Line(View.Aligned(heading, size, width), 'Title')]
  var cursor = 2
  var prior = get(panel, 'preview', {})
  panel.preview = {}
  if count == 0
    add(rows, View.Line(Card.Clip('没有匹配项   Ctrl-U 清空筛选', width), 'Comment'))
    if height >= 4
      add(rows, View.Line(Card.Clip('test 测试   git 改动   error 错误   symbol 符号', width), 'Type'))
    endif
  else
    for index in range(first, min([count, first + limit - 1]))
      var item = panel.visible[index - 1]
      var row = item.row
      var current = index == panel.at
      var prefix = printf('%s %s %4d  ', current ? '›' : ' ', row.icon, row.lnum)
      var detail = item.public.detail
      var text = View.Aligned(prefix .. item.public.label, detail, width)
      var content = current ? View.Line(View.Pad(text, width), 'PmenuSel') : View.Line(text)
      if current
        cursor = len(rows) + 1
      else
        View.Mark(content, row.style, 1, strlen(prefix))
        if strridx(text, detail) == strlen(text) - strlen(detail)
          View.Mark(content, 'Comment', strlen(text) - strlen(detail) + 1)
        endif
      endif
      add(rows, content)
    endfor
    if preview > 0
      var failure = Failure(selected)
      var target = empty(failure) ? selected.row : failure
      var file = strtrans(expand('%:t')) .. (&modified ? '  [+]' : '')
      var site = printf('%d:%d', target.lnum, target.column)
      if !empty(failure)
        file ..= '   ' .. failure.text
      endif
      add(rows, View.Line(View.Aligned(file, site, width),
        empty(failure) ? 'Identifier' : 'VimrcInspectorError'))
      # Keep the excerpt on an unrelated background refresh. A different
      # selection or a new test failure opens at its own source location.
      var start = get(prior, 'fingerprint', '') ==# selected.public.fingerprint ? prior.first : 0
      var top = len(rows) + 1
      var line = View.Excerpt(rows, width, preview, target, !empty(failure), start)
      panel.preview = {top: top, height: len(rows) - top + 1, first: line,
        fingerprint: selected.public.fingerprint}
    endif
  endif
  add(rows, View.Line(Card.Clip(hints, width), 'Type'))
  View.Draw(panel, rows, cursor, first, 2, min([count, limit]))
enddef

def ScrollPreview(row: number, delta: number)
  var excerpt = panel.preview
  if empty(excerpt) || row < excerpt.top || row >= excerpt.top + excerpt.height
    return
  endif
  var first = excerpt.first + delta
  if first >= 1 && first + excerpt.height - 1 <= line('$')
    excerpt.first = first
    Paint(panel.at, panel.hit.first)
  endif
enddef

def Matching(items: list<dict<any>>, query: string, symbols: bool): list<dict<any>>
  var words = split(tolower(query))
  var first = get(words, 0, '')
  var group = symbols ? 's' : get(FILTERS, first, '')
  var visible = filter(copy(items), (_, item) => empty(group) || group ==# item.key)
  if !empty(group) && !symbols && first !=# GROUPS[group] && first !=# 'git'
    # A status filter must not match a passing test named test_failed_login.
    filter(visible, (_, item) => item.public.detail ==# GROUPS[group] .. ' ' .. first)
  endif
  for word in words
    filter(visible, (_, item) => stridx(item.search, word) >= 0)
  endfor
  return visible
enddef

def Filter(keep: string = ''): bool
  panel.visible = Matching(panel.items, panel.query, panel.symbols)
  var index = empty(keep) ? 0 : indexof(panel.visible, (_, item) => item.public.fingerprint ==# keep)
  if index < 0
    return false
  endif
  Paint(index + 1)
  return true
enddef

# Running the selected test leaves the picker and the source cursor in place.
# Only the exact run we started may update the row. Background provider
# reorderings never put another target under the user's next keystroke.
def UpdateRun()
  if empty(panel) || empty(panel.running)
    return
  endif
  if !Current()
    g:VimrcCloseFileItems()
    return
  endif
  var running = panel.running
  var item = running.item
  for row in Data.Section('t').rows
    if row.revision == item.row.revision && row.lnum == item.row.lnum
        && row.target.label ==# item.row.target.label && row.target.run_id == running.id
      extend(item, Item(panel.identity, 't', row), 'force')
      if row.target.phase !=# 'running'
        panel.running = {}
      endif
      Paint(panel.at, panel.hit.first)
      return
    endif
  endfor
  panel.running = {}
enddef

def Schedule()
  if !empty(panel) && !empty(panel.running) && panel.timer < 0
    panel.timer = timer_start(0, (_) => {
      panel.timer = -1
      UpdateRun()
    })
  endif
enddef

def ObserveRun()
  panel.running = {}
  for item in panel.items
    if item.key ==# 't' && item.row.target.phase ==# 'running' && item.row.target.run_id > 0
      panel.running = {item: item, id: item.row.target.run_id}
      break
    endif
  endfor
enddef

def Live(item: dict<any>, identity: list<any>): bool
  return indexof(Data.Section(item.key).rows, (_, row) => row ==# item.row) >= 0
    && identity ==# Identity()
enddef

# Both the popup and the host act on the detached provider row. Never move
# the cursor to select a test or dispatch through the nearest-test shortcut.
def Perform(action: string, row: dict<any>): bool
  if action ==# 'run'
    return g:VimrcRunIndexedTest(row.runner, row.lnum, row.target.label, row.revision)
  elseif action ==# 'debug'
    return g:JVideDebug('test', {runner: row.runner, lnum: row.lnum, revision: row.revision,
      label: row.target.label, run_id: row.target.run_id})
  elseif action ==# 'fix' || action ==# 'code'
    return g:VimrcWorkbenchAction(ACTIONS[action], row.target)
  elseif action ==# 'diff'
    call('simplegit#HunkPreview', [row.lnum, row.lnum])
    return true
  elseif action ==# 'log' || action ==# 'failure'
    return g:VimrcIndexedTestResult(row.target.run_id, row.runner, row.target.label, action ==# 'failure')
  endif
  return false
enddef

def g:VimrcWorkbenchFileAction(query: string, fingerprint: string, action: string): bool
  if !empty(panel) || !get(g:, 'vimrc_native_file_actions', true) || !g:VimrcWorkbenchFileItemsEnabled()
      || fingerprint !~# '^[0-9a-f]\{64}$' || query[0] !=# '[' || strchars(query) > 256
      || query =~# '[\x00-\x1f\x7f-\x9f]'
    return false
  endif
  var source = Source()
  var identity = Identity()
  for item in Matching(Collect(identity), trim(strpart(query, 1)), false)
    if item.public.fingerprint ==# fingerprint
      if index(get(ROW_ACTIONS, item.key, []), action) < 0 || !Allowed(action, item)
          || !Live(item, identity) || source !=# Source() || !Perform(action, item.row)
        return false
      endif
      # Diagnostic actions already publish their own workbench update.
      if item.key !=# 'd'
        g:VimrcWorkbenchDidRun()
      endif
      return true
    endif
  endfor
  return false
enddef

def Activate(action: string)
  var item = Selected()
  if action !=# 'setup' && empty(item)
    return
  endif
  if action !=# 'jump' && action !=# 'split' && !Allowed(action, item)
    g:VimrcWarn(action ==# 'run' ? '请选中已保存的测试，确认没有任务正在运行' : '当前条目不支持该操作')
    return
  endif
  if action !=# 'setup' && (!Live(item, panel.identity) || !Current())
    g:VimrcCloseFileItems()
    g:VimrcWarn('文件或条目已变化，请重新打开')
    return
  endif
  if action ==# 'run'
    if Perform(action, item.row) && Current()
      panel.running = {item: item, id: g:VimrcTaskState().id}
      UpdateRun()
    endif
    return
  endif
  var query = panel.query
  var symbols = panel.symbols
  var source = panel.source
  var identity = panel.identity
  g:VimrcCloseFileItems()
  if source !=# Source() || identity !=# Identity()
    return
  endif
  if action ==# 'setup'
    g:VimrcChooseTests(true, (cancel) => {
      # Rebind only after a deliberate selection. Returning to the file
      # picker never runs the case, even when its name is unique.
      if identity !=# Identity()
        return
      endif
      if cancel
        Open(query, get(get(item, 'public', {}), 'fingerprint', ''), symbols)
      elseif g:JVideFile('test') && get(item, 'key', '') ==# 't'
        var pos = indexof(panel.visible, (_, candidate) => candidate.row.lnum == item.row.lnum
          && candidate.row.target.label ==# item.row.target.label)
        if pos >= 0
          Paint(pos + 1)
        endif
      endif
    })
    return
  endif
  var row = item.row
  if action !=# 'jump' && action !=# 'split'
    Perform(action, row)
  else
    if action ==# 'split'
      vertical split
      var other = Identity()
      if win_getid() == identity[0] || other[1 :] !=# identity[1 :] || !Live(item, other)
        g:VimrcWarn('新窗口的文件或条目已变化，取消跳转')
        return
      endif
    elseif [line('.'), col('.')] != [row.lnum, row.column]
      normal! m'
    endif
    cursor(row.lnum, row.column)
    normal! zvzz
  endif
enddef

const KEYS = {
  "\<CR>": 'jump', "\<kEnter>": 'jump', "\<C-V>": 'split',
  "\<C-R>": 'run', "\<C-B>": 'debug', "\<C-E>": 'failure', "\<C-L>": 'log',
  "\<C-X>": 'fix', "\<C-A>": 'code', "\<C-D>": 'diff', "\<C-T>": 'setup',
}

def Key(id: number, event: string): bool
  if id != get(panel, 'id', -1)
    return true
  endif
  if event ==# "\<Esc>" || event ==# "\<C-C>" || !Current()
    popup_close(id)
    return true
  endif
  var key = View.Pointer(panel, event, Paint, ScrollPreview)
  if has_key(KEYS, key)
    try
      Activate(KEYS[key])
    catch
      g:VimrcCloseFileItems()
      g:VimrcWarn(v:exception)
    endtry
  elseif index(["\<Down>", "\<C-N>", "\<Tab>", "\<Up>", "\<C-P>", "\<S-Tab>"], key) >= 0
    var delta = index(["\<Down>", "\<C-N>", "\<Tab>"], key) >= 0 ? 1 : -1
    var count = max([1, len(panel.visible)])
    Paint((panel.at - 1 + delta + count) % count + 1)
  elseif index(["\<Home>", "\<End>", "\<PageUp>", "\<PageDown>"], key) >= 0
    var step = max([1, panel.list_height - 1])
    Paint(key ==# "\<Home>" ? 1 : key ==# "\<End>" ? len(panel.visible)
      : panel.at + (key ==# "\<PageUp>" ? -step : step))
  else
    if key ==# "\<C-G>"
      var keep = get(get(Selected(), 'public', {}), 'fingerprint', '')
      panel.items = Collect(panel.identity)
      ObserveRun()
      if Filter(keep)
        return true
      endif
    elseif key ==# "\<C-U>"
      panel.query = ''
      panel.symbols = false
    elseif index(["\<BS>", "\<C-H>", "\<Del>"], key) >= 0
      panel.query = strcharpart(panel.query, 0, max([0, strchars(panel.query) - 1]))
    elseif key =~# '^[[:print:]]$' && strchars(panel.query) < 255
      panel.query ..= key
    else
      return true
    endif
    Filter()
  endif
  return true
enddef

def Open(query: string, keep: string = '', symbols: bool = false): bool
  if strchars(query) > 255 || query =~# '[\x00-\x1f\x7f-\x9f]'
    return false
  endif
  g:VimrcCloseFileItems()
  var source = Source()
  var identity = Identity()
  if empty(identity)
    return false
  endif
  var items = Collect(identity)
  if source !=# Source() || identity !=# Identity()
    return false
  endif
  var width = View.Width()
  var id = View.Open('vimrc_file_items', width, Key, Closed)
  if id <= 0
    return false
  endif
  panel = {id: id, width: width, source: source, identity: identity, items: items,
    visible: [], at: 1, query: query, symbols: symbols, timer: -1, running: {}, failures: {}}
  ObserveRun()
  if !Filter(keep)
    g:VimrcCloseFileItems()
    return false
  endif
  return true
enddef

def g:JVideFile(query: string = ''): bool
  return Open(query)
enddef

def g:VimrcWorkbenchFilePeek(query: string, fingerprint: string): bool
  if !g:VimrcWorkbenchFileItemsEnabled() || fingerprint !~# '^[0-9a-f]\{64}$'
      || empty(query) || index(['[', '@'], query[0]) < 0
    return false
  endif
  if !Open(trim(strpart(query, 1)), fingerprint, query[0] ==# '@')
    return false
  endif
  g:VimrcWorkbenchDidRun()
  return true
enddef

augroup vimrc_file_items
  autocmd!
  autocmd User VimrcWorkbenchChanged call Schedule()
  autocmd VimResized,TabLeave,BufLeave,WinLeave * call g:VimrcCloseFileItems()
  autocmd User SimpleRemoteConnected,SimpleRemoteWorkspaceChanged call g:VimrcCloseFileItems()
augroup END
command! -nargs=* JVideFile call g:JVideFile(<q-args>)
