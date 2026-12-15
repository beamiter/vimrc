vim9script

if !exists('g:vimrc_quickfix_height')
  g:vimrc_quickfix_height = 10
endif

# ============================================================================
# Quickfix / location list
# ============================================================================
def ToggleList(location: bool, focus: bool)
  var info = location ? getloclist(0, {winid: 0, size: 0}) : getqflist({winid: 0, size: 0})
  if info.winid > 0
    execute location ? 'lclose' : 'cclose'
  elseif info.size == 0
    g:VimrcWarn(location ? 'location list 为空' : 'quickfix list 为空')
  else
    var origin = win_getid()
    var configured = get(g:, 'vimrc_quickfix_height', 10)
    var limit = type(configured) == v:t_number && configured > 0 ? configured : 1
    var height = min([info.size, limit, max([1, &lines - 4])])
    execute 'botright ' .. (location ? 'lopen ' : 'copen ') .. height
    if !focus
      win_gotoid(origin)
    endif
  endif
enddef

# Vim owns the stacks. Read only their metadata, so opening a picker is
# independent of the total size of the searches, builds and diagnostics.
def ListInfo(location: bool, what: dict<any>, window: number = 0): dict<any>
  return location ? getloclist(window, what) : getqflist(what)
enddef

def g:VimrcResultsChanged()
  if exists('#User#SimpleResultsChanged')
    try
      silent doautocmd <nomodeline> User SimpleResultsChanged
    catch
      # A display hook cannot roll back the list or block search completion.
      g:VimrcWarn('结果列表已更新，刷新界面时出错 ' .. v:exception)
    endtry
  endif
enddef

def ShowResults(location: bool, window: number = 0)
  try
    if ListInfo(location, {winid: 0}, window).winid == 0
      if location && window > 0 && window != win_getid()
        win_execute(window, 'LLToggle')
      else
        ToggleList(location, false)
      endif
    endif
  catch /^Vim\%((\a\+)\)\=:E36:/
    g:VimrcWarn('列表已更新，窗口空间不足，请稍后打开')
  finally
    g:VimrcResultsChanged()
  endtry
enddef

# A location list belongs to a file window. Never attach one to a quickfix
# buffer or silently choose a random split when the alternate window is gone.
def Owner(): number
  var window = win_getid()
  if win_gettype() ==# 'loclist'
    window = get(getloclist(0, {filewinid: 0}), 'filewinid', 0)
  elseif win_gettype() ==# 'quickfix'
    window = winnr('#') > 0 ? win_getid(winnr('#')) : 0
  endif
  return window > 0 && win_gettype(window) ==# '' ? window : 0
enddef

const FIELDS = {id: 0, changedtick: 0, nr: 0, items: 0, idx: 0, title: 0, context: 0}

# Keep only a small pointer to the source, never a copy of its history or
# arbitrary provider context. Full rows (including user_data) travel intact.
def Publish(location: bool, source: dict<any>, rows: list<dict<any>>, idx: number,
    label: string, kind: string): bool
  var target = kind ==# 'transfer' ? !location : location
  var owner = location || target ? Owner() : 0
  if (location || target) && !owner
    g:VimrcWarn('请从所属文件窗口执行此操作')
    return false
  endif
  if empty(rows)
    g:VimrcWarn('没有符合条件的结果，原列表未变')
    return false
  endif
  var context: dict<any> = {vimrc: kind, source_id: source.id,
    source_tick: source.changedtick, source_location: location, source_window: location ? owner : 0}
  var metadata = source.context
  if type(metadata) == v:t_dict && type(get(metadata, 'simplemulti', 0)) == v:t_bool && metadata.simplemulti
    for key in ['simplemulti', 'bufnr', 'changedtick', 'winid']
      if has_key(metadata, key)
        context[key] = metadata[key]
      endif
    endfor
  endif
  # Vim copies the result fields but shares nested user_data by reference.
  # Mutations by a consumer must not silently edit earlier history.
  # Clone all payloads together so a shared dictionary is copied only once.
  var tagged = filter(copy(rows), (_, row) => has_key(row, 'user_data'))
  var payloads = deepcopy(mapnew(tagged, (_, row) => row.user_data))
  for i in range(len(tagged))
    tagged[i].user_data = payloads[i]
  endfor
  var next = {nr: '$', items: rows, idx: max([1, idx]), context: context,
    title: label .. ' · ' .. strcharpart(source.title, 0, 160)}
  return g:VimrcPublishResults(target, next, owner)
enddef

# Use the same history and redraw rules for explicitly imported task output.
def g:VimrcPublishResults(target: bool, spec: dict<any>, owner: number = 0): bool
  if empty(get(spec, 'items', []))
    return false
  endif
  var next = extend(copy(spec), {nr: '$'})
  if (target ? setloclist(owner, [], ' ', next) : setqflist([], ' ', next)) != 0
    g:VimrcWarn('无法创建结果列表')
    return false
  endif
  ShowResults(target, owner)
  return true
enddef

# Re-resolve the history number every time. Numbers are reused when the
# bounded Vim list stack rolls over. A replaced source must not be reopened.
def Parent(location: bool): dict<any>
  var current = ListInfo(location, {id: 0, context: 0})
  var ctx = get(current, 'context', 0)
  if type(ctx) != v:t_dict || type(get(ctx, 'vimrc', 0)) != v:t_string
      || index(['refine', 'transfer', 'delta'], ctx.vimrc) < 0
      || type(get(ctx, 'source_location', 0)) != v:t_bool
    return {}
  endif
  for key in ['source_id', 'source_tick', 'source_window']
    if type(get(ctx, key, '')) != v:t_number
      return {}
    endif
  endfor
  var window = ctx.source_window
  if ctx.source_id <= 0 || (ctx.source_location == location && ctx.source_id == current.id)
      || (ctx.source_location && (window <= 0 || !win_id2win(window)))
    return {}
  endif
  var info = ListInfo(ctx.source_location, {id: ctx.source_id, nr: 0, changedtick: 0}, window)
  if get(info, 'id', 0) != ctx.source_id || info.changedtick != ctx.source_tick || info.nr <= 0
    return {}
  endif
  return {location: ctx.source_location, window: window, nr: info.nr}
enddef

def g:VimrcHasResultSource(location: bool): bool
  return !empty(Parent(location))
enddef

def Back(location: bool): bool
  var parent = Parent(location)
  if empty(parent)
    g:VimrcWarn('来源列表不存在、已更新或所属窗口已关闭')
    return false
  endif
  if parent.location
    win_execute(parent.window, 'silent :' .. parent.nr .. 'lhistory')
  else
    execute 'silent :' .. parent.nr .. 'chistory'
  endif
  ShowResults(parent.location, parent.window)
  return true
enddef

def Transfer(location: bool, current_file: bool): bool
  var source = ListInfo(location, FIELDS)
  if empty(get(source, 'items', []))
    g:VimrcWarn('当前结果列表为空')
    return false
  endif
  var label = location ? '位置列表 → Quickfix' : 'Quickfix → 位置列表'
  if !current_file
    return Publish(location, source, source.items, source.idx, label, 'transfer')
  endif
  var buffer = winbufnr(Owner())
  var rows: list<dict<any>> = []
  var selected = 1
  var i = 0
  for row in source.items
    i += 1
    if row.valid && row.bufnr == buffer
      add(rows, row)
      if source.idx == i
        selected = len(rows)
      endif
    endif
  endfor
  return Publish(location, source, rows, selected, label .. '（当前文件）', 'transfer')
enddef

# Compare locations and messages as a multiset. A repeated diagnostic can
# disappear once while the other copies stay. Provider payloads often carry
# volatile request IDs and are deliberately excluded from the comparison.
def ResultKey(row: dict<any>): string
  return string([row.bufnr, row.lnum, row.col, row.end_lnum, row.end_col,
    row.vcol, row.pattern, row.type, row.nr, row.module, row.text])
enddef

def Difference(location: bool, removed: bool, number: string): bool
  # Reject invalid comparisons before materializing either set of rows.
  var current = get(ListInfo(location, {nr: 0}), 'nr', 0)
  var nr = empty(number) ? current - 1 : str2nr(number)
  if (!empty(number) && number !~# '\m^[0-9]\+$') || nr <= 0 || nr == current || current <= 0
    g:VimrcWarn('请选择另一条历史记录作为比较基准')
    return false
  endif
  if nr > get(ListInfo(location, {nr: '$'}), 'nr', 0)
    g:VimrcWarn('找不到指定的历史记录')
    return false
  endif
  var source = ListInfo(location, FIELDS)
  var baseline = ListInfo(location, extend(copy(FIELDS), {nr: nr}))
  var counts: dict<number> = {}
  for row in (removed ? source : baseline).items
    if row.valid
      var key = ResultKey(row)
      counts[key] = get(counts, key, 0) + 1
    endif
  endfor
  var from = removed ? baseline : source
  var rows: list<dict<any>> = []
  var selected = 1
  var i = 0
  for row in from.items
    i += 1
    if !row.valid
      continue
    endif
    var key = ResultKey(row)
    if get(counts, key, 0) > 0
      counts[key] -= 1
      continue
    endif
    add(rows, row)
    if i == from.idx
      selected = len(rows)
    endif
  endfor
  var label = printf('#%d → #%d %s', nr, current, removed ? '已消失' : '新增')
  return Publish(location, from, rows, selected, label, 'delta')
enddef

def g:VimrcResultAction(location: bool, action: string, bang: bool = false, number: string = ''): bool
  if action ==# 'source'
    return Back(location)
  elseif action ==# 'transfer'
    return Transfer(location, bang)
  elseif action ==# 'delta'
    return Difference(location, bang, number)
  endif
  return false
enddef

def ChooseList(row: dict<any>, _mode: string)
  if row.location && row.window != win_getid()
    g:VimrcWarn('位置列表所属窗口已变化，请重新选择')
    return
  endif
  # The stack can roll over while Finder is open, and Resume can replay
  # old items. Resolve the actual number by ID, never by title or position.
  var info = ListInfo(row.location, {id: row.list_id, nr: 0, changedtick: 0})
  if get(info, 'id', 0) != row.list_id || info.changedtick != row.tick || info.nr <= 0
    g:VimrcWarn('结果列表已更新或移除，请重新选择')
    return
  endif
  execute 'silent :' .. info.nr .. (row.location ? 'lhistory' : 'chistory')
  ShowResults(row.location)
enddef

def ListHistory(location: bool)
  var count = get(ListInfo(location, {nr: '$'}), 'nr', 0)
  if count == 0
    g:VimrcWarn('暂无结果列表')
    return
  endif
  var rows: list<dict<any>> = []
  var current = ListInfo(location, {id: 0}).id
  for nr in reverse(range(1, count))
    var info = ListInfo(location, {nr: nr, id: 0, changedtick: 0, title: 0, size: 0, idx: 0})
    var title = strtrans(strcharpart(info.title, 0, 240))
    var label = printf('%s #%d  [%d/%d]  %s', current == info.id ? '*' : ' ',
      nr, info.idx, info.size, empty(title) ? '(无标题)' : title)
    add(rows, {display: label, location: location, window: win_getid(),
      list_id: info.id, tick: info.changedtick})
  endfor
  var heading = location ? '位置列表历史' : 'Quickfix 历史'
  if exists(':SimpleFinderFiles') == 2 || exists('*simplefinder#Pick')
    simplefinder#Pick({title: heading, items: rows, Accept: ChooseList,
      hint: 'Enter 切换列表  Esc 取消'})
    return
  endif
  var choice = inputlist([heading] + mapnew(rows, (i, row) => (i + 1) .. '. ' .. row.display))
  if choice >= 1 && choice <= len(rows)
    ChooseList(rows[choice - 1], '')
  endif
enddef

# Change the current view, keeping the original list and any newer history.
# A prompt can run timers, so snapshot the identity before reading input and
# collect entries only after confirming the user is still on the same list.
def g:VimrcRefineResults(location: bool, files: bool, pattern: string = '', invert: bool = false): bool
  var origin = win_getid()
  var what = {id: 0, size: 0, changedtick: 0}
  var before = ListInfo(location, what)
  if get(before, 'size', 0) == 0
    g:VimrcWarn('当前结果列表为空')
    return false
  endif
  var query = pattern
  if !files && empty(query)
    query = input(invert ? '排除匹配项（Vim 正则） ' : '保留匹配项（Vim 正则） ')
    if empty(query)
      return false
    endif
    if win_getid() != origin || before !=# ListInfo(location, what)
      g:VimrcWarn('输入期间窗口或列表已变化，请重新筛选')
      return false
    endif
  endif

  var source = ListInfo(location, FIELDS)
  var kept: list<dict<any>> = []
  var paths: dict<bool> = {}
  var selected = 1
  var i = 0
  try
    for row in source.items
      i += 1
      var buf = row.bufnr
      if files
        if !row.valid || buf == 0 || has_key(paths, buf)
          continue
        endif
        paths[buf] = true
      else
        # A path is shared across potentially thousands of hits. Test it
        # once. Never read a file, open a buffer or run the query as Ex.
        if !has_key(paths, buf)
          paths[buf] = buf > 0 && bufname(buf) =~ query
        endif
        if (paths[buf] || row.text =~ query || (!empty(row.module) && row.module =~ query)) == invert
          continue
        endif
      endif
      add(kept, row)
      if i == source.idx
        selected = len(kept)
      endif
    endfor
  catch /^Vim/
    g:VimrcWarn('筛选失败，原列表未变 ' .. v:exception)
    return false
  endtry
  if empty(kept)
    g:VimrcWarn('筛选后无结果，原列表未变')
    return false
  endif
  var label = files ? '每文件一项' : (invert ? '排除 ' : '匹配 ') .. strtrans(strcharpart(query, 0, 80))
  return Publish(location, source, kept, selected, label, 'refine')
enddef

command! -bang QFToLL call Transfer(false, <bang>0 ? true : false)
command! -bang LLToQF call Transfer(true, <bang>0 ? true : false)
command! -bang -nargs=? QFNew call Difference(false, <bang>0 ? true : false, <q-args>)
command! -bang -nargs=? LLNew call Difference(true, <bang>0 ? true : false, <q-args>)
command! QFSource call Back(false)
command! LLSource call Back(true)
command! -bang -nargs=* QFFilter call g:VimrcRefineResults(false, false, <q-args>, <bang>0 ? true : false)
command! -bang -nargs=* LLFilter call g:VimrcRefineResults(true, false, <q-args>, <bang>0 ? true : false)
command! QFFiles call g:VimrcRefineResults(false, true)
command! LLFiles call g:VimrcRefineResults(true, true)

command! QFHistory call ListHistory(false)
command! LLHistory call ListHistory(true)
command! -bang QFToggle call ToggleList(false, <bang>0 ? true : false)
command! -bang LLToggle call ToggleList(true, <bang>0 ? true : false)
