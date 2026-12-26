vim9script

import './picker_view.vim' as View
import './inspector_card.vim' as Card

var recent: list<string> = []
var query_history: list<string> = []
const HINTS = ['输入搜索  ↑↓ 选择  ^F 收藏  Enter 执行  F1 帮助  Esc', '↑↓ 选择   ^F 收藏   Enter 执行   F1 帮助',
  '↑↓  ^F 收藏  Enter  F1', '^F 收藏  F1', 'F1']
const QUERY_HINTS = ['^U 清空  ^F 收藏  Enter 执行  F1 帮助  Esc', '^U 清空   Enter 执行   F1 帮助',
  '^U 清空  F1', 'F1']
const EMPTY_HINTS = ['^U 清空  F1 帮助  Esc', '^U 清空  F1', '^U 清空', '^U']
const TITLE_KEYS = {'^F': "\<C-F>", '^U': "\<C-U>", Enter: "\<CR>"}
const ROW_COLORS = [
  ['MoreMsg', '[+*]'], ['Comment', '..\S.\{-}  \+\zs\a\w*\%( \l\+\)\?'],
  ['Title', '..\S.\{-}  \+\S\+\%( \S\+\)\?  \+\zs\S.*'],
]
const GUIDE = ['F1     返回', '↑↓     选择', 'Enter  执行', '双击   执行', '滚轮   选择',
  'Ctrl-F 切换收藏', '+      查看收藏', '*      最近标记', '@      命令前缀',
  'Ctrl-W 删除一词', 'Ctrl-U 清空搜索', 'PgUp   上一页', 'PgDn   下一页',
  'Home   首项', 'End    末项', 'Ctrl-G 返回', 'Ctrl-C 关闭面板']
# The private catalog is finite. Retain one presentation per ID, never a
# source window, action availability, current ranking or plugin state.
var presentations: dict<dict<any>> = {}

# Keep the picker out of the window layout and out of SimpleFinder's search
# history. Filter a fixed snapshot locally, then dispatch by ID in the source.
def ClosePalette()
  if has('popupwin')
    for id in popup_list()
      if getwinvar(id, 'vimrc_actions', false)
        popup_close(id)
      endif
    endfor
  endif
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), bufname(), b:changedtick, line('.'), col('.'), getcwd()]
enddef

# Cache only candidate keys. A Normal-mode listing changes with global or
# buffer-local remaps. Only index targets from the fixed action catalog.
# Resolve each active binding again, in particular the expression flag which
# is invisible in a listing. Fall back to a full read on older builds.
var mapping_stamp = ''
var targets: dict<bool> = {}
var direct_keys: dict<list<list<string>>> = {}
var display_widths: list<any> = []

def RefreshKeys()
  var stamp = ''
  if exists('*sha256') && empty(&verbosefile) && &verbose == 0
    stamp = sha256(execute('silent nmap'))
  endif
  if empty(stamp) || stamp !=# mapping_stamp
    if empty(targets)
      targets = g:VimrcShortcutTargets()
    endif
    var candidates: dict<list<list<string>>> = {}
    for m in maplist()
      if has_key(targets, m.rhs) && and(m.mode_bits, 1) && m.lhs !~? '^<\%(Plug\|SNR\)>'
        # The displayed spelling only depends on the key. Width depends on
        # the live display options and is checked again when the menu opens.
        if !has_key(candidates, m.rhs)
          candidates[m.rhs] = []
        endif
        var lhs = stridx(m.lhs, '<Space>') == 0 ? ' ' .. strpart(m.lhs, 7) : m.lhs
        add(candidates[m.rhs], [lhs, trim(substitute(m.lhs, '<Space>', 'Space ', 'g'))])
      endif
    endfor
    direct_keys = candidates
    mapping_stamp = stamp
  endif
enddef

# Resolve only visible actions. A global candidate may be shadowed by a
# local binding, including an expression with exactly the same RHS.
def Shortcut(target: string): string
  if !has_key(direct_keys, target)
    return ''
  endif
  var best = ''
  var limit = 12
  for [lhs, key] in direct_keys[target]
    var width = strdisplaywidth(key)
    if width >= limit
      continue
    endif
    var m = maparg(lhs, 'n', false, true)
    if !empty(m) && !m.expr && m.rhs ==# target
      best = key
      limit = width
    endif
  endfor
  return best
enddef

def Presentation(entry: dict<string>): dict<any>
  var command = empty(entry.argument) ? entry.command : entry.command .. ' ' .. entry.argument
  var hint = Shortcut('<Cmd>VimrcAction ' .. entry.id .. '<CR>')
  if empty(hint) && (entry.id ==# 'simple_incoming_calls' || entry.id ==# 'simple_outgoing_calls')
    var direction = entry.id ==# 'simple_incoming_calls' ? 'incoming' : 'outgoing'
    hint = Shortcut('<Cmd>JVideCalls ' .. direction .. '<CR>')
  endif
  if empty(hint) && entry.id !=# 'simple_terminal_send_line'
    hint = Shortcut('<Cmd>' .. command .. '<CR>')
  endif
  var saved = get(presentations, entry.id, {})
  # Remote-aware commands can change after connection, and buffer-local
  # mappings take effect immediately. Recompute those rows on demand.
  if empty(saved) || saved.hint !=# hint || saved.fields[3] !=# command
    var fields = [entry.id, entry.label, entry.title, command]
    var initials = [tolower(substitute(entry.command, '\C[^A-Z]', '', 'g'))]
    if entry.command =~# '^Simple'
      add(initials, initials[0][1 :])
    endif
    saved = {
      id: entry.id, command: tolower(command), fields: fields, initials: initials,
      provider: substitute(tolower(entry.command), '^simple', '', ''),
      hint: hint, search: tolower(join(fields + initials + [hint])),
      display: trim(printf('  %-28S  %-30S  %s', entry.label, command, hint), ' ', 2),
    }
    presentations[entry.id] = saved
  endif
  # Menu decoration and ranking must not mutate these shared rows.
  return saved
enddef

def Remember(action: string)
  filter(recent, (_, previous) => previous !=# action)
  insert(recent, action)
  if len(recent) > 5
    remove(recent, -1)
  endif
enddef

# Favorites are action IDs only. Never persist an Ex command, a file path
# or a provider snapshot. Ignore unknown IDs until the provider is available.
def Favorites(): list<string>
  var configured: any = get(g:, 'vimrc_action_favorites', [])
  var result: list<string> = []
  if type(configured) == v:t_list
    var seen: dict<bool> = {}
    for item in configured
      if type(item) == v:t_string && item =~# '^[a-z][a-z0-9_]*$' && !has_key(seen, item)
        seen[item] = true
        add(result, item)
      endif
    endfor
  endif
  return result
enddef

def Order(menu: dict<any>)
  var ids = Favorites()
  if empty(ids) && empty(recent)
    menu.all = menu.catalog
    return
  endif
  var marks: dict<string> = {}
  for id in recent
    marks[id] = '*'
  endfor
  for id in ids
    marks[id] = '+'
  endfor
  var items: list<dict<any>> = []
  var top: dict<dict<any>> = {}
  for row in menu.catalog
    if has_key(marks, row.id)
      var marked = copy(row)
      marked.favorite = marks[row.id] ==# '+'
      marked.display = marks[row.id] .. strpart(row.display, 1)
      top[row.id] = marked
    else
      add(items, row)
    endif
  endfor
  var leading: list<dict<any>> = []
  for id in ids + recent
    if has_key(top, id)
      add(leading, remove(top, id))
    endif
  endfor
  menu.all = extend(leading, items)
enddef

def ExactScore(row: dict<any>, raw: string, query: string): number
  if row.id ==# query
    return 4
  elseif row.command ==# query
    return 3
  elseif row.hint ==# raw
    return 2
  elseif strlen(query) >= 2 && index(row.initials, query) >= 0
    return 1
  endif
  return 0
enddef

# Fuzzy matching stays within one field, never stitching together unrelated fragments.
def FuzzyMatches(candidates: list<dict<any>>, words: list<string>): list<dict<any>>
  var hits: list<dict<any>> = []
  for row in candidates
    var fuzzy = 0
    var score = 0
    for word in words
      if stridx(row.search, word) >= 0
        continue
      endif
      var scores = matchfuzzypos(row.fields, word)[2]
      if empty(scores)
        fuzzy = -1
        break
      endif
      fuzzy += 1
      score += max(scores)
    endfor
    if fuzzy >= 0
      add(hits, {row: row, fuzzy: fuzzy, score: score})
    endif
  endfor
  sort(hits, (a, b) => a.fuzzy == b.fuzzy ? b.score - a.score : a.fuzzy - b.fuzzy)
  return mapnew(hits, (_, hit) => hit.row)
enddef

# Five score buckets are enough for literal results. Append in menu order
# so ties retain favorites, recent actions and the original catalog order.
def Matches(candidates: list<dict<any>>, raw: string): list<dict<any>>
  var query = tolower(raw)
  var words = split(query)
  var groups: list<list<dict<any>>> = [[], [], [], [], []]
  for row in candidates
    var matched = true
    for word in words
      if stridx(row.search, word) < 0
        matched = false
        break
      endif
    endfor
    if matched
      add(groups[ExactScore(row, raw, query)], row)
    endif
  endfor
  var rows = flattennew(reverse(groups), 1)
  return empty(rows) ? FuzzyMatches(candidates, words) : rows
enddef

# The cached columns use minimum widths. A long label or command can
# still push a shortcut past the right edge even on a full-size menu.
def Row(row: dict<any>, width: number): string
  if width >= 72 && strwidth(row.display) <= width
    return row.display
  endif
  var label = strpart(row.display, 0, 2) .. row.fields[1]
  var command = row.fields[3]
  var hint = empty(row.hint) ? '' : '  ' .. row.hint
  var room = width - strwidth(command .. hint) - 2
  if room >= 10
    var size = min([30, room])
    var left = View.Pad(label, size) .. '  ' .. command
    return empty(hint) ? left : View.Pad(left, max([strwidth(left), min([62, width - strwidth(hint)])])) .. hint
  endif
  # In the smallest panes give the local shortcut priority over the command.
  var tail = strwidth(row.hint)
  if tail > 0 && width - tail >= 7
    return View.Pad(label, width - tail - 1) .. ' ' .. row.hint
  endif
  return Card.Clip(label, width)
enddef

def Hints(menu: dict<any>, at: number): list<string>
  var row = get(menu.rows, at - 1, {})
  if empty(row)
    menu.controls = [['^U', ' 清空']]
    return EMPTY_HINTS
  endif
  var label = get(row, 'favorite', false) ? ' 取消收藏' : ' 收藏'
  menu.controls = [['^U', ' 清空'], ['^F', label], ['Enter', ' 执行']]
  var pin = '^F' .. label
  if empty(menu.query)
    return ['输入搜索  ↑↓ 选择  ' .. pin .. '  Enter 执行  F1 帮助  Esc',
      '↑↓ 选择  ' .. pin .. '  Enter 执行  F1 帮助', pin .. '  Enter 执行  F1',
      pin .. '  Enter  F1', '^F  Enter  F1', 'Enter  F1', 'F1']
  endif
  return ['^U 清空  ' .. pin .. '  Enter 执行  F1 帮助  Esc',
    '^U 清空  ' .. pin .. '  Enter 执行  F1', '^U 清空  ' .. pin .. '  Enter  F1',
    '^U  ^F  Enter  F1', '^U 清空  F1', '^U  F1', 'F1']
enddef

def Render(id: number, menu: dict<any>, current: number = 1, keep: string = '')
  menu.pressed = ''
  if View.ShowGuide(menu, id, current)
    return
  endif
  var raw = trim(menu.query)
  # A leading @ narrows the command prefix before fuzzy scoring. An
  # unmatched prefix must not fall back to actions from other plugins.
  var candidates = menu.all
  var favorites = raw[0] ==# '+'
  if favorites
    candidates = filter(copy(candidates), (_, row) => get(row, 'favorite', false))
    raw = trim(strpart(raw, 1))
  endif
  if raw =~# '^@'
    var token = matchstr(raw, '^@\S*')
    var prefix = substitute(tolower(strpart(token, 1)), '^simple', '', '')
    candidates = filter(copy(candidates), (_, row) => stridx(row.provider, prefix) == 0)
    raw = trim(strpart(raw, strlen(token)))
  endif
  var rows = empty(raw) ? candidates : Matches(candidates, raw)
  menu.rows = rows
  menu.step = 0
  var width = max([1, min([75, &columns - 5])])
  menu.width = width
  menu.name = width < 22 ? '动作' : '动作面板'
  menu.hints = empty(menu.query) ? HINTS : QUERY_HINTS
  menu.prompt = empty(menu.query) && !has_key(menu, 'caret') ? '' : '> '
  var missing = width < 26 ? '无匹配  ^U 清空'
    : favorites ? '无匹配收藏，按 Ctrl-U 查看全部' : '无匹配动作，按 Ctrl-U 清空搜索'
  var height = max([1, min([16, &lines - 5])])
  var lines = mapnew(rows, (_, row) => Row(row, width))
  View.MenuColors(id, empty(lines) ? [['WarningMsg', '.*']] : ROW_COLORS)
  var pos = empty(keep) ? -1 : indexof(rows, (_, row) => row.id ==# keep)
  var target = pos >= 0 ? pos + 1 : max([1, min([len(rows), current])])
  View.MenuList(menu, id, empty(lines) ? [Card.Clip(missing, width)] : lines, target, height)
enddef

def HandleKey(menu: dict<any>, id: number, event: string): bool
  if View.GuideKey(menu, id, event, GUIDE)
    return true
  endif
  var key = View.MenuKey(menu, id, event)
  if empty(key)
    return true
  elseif key ==# "\<Esc>" || key ==# "\<C-C>"
    ClosePalette()
  elseif key ==# "\<C-F>"
    var current = line('.', id)
    var row = get(menu.rows, current - 1, {})
    if !empty(row)
      var ids = Favorites()
      var previous = index(ids, row.id)
      if previous >= 0
        remove(ids, previous)
      else
        insert(ids, row.id)
      endif
      if exists('g:vimrc_action_favorites') && islocked('g:vimrc_action_favorites')
        g:VimrcWarn('收藏配置已锁定')
        return true
      endif
      g:vimrc_action_favorites = ids
      Order(menu)
      Render(id, menu, current, row.id)
    endif
  elseif key ==# "\<CR>" || key ==# "\<kEnter>"
    var selected = line('.', id) - 1
    if selected >= 0 && selected < len(menu.rows)
      var action = menu.rows[selected].id
      ClosePalette()
      if menu.source !=# Source()
        g:VimrcWarn('源窗口或内容已变化，请重新打开动作面板')
        return true
      endif
      try
        if g:VimrcWorkbenchAction(action)
          Remember(action)
          View.RememberQuery(menu)
        endif
      catch
        g:VimrcWarn(substitute(v:exception, '^\[vimrc\] ', '', ''))
      endtry
    endif
  elseif View.RecallQuery(menu, key)
    # Favorite changes can reorder the draft's matches during recall.
    if !has_key(menu.draft, 'action')
      menu.draft.action = get(get(menu.rows, line('.', id) - 1, {}), 'id', '')
    endif
    Render(id, menu, 1, menu.history_index == 0 ? menu.draft.action : '')
  elseif View.EditQuery(menu, key)
    Render(id, menu)
  endif
  return true
enddef

def g:VimrcOpenActions(query: string)
  if !has('popupwin')
    g:VimrcWarn('当前 Vim 不支持弹窗，请使用 :VimrcAction 和 Tab 补全')
    return
  endif
  ClosePalette()
  # The native launcher can open this menu. Do not offer it inside itself.
  var actions = filter(g:VimrcWorkbenchActions(), (_, entry) => entry.id !=# 'simple_actions')
  if empty(actions)
    g:VimrcWarn('当前没有可用的工作台动作')
    return
  endif
  RefreshKeys()
  # Display widths determine padding as well as shortcut length. They can
  # change without any new mappings (for example via setcellwidths()).
  var widths = [&ambiwidth, exists('*getcellwidths') ? getcellwidths() : []]
  if widths != display_widths
    presentations = {}
    display_widths = widths
  endif
  var catalog: list<dict<any>> = []
  for entry in actions
    add(catalog, Presentation(entry))
  endfor
  var menu = {
    catalog: catalog, query_history: query_history,
    all: [], source: Source(), rows: [],
    query: substitute(strcharpart(query, 0, 80), '[[:cntrl:]]', ' ', 'g'),
  }
  Order(menu)
  var id = popup_menu([''], {
    filter: function(HandleKey, [menu]), mapping: false, drag: false, wrap: false,
  })
  setwinvar(id, 'vimrc_actions', true)
  View.SetupMenu(id, menu, function(Render, [id, menu]))
  if has_key(menu, 'caret') && get(g:, 'jvide_terminal_mouse', true)
    menu.Hints = Hints
    menu.title_keys = TITLE_KEYS
    menu.Activate = HandleKey
  endif
  Render(id, menu)
enddef

# A pending popup must not retain a filter from the old script after reload.
ClosePalette()
command! -nargs=* VimrcActions call g:VimrcOpenActions(<q-args>)
