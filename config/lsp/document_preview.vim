vim9script

# Only this script owns a proposed edit. Both diff buffers are disposable
# snapshots, and no content read back from them is ever applied to a file.
const TITLES = {format: '格式化', range: '选区格式化', imports: '整理导入', fix: '快速修复'}
var panel: dict<any> = {}

def g:VimrcDocumentActive(): bool
  return !empty(panel) || g:VimrcMergeActive()
enddef

def g:VimrcCanDocumentPreview(kind: string): bool
  return !g:VimrcDocumentActive() && has('popupwin') && g:VimrcEditablePreview()
    && !g:VimrcReplaceActive() && !g:VimrcRenameActive()
    && (kind ==# 'fix' ? !empty(g:VimrcFixTool()) : g:VimrcCanFormatPreview(kind))
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), b:changedtick, expand('%:p'), &filetype,
    &tabstop, &expandtab, &fileformat, &fileencoding, &bomb, &endofline, &fixendofline]
enddef

def Check(state: dict<any>)
  if Source() !=# state.source || !g:VimrcEditablePreview() || g:VimrcProjectRoot('', true) !=# state.root
    throw '文件、窗口或编辑选项已变化，请重新预览'
  endif
  # A language server may replace its diagnostics without changing text.
  # Revalidate after the tool reply, before drawing and again on accept.
  if !empty(get(state, 'diagnostic', {})) && (!exists('*simplecc#DiagnosticCurrent')
      || !call('simplecc#DiagnosticCurrent', [state.diagnostic, bufnr()]))
    throw '诊断已变化，请重新选择问题'
  endif
enddef

def StopTimer()
  if panel.timer >= 0
    timer_stop(panel.timer)
    panel.timer = -1
  endif
enddef

def Dismiss(state: dict<any>)
  var id = state.id
  state.id = 0
  if get(state, 'preview', 0) > 0
    popup_close(state.preview)
    state.preview = 0
  endif
  if id > 0
    g:VimrcDismissPreview(id)
  endif
enddef

def g:VimrcCancelDocument()
  if empty(panel)
    return
  endif
  StopTimer()
  var state = panel
  panel = {}
  if state.kind ==# 'fix'
    g:VimrcStopFixRequest()
  endif
  Dismiss(state)
  if state.pair > 0
    if get(b:, 'vimrc_diff_pair', 0) == state.pair
      g:VimrcCloseDiskDiff()
    else
      for snap in state.snaps
        if getbufvar(snap.buf, 'vimrc_diff_pair', 0) == state.pair
          execute 'silent keepalt bwipeout ' .. snap.buf
        endif
      endfor
    endif
  endif
enddef

def Close(id: number, _: any)
  if get(panel, 'id', 0) == id
    panel.id = 0
    g:VimrcCancelDocument()
  endif
enddef

def Leave()
  if get(panel, 'id', 0) > 0
    g:VimrcCancelDocument()
  endif
enddef

def Forget(buf: number)
  if get(panel, 'pair', 0) > 0 && indexof(panel.snaps, (_, snap) => snap.buf == buf) >= 0
    # Manually closing either side invalidates approval on the surviving side.
    panel = {}
  endif
enddef

def ValidDiff(): bool
  if get(panel, 'pair', 0) == 0 || get(b:, 'vimrc_diff_pair', 0) != panel.pair
      || indexof(panel.snaps, (_, s) => s.win == win_getid() && s.buf == bufnr()) < 0
    return false
  endif
  for snap in panel.snaps
    if win_id2win(snap.win) == 0 || winbufnr(snap.win) != snap.buf
        || getbufvar(snap.buf, 'changedtick') != snap.tick
        || !getbufvar(snap.buf, '&readonly') || getbufvar(snap.buf, '&modifiable')
        || !getwinvar(snap.win, '&diff') || getbufvar(snap.buf, '&buftype') !=# 'nofile'
      return false
    endif
  endfor
  return true
enddef

def Status()
  var action = panel.kind ==# 'restore' ? '恢复' : '应用'
  var picking = has_key(panel.pick, 'blocks')
  var total = picking ? count(panel.pick.selected, true) : 0
  for snap in panel.snaps
    var width = winwidth(snap.win)
    var hint = panel.pickable ? ' x 选块' : ''
    var status = (width < 36 ? ' %{b:vimrc_diff_side}%=' : ' %{b:vimrc_diff_label} %<%{b:vimrc_diff_name}%=')
      .. (width < 28 && panel.pickable ? ' x选 a' .. action .. ' q' : hint .. '  a ' .. action .. '  q ')
    if panel.kind ==# 'merge'
      var left = panel.files[0].remaining
      status = '%#WarningMsg#' .. (width >= 36 ? ' %{b:vimrc_diff_side}%=' : '')
        .. (left > 0 ? printf(' 未决 %d', left) : '')
        .. (width >= 28 ? ' Enter 合并 Esc 退 ' : ' Enter 合并 q')
    elseif panel.armed
      var amount = picking ? ' ' .. total .. ' 块' : ''
      status = width < 28 ? '%#WarningMsg# Enter 确认 Esc 退'
        : width < 36 ? '%#WarningMsg# Enter 确认' .. amount .. '  Esc 返回 '
        : '%#WarningMsg# Enter ' .. action .. amount .. '，不写盘  Esc 返回 '
    elseif has_key(panel.pick, 'error')
      status = '%#WarningMsg# 无法拆分  q 关闭 '
    elseif picking
      status = printf(width < 28 ? ' %d/%d%%= [h ]h x选 a'
        : width < 36 ? ' 已选 %d/%d%%= [h ]h x选 a预览 ' : ' 已选 %d/%d%%= [h ]h  x 勾选  a 预览 ',
        total, len(panel.pick.blocks))
      if width >= 45
        status = ' %{b:vimrc_diff_label} %<' .. status
      endif
    endif
    setbufvar(snap.buf, 'vimrc_diff_status', status)
    setwinvar(snap.win, '&statusline', status)
  endfor
  redrawstatus
enddef

def Pick(key: string, span: list<number> = [])
  if !ValidDiff()
    g:VimrcWarn('差异窗口已变化，请关闭并重新预览')
  elseif panel.armed
    g:VimrcInfo('先按 Esc 返回选择')
  elseif panel.pickable
    try
      g:VimrcPickHunk(panel.pick, panel.files[0], panel.snaps, key, span)
    catch
      panel.pick.error = v:exception
      g:VimrcWarn(v:exception)
    endtry
    Status()
  endif
enddef

def PickVisual()
  var rows = [line('v'), line('.')]
  execute "normal! \<Esc>"
  Pick('visual', [min(rows), max(rows)])
enddef

def Confirm(armed: bool)
  if !ValidDiff()
    g:VimrcWarn('差异窗口已变化，请关闭并重新预览')
    return
  endif
  if armed != panel.armed
    if has_key(panel.pick, 'error')
      g:VimrcWarn('无法按块确认，请关闭后重新预览')
      return
    endif
    if has_key(panel.pick, 'blocks')
      try
        panel.proposal = g:VimrcPreviewHunks(panel.pick, panel.files[0], panel.snaps, armed)
        g:VimrcHunkHighlights(panel.snaps, armed ? panel.proposal[0] : panel.files[0])
      catch
        g:VimrcWarn(v:exception)
        return
      endtry
    endif
    panel.armed = armed
  endif
  Status()
enddef

def Accept()
  if !get(panel, 'armed', false)
    return
  endif
  if !ValidDiff()
    g:VimrcWarn('差异窗口已变化，请关闭并重新预览')
    return
  endif
  var state = panel
  g:VimrcCancelDocument()
  try
    var files = has_key(state.pick, 'blocks') ? state.proposal : state.files
    if state.kind ==# 'restore' || state.kind ==# 'merge'
      state.Apply(files)
      return
    endif
    Check(state)
    var kind = state.kind ==# 'range' ? 'format' : state.kind
    var count = g:VimrcApplyDocument(state.root, files, kind)
    g:VimrcBatchApplied(count)
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Back(escape: bool)
  if !ValidDiff()
    g:VimrcCloseDiskDiff()
  elseif escape && panel.armed && panel.kind !=# 'merge'
    Confirm(false)
  elseif panel.kind ==# 'fix' && empty(panel.diagnostic)
    panel.pair = 0
    panel.files = []
    panel.armed = false
    g:VimrcCloseDiskDiff()
    try
      Check(panel)
      OpenMenu()
      Menu()
    catch
      var reason = v:exception
      g:VimrcCancelDocument()
      g:VimrcWarn(reason)
    endtry
  else
    g:VimrcCancelDocument()
  endif
enddef

def Bind()
  autocmd BufWipeout <buffer> ++once call Forget(str2nr(expand('<abuf>')))
  nnoremap <buffer> <silent> <nowait> a <Cmd>call <SID>Confirm(v:true)<CR>
  nnoremap <buffer> <silent> <nowait> <CR> <Cmd>call <SID>Accept()<CR>
  nnoremap <buffer> <silent> <nowait> q <Cmd>call <SID>Back(v:false)<CR>
  nnoremap <buffer> <silent> <nowait> <Esc> <Cmd>call <SID>Back(v:true)<CR>
  if panel.pickable
    nnoremap <buffer> <silent> <nowait> x <Cmd>call <SID>Pick('x')<CR>
    xnoremap <buffer> <silent> <nowait> x <Cmd>call <SID>PickVisual()<CR>
    nnoremap <buffer> <silent> <nowait> X <Cmd>call <SID>Pick('X')<CR>
    nnoremap <buffer> <silent> <nowait> [h <Cmd>call <SID>Pick('[h')<CR>
    nnoremap <buffer> <silent> <nowait> ]h <Cmd>call <SID>Pick(']h')<CR>
  endif
enddef

def Attach()
  panel.pair = b:vimrc_diff_pair
  panel.snaps = []
  # An import operation or one suggested fix may require several disjoint
  # changes to remain valid. Keep those provider-selected edits together.
  panel.pickable = index(['restore', 'format', 'range'], panel.kind) >= 0
  panel.pick = {}
  for win in [panel.pair, win_getid()]
    var buf = winbufnr(win)
    add(panel.snaps, {buf: buf, win: win, tick: getbufvar(buf, 'changedtick')})
    win_execute(win, 'call ' .. expand('<SID>') .. 'Bind()')
  endfor
  g:VimrcHunkHighlights(panel.snaps, panel.files[0])
  Confirm(panel.armed)
enddef

def g:VimrcEnableMerge(files: list<dict<any>>, Apply: func)
  if !empty(panel) || !exists('b:vimrc_diff_pair')
    throw '已有其他预览，请先关闭'
  endif
  panel = {kind: 'merge', id: 0, pair: 0, timer: -1, armed: true, files: files, Apply: Apply}
  Attach()
enddef

def g:VimrcMergeDiffActive(): bool
  return get(panel, 'kind', '') ==# 'merge'
enddef

def g:VimrcCancelMergeDiff()
  if g:VimrcMergeDiffActive()
    g:VimrcCancelDocument()
  endif
enddef

def g:VimrcEnableRestore(files: list<dict<any>>, Apply: func, timeline: bool = true, span: list<number> = [])
  if empty(panel) && len(files) == 1 && exists('b:vimrc_diff_pair')
    panel = {kind: 'restore', id: 0, pair: 0, timer: -1, armed: false,
      files: files, Apply: Apply, timeline: timeline}
    Attach()
    if !empty(span)
      Pick('source', span)
    endif
  endif
enddef

def g:VimrcCancelRestore()
  if get(panel, 'timeline', false)
    g:VimrcCancelDocument()
  endif
enddef

def Show(timer: number)
  if get(panel, 'timer', -1) != timer
    return
  endif
  panel.timer = -1
  try
    Check(panel)
    if mode() !=# 'n' && mode(1) !=# 'ce'
      throw '请回到普通模式重新预览'
    endif
    Dismiss(panel)
    var file = panel.files[0]
    var name = fnamemodify(file.path, ':t')
    var label = printf('%d 处', file.count)
    if !g:VimrcShowDiff({text: file.before, side: '原文', label: label, name: name},
        {text: file.after, side: panel.title, label: label, name: name})
      panel = {}
      return
    endif
    Attach()
  catch
    var reason = v:exception
    g:VimrcCancelDocument()
    g:VimrcWarn(reason)
  endtry
enddef

def Plan(edits: list<any>)
  Check(panel)
  panel.files = g:VimrcDocumentPlan(panel.root, panel.source[1], panel.source[2], edits)
  if empty(panel.files)
    var title = panel.title
    g:VimrcCancelDocument()
    g:VimrcInfo(title .. '没有产生修改')
    return
  endif
  panel.stage = 'opening'
  # Leave the provider callback / popup filter before creating the diff tab.
  panel.timer = timer_start(0, Show)
enddef

def OpenMenu()
  Dismiss(panel)
  extend(panel, g:VimrcSourceWindows('vimrc_document', len(panel.items), 5,
    ' j/k 移动  x 勾选  f 同一规则  A 全选/清空  Enter 预览  Esc 取消 ', Key, Close))
  panel.stage = 'menu'
  matchadd('MoreMsg', '^\[x\]', 10, -1, {window: panel.id})
enddef

def Focus()
  var item = panel.items[panel.row - 1]
  var top = max([1, min([panel.row - panel.list_height / 2, len(panel.items) - panel.list_height + 1])])
  popup_setoptions(panel.id, {firstline: top})
  win_execute(panel.id, printf('call cursor(%d, 1)', panel.row))
  if panel.preview > 0
    var first = max([1, item.lnum - 2])
    var col = byteidxcomp(getline(item.lnum), item.col - 1) + 1
    clearmatches(panel.preview)
    g:VimrcSourceExcerpt(panel, '', getline(first, item.lnum + 2), first, item.lnum, col)
  endif
enddef

def Menu()
  var rows: list<string> = []
  var count = 0
  for item in panel.items
    if item.selected
      count += 1
    endif
    add(rows, printf('[%s] %d:%d  %s  %s', item.selected ? 'x' : ' ', item.lnum, item.col,
      item.code, item.title))
  endfor
  var hint = panel.preview > 0 ? 'Enter 预览' : 'x 勾选  f 同类  A 全选  Enter 预览'
  popup_setoptions(panel.id, {title: printf(' %s  已选 %d/%d  %s  %s ',
    panel.tool, count, len(rows), hint, strtrans(fnamemodify(panel.source[3], ':t')))})
  popup_settext(panel.id, rows)
  Focus()
enddef

def Choose()
  var selected = filter(copy(panel.items), (_, item) => item.selected)
  if empty(selected)
    selected = [panel.items[panel.row - 1]]
  endif
  var edits: list<any> = []
  var starts: dict<number> = {}
  for [i, item] in items(selected)
    for edit in item.edits
      # Proposals from different diagnostics have no shared insertion order.
      var key = printf('%d:%d', edit.line, edit.character)
      if get(starts, key, i) != i
        throw '建议位置冲突，请分开预览'
      endif
      starts[key] = i
      add(edits, edit)
    endfor
  endfor
  Plan(edits)
enddef

def Key(id: number, key: string): bool
  if key ==# "\<Esc>" || key ==# "\<C-C>" || key ==# 'q'
    popup_close(id)
    return true
  endif
  if get(panel, 'id', 0) != id || panel.stage !=# 'menu'
    return true
  endif
  if Source() !=# panel.source
    popup_close(id)
    g:VimrcWarn('源文件已变化，请重新检查')
    return true
  endif
  if index(["\<Down>", "\<C-N>", "\<Tab>", 'j', "\<Up>", "\<C-P>", "\<S-Tab>", 'k'], key) >= 0
    var down = index(["\<Down>", "\<C-N>", "\<Tab>", 'j'], key) >= 0
    popup_filter_menu(id, down ? "\<Down>" : "\<Up>")
    panel.row = line('.', id)
    Focus()
  elseif key ==# "\<Home>" || key ==# "\<End>"
    panel.row = key ==# "\<Home>" ? 1 : len(panel.items)
    Focus()
  elseif key ==# 'x' || key ==# ' '
    var item = panel.items[panel.row - 1]
    item.selected = !item.selected
    Menu()
  elseif key ==# 'A' || key ==# 'f'
    var code = panel.items[panel.row - 1].code
    var group = key ==# 'A' ? panel.items : filter(copy(panel.items), (_, item) => item.code ==# code)
    var select = indexof(group, (_, item) => !item.selected) >= 0
    for item in group
      item.selected = select
    endfor
    Menu()
  elseif key ==# "\<CR>" || key ==# "\<kEnter>"
    try
      Choose()
    catch
      g:VimrcWarn(v:exception)
    endtry
  endif
  return true
enddef

def Popup()
  var width = max([1, min([96, &columns - 6])])
  panel.id = popup_menu(['正在请求' .. panel.title .. '…  Esc 取消'], {
    minwidth: width, maxwidth: width, maxheight: 1, title: ' ' .. panel.title .. ' ',
    filter: Key, callback: Close, mapping: false, wrap: false, drag: false,
  })
  setwinvar(panel.id, 'vimrc_document', true)
enddef

# A focused diagnostic must never silently resolve to a neighbouring fix.
# Ruff/ShellCheck report Unicode scalar columns, SimpleCC reports bytes.
def MatchingFix(items: list<any>): dict<any>
  var issue = panel.diagnostic
  var code = toupper(issue.code)
  var name = tolower(issue.source)
  if panel.tool ==# 'shellcheck' && code =~# '^\d\+$'
    code = 'SC' .. code
  endif
  if name !=# panel.tool || empty(code)
    throw '诊断来源或规则不匹配，可用 :VimrcFixPreview 查看文件建议'
  endif
  var text = getline(issue.line)
  var exact = filter(copy(items), (_, fix) => fix.lnum == issue.line && fix.code ==# code
    && byteidxcomp(text, fix.col - 1) + 1 == issue.column)
  if len(exact) != 1
    throw '没有唯一对应的安全修复，可用 :VimrcFixPreview 查看文件建议'
  endif
  return exact[0]
enddef

def Receive(id: number, result: dict<any>)
  if get(panel, 'id', 0) != id || panel.stage !=# 'waiting'
    return
  endif
  StopTimer()
  try
    Check(panel)
    if has_key(result, 'error')
      throw panel.title .. '失败  ' .. result.error
    elseif panel.kind !=# 'fix'
      Plan(result.edits)
      return
    elseif !empty(panel.diagnostic)
      var issue = MatchingFix(result.items)
      panel.title ..= ' ' .. issue.code
      Plan(issue.edits)
      return
    elseif empty(result.items)
      var tool = panel.tool
      g:VimrcCancelDocument()
      g:VimrcInfo(tool .. ' 没有可预览的修复建议')
      return
    endif
    panel.items = result.items
    var nearest = line('$') + 1
    var offset = 0
    for [i, item] in items(panel.items)
      item.selected = false
      var distance = abs(item.lnum - panel.line)
      var delta = abs(item.col - panel.column)
      if distance < nearest || (distance == nearest && delta < offset)
        nearest = distance
        offset = delta
        panel.row = i + 1
      endif
    endfor
    OpenMenu()
    Menu()
  catch
    var reason = v:exception
    g:VimrcCancelDocument()
    g:VimrcWarn(reason)
  endtry
enddef

def Expire(timer: number)
  if get(panel, 'timer', -1) == timer
    var title = panel.title
    g:VimrcCancelDocument()
    g:VimrcWarn(title .. '请求超时，请稍后重试')
  endif
enddef

def g:VimrcDocumentPreview(kind: string, first: number = 0, last: number = 0,
    diagnostic: dict<any> = {}): bool
  if !g:VimrcCanDocumentPreview(kind)
    g:VimrcWarn(kind ==# 'fix' ? '请关闭已有预览，并确认 Python 有 Ruff 或 Shell 有 ShellCheck'
      : '请关闭已有预览，在 SimpleCC 已就绪的本地可编辑源码中操作')
    return false
  endif
  var path = expand('%:p')
  var root = g:VimrcProjectRoot('', true)
  if root ==# '/' || stridx(path, root .. '/') != 0 || resolve(path) !=# path
      || getftype(path) !=# 'file' || !filereadable(path) || filewritable(path) != 1
      || line('$') >= 100000 || line2byte(line('$') + 1) >= 5 * 1024 * 1024
    g:VimrcWarn('编辑预览仅支持项目内可读写的小型普通文件')
    return false
  endif
  g:VimrcClosePeek()
  panel = {source: Source(), root: root, line: line('.'), column: charidx(getline('.'), col('.') - 1, true) + 1,
    stage: 'waiting', kind: kind, diagnostic: deepcopy(diagnostic),
    title: TITLES[kind], tool: g:VimrcFixTool(), id: 0, pair: 0, timer: -1, armed: false}
  try
    Popup()
    var timeout = get(g:, 'vimrc_preview_timeout', 10000)
    panel.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 10000, Expire)
    var Callback = function(Receive, [panel.id])
    if kind ==# 'fix'
      g:VimrcFixRequest(Callback)
    else
      g:VimrcFormatRequest(kind, first, last, Callback)
    endif
    return !empty(panel)
  catch
    var reason = v:exception
    g:VimrcCancelDocument()
    g:VimrcWarn(reason)
    return false
  endtry
enddef

def g:VimrcFormatVisual()
  var lines = [line('v'), line('.')]
  execute "normal! \<Esc>"
  g:VimrcDocumentPreview('range', min(lines), max(lines))
enddef

command! -range VimrcFormatPreview call g:VimrcDocumentPreview(<range> == 0 ? 'format' : 'range', <line1>, <line2>)
command! VimrcImportsPreview call g:VimrcDocumentPreview('imports')
command! VimrcFixPreview call g:VimrcDocumentPreview('fix')
command! VimrcDocumentCancel call g:VimrcCancelDocument()

augroup vimrc_document_preview
  autocmd!
  autocmd VimResized,BufLeave,WinLeave * call Leave()
  autocmd User SimpleRemoteConnected,SimpleRemoteDisconnected,SimpleRemoteWorkspaceChanged call g:VimrcCancelDocument()
augroup END
