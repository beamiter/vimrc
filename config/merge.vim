vim9script

# Only choices and the source snapshot contribute to the proposal. The three
# display buffers are disposable, even when a user overrides 'modifiable'.
const NAMES = {ours: '我方', theirs: '对方', both: '我方＋对方', reverse: '对方＋我方',
  base: '共同基线', delete: '删除双方'}
const SIDES = {ours: 'o 我方', theirs: 't 对方', base: 'c 基线'}
const PAIRS = [['ours', 'theirs'], ['base', 'ours'], ['base', 'theirs']]
const KEYS = {o: 'ours', t: 'theirs', b: 'both', B: 'reverse', c: 'base', D: 'delete', x: ''}
const HELP = [
  'o 我方  t 对方  b 先我后对  B 先对后我  D 删除双方  x 重置',
  'd 轮换对比  c 取共同基线（需要 diff3 或 zdiff3 标记）',
  'e 手工编辑本块，普通模式 Enter 采纳，Esc 或 q 放弃',
  'O/T 仅为待定块选择我方/对方  u 撤销  Ctrl-R 重做',
  '[x ]x 上下块  p n 上下待定块  ? 返回  q 退出',
  'a 预览全部选择，Enter 写回编辑区，未决块保留标记',
  '合并不会写盘或暂存。o 和 t 始终对应标记中的第一、第二方。',
]
var panel: dict<any> = {}

def g:VimrcMergeActive(): bool
  return !empty(panel)
enddef

# Cache only results of explicit inspection or a verified edit. Statusline
# redraws never scan text, and ordinary typing invalidates the count.
def g:VimrcMergeStatusline(): string
  var entry = get(b:, 'vimrc_merge_progress', {})
  return get(entry, 'tick', -1) == b:changedtick && entry.remaining > 0
    ? '冲突 ' .. entry.remaining : ''
enddef

g:VimrcRegisterStatuslineSegment({fn: 'g:VimrcMergeStatusline', hl: 'SimpleLineDiagWarn'})

def Editable(): bool
  return g:VimrcEditablePreview() && empty(&key) && line('$') < 100000
enddef

def g:VimrcCanMerge(): bool
  return !g:VimrcDocumentActive() && !g:VimrcRenameActive() && !g:VimrcReplaceActive()
    && (Editable() || g:VimrcConflictSelected())
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), b:changedtick, expand('%:p'), &modified,
    &filetype, &tabstop, &fileformat, &fileencoding, &bomb, &endofline, &fixendofline]
enddef

def Wipe(pane: dict<any>)
  if !empty(pane) && bufexists(pane.buf) && getbufvar(pane.buf, '&buftype') ==# 'nofile'
      && getbufvar(pane.buf, 'vimrc_merge_role', '') ==# pane.role
    execute 'silent keepalt bwipeout ' .. pane.buf
  endif
enddef

def g:VimrcCloseMerge()
  if empty(panel)
    return
  endif
  g:VimrcCancelMergeDiff()
  var state = panel
  panel = {}
  if state.timer >= 0
    timer_stop(state.timer)
  endif
  var here = win_getid()
  var owned = state.panes + (empty(state.editor) ? [] : [state.editor])
  var focus = indexof(owned, (_, pane) => pane.win == here && pane.buf == bufnr()) >= 0
  for pane in reverse(owned)
    Wipe(pane)
  endfor
  if focus && win_id2tabwin(state.source[0])[0] > 0
    win_gotoid(state.source[0])
  endif
enddef

def Forget(buf: number)
  if empty(panel)
    return
  endif
  if get(panel.editor, 'buf', 0) == buf
    panel.editor = {}
  elseif panel.timer < 0 && indexof(panel.panes, (_, pane) => pane.buf == buf) >= 0
    # Vim forbids closing sibling windows inside BufWipeout.
    panel.timer = timer_start(0, (_) => g:VimrcCloseMerge())
  endif
enddef

def Check()
  if g:VimrcMergeDiffActive()
    throw '请在结果对比页按 Esc 返回后继续选择'
  endif
  if empty(panel) || panel.timer >= 0 || !empty(panel.editor)
      || indexof(panel.panes, (_, pane) => pane.win == win_getid() && pane.buf == bufnr()) < 0
    throw '请先结束手工编辑，或重新打开合并页'
  endif
  for pane in panel.panes
    if win_id2win(pane.win) <= 0 || winbufnr(pane.win) != pane.buf
        || getbufvar(pane.buf, 'changedtick') != pane.tick
        || getbufvar(pane.buf, '&modifiable') || !getbufvar(pane.buf, '&readonly')
        || getbufvar(pane.buf, '&buftype') !=# 'nofile'
        || getbufvar(pane.buf, 'vimrc_merge_role', '') !=# pane.role
      throw '合并窗口已变化，请关闭后重新打开'
    endif
  endfor
  if getbufvar(panel.file.buf, 'changedtick', -1) != panel.file.tick
    throw '源文件已变化，请关闭后重新打开'
  endif
enddef

def Pending(value: any): bool
  return type(value) == v:t_string && empty(value)
enddef

def Show(pane: dict<any>, lines: list<string>, label: string)
  var buf = pane.buf
  noautocmd setbufvar(buf, '&readonly', false)
  noautocmd setbufvar(buf, '&modifiable', true)
  try
    var rows = empty(lines) ? [''] : lines
    var old = getbufinfo(buf)[0].linecount
    if setbufline(buf, 1, rows) != 0 || (old > len(rows) && deletebufline(buf, len(rows) + 1, '$') != 0)
      throw '无法显示合并内容'
    endif
  finally
    noautocmd setbufvar(buf, '&modifiable', false)
    noautocmd setbufvar(buf, '&readonly', true)
  endtry
  pane.tick = getbufvar(buf, 'changedtick')
  setbufvar(buf, 'vimrc_merge_label', label)
  win_execute(pane.win, 'keepjumps normal! gg0zt')
enddef

def Draft(block: dict<any>, value: any, remaining: number): list<string>
  if panel.help
    return HELP
  endif
  var i = panel.index
  var title = type(value) == v:t_list ? '手工' : get(NAMES, value, '待定')
  var lines = [printf('合并  %d/%d  L%d–%d  %s  未决 %d  %s', i + 1, len(panel.blocks),
    block.first, block.last, title, remaining, panel.name)]
  add(lines, &columns >= 71 ? 'o 我方  t 对方  b 双方  B 反序  e 编辑  x 重置  d 对比  ? 帮助'
    : 'o 我方 t 对方 b 双方 e 编辑 ? 帮助')
  var before = max([i > 0 ? panel.blocks[i - 1].last : 0, block.first - 3])
  var after = min([i + 1 < len(panel.blocks) ? panel.blocks[i + 1].first - 1 : len(panel.file.before),
    block.last + 2])
  if before < block.first - 1
    extend(lines, panel.file.before[before : block.first - 2])
  endif
  panel.body = len(lines) + 1
  if Pending(value)
    if block.has_base
      add(lines, '── 共同基线（c 采纳）  ' .. block.base_label)
      extend(lines, empty(block.base) ? ['（基线为空）'] : block.base)
    else
      add(lines, '（尚未选择，保留原始冲突标记）')
    endif
  else
    var body = g:VimrcMergeChoice(block, value)
    extend(lines, empty(body) ? ['（此块已删除）'] : body)
  endif
  panel.end = len(lines)
  if after > block.last
    extend(lines, panel.file.before[block.last : after - 1])
  endif
  return lines
enddef

def Render()
  var block = panel.blocks[panel.index]
  var value = panel.choices[panel.index]
  var left = count(panel.choices, '')
  var pair = PAIRS[block.has_base ? panel.pair : 0]
  if panel.display !=# [panel.index, pair]
    for i in [0, 1]
      var side = pair[i]
      var label = SIDES[side] .. (empty(block[side]) ? '（空）' : '') .. '  ' .. block[side .. '_label']
      Show(panel.panes[i], block[side], label)
    endfor
    panel.display = [panel.index, pair]
    diffupdate
  endif
  var result = panel.panes[2]
  Show(result, Draft(block, value, left), '')
  if get(result, 'highlight', 0) > 0
    matchdelete(result.highlight, result.win)
    result.highlight = 0
  endif
  if !panel.help
    result.highlight = matchadd(Pending(value) ? 'Comment' : 'MoreMsg',
      printf('\%%>%dl\%%<%dl.*', panel.body - 1, panel.end + 1), 8, -1, {window: result.win})
  endif
  for pane in panel.panes
    setbufvar(pane.buf, 'vimrc_merge_index', panel.index + 1)
    setbufvar(pane.buf, 'vimrc_merge_done', len(panel.blocks) - left)
  endfor
  redrawstatus
enddef

def Snapshot(): dict<any>
  return {index: panel.index, choices: copy(panel.choices)}
enddef

def Choose(key: string, value: any)
  var prev = Snapshot()
  if key ==# 'O' || key ==# 'T'
    for i in range(len(panel.blocks))
      if Pending(panel.choices[i])
        panel.choices[i] = KEYS[tolower(key)]
      endif
    endfor
  else
    if !Pending(value)
      g:VimrcMergeChoice(panel.blocks[panel.index], value)
    endif
    panel.choices[panel.index] = value
  endif
  if prev.choices !=# panel.choices
    add(panel.undo, prev)
    if len(panel.undo) > 30
      remove(panel.undo, 0)
    endif
    panel.redo = []
  endif
enddef

def Undo(back: bool)
  var stack = back ? panel.undo : panel.redo
  if !empty(stack)
    add(back ? panel.redo : panel.undo, Snapshot())
    var old = remove(stack, -1)
    panel.choices = old.choices
    panel.index = old.index
  endif
enddef

def Step(key: string)
  var step = key ==# ']x' || key ==# 'n' ? 1 : -1
  var total = len(panel.blocks)
  for n in range(1, total)
    var i = (panel.index + n * step + total) % total
    if strlen(key) == 2 || Pending(panel.choices[i])
      panel.index = i
      return
    endif
  endfor
  g:VimrcInfo('所有冲突都已选择，可按 a 预览')
enddef

def Apply(state: dict<any>, files: list<dict<any>>)
  if panel isnot state
    throw '合并已失效'
  endif
  Check()
  var win = win_getid()
  try
    if !win_gotoid(state.source[0]) || Source() !=# state.source || !Editable()
        || g:VimrcProjectRoot('', true) !=# state.root || panel isnot state
      throw '源文件、窗口或编辑选项已变化，请重新合并'
    endif
    var count = g:VimrcApplyDocument(state.root, files, 'merge')
    g:VimrcCloseMerge()
    if files[0].remaining > 0
      if bufnr() == state.file.buf && win_getid() == state.source[0]
        cursor(files[0].next, 1)
        normal! zv
      endif
      g:VimrcInfo(printf('已合并 %d 块，仍有 %d 处冲突，未写盘', count, files[0].remaining))
    else
      g:VimrcBatchApplied(count)
    endif
  catch
    var reason = v:exception
    win_gotoid(win)
    throw '合并失败  ' .. reason
  endtry
enddef

def Preview()
  var plan = g:VimrcMergeResult(panel.file.before, panel.blocks, panel.choices)
  if plan.count == 0
    throw '请先为至少一块冲突选择结果'
  endif
  var file = extend(copy(panel.file), {after: plan.text, hunks: plan.hunks, count: plan.count,
    remaining: len(panel.blocks) - plan.count})
  if file.remaining > 0
    for offset in range(1, len(panel.blocks))
      var i = (panel.index + offset) % len(panel.blocks)
      if Pending(panel.choices[i])
        file.next = plan.starts[i]
        break
      endif
    endfor
  endif
  if g:VimrcShowDiff({text: file.before, side: '原文', label: '', name: panel.name},
      {text: file.after, side: '合并结果', label: '', name: panel.name}, panel.tabstop)
    g:VimrcEnableMerge([file], function(Apply, [panel]))
  endif
enddef

def Finish(save: bool)
  if empty(panel) || get(panel.editor, 'buf', 0) != bufnr() || panel.editor.win != win_getid()
      || &buftype !=# 'nofile'
    return
  endif
  try
    if save
      if line('$') >= 100000 || line2byte(line('$') + 1) >= 5 * 1024 * 1024
        throw '手工编辑的结果过大'
      endif
      var value = getline(1, '$')
      var choices = copy(panel.choices)
      choices[panel.index] = value
      g:VimrcMergeResult(panel.file.before, panel.blocks, choices)
      Choose('e', value)
    endif
    Wipe(panel.editor)
    win_gotoid(panel.panes[2].win)
    Check()
    Render()
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Scratch(role: string): dict<any>
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted nomodeline
  setlocal nowrap nonumber norelativenumber nolist signcolumn=no nofoldenable
  &l:tabstop = panel.tabstop
  b:vimrc_merge_role = role
  b:vimrc_merge_total = len(panel.blocks)
  autocmd WinEnter,WinLeave,BufWinEnter,BufEnter <buffer> &l:statusline = b:vimrc_merge_status
  autocmd BufWinLeave <buffer> setlocal statusline<
  autocmd BufWipeout <buffer> ++once call Forget(str2nr(expand('<abuf>')))
  return {buf: bufnr(), win: win_getid(), role: role}
enddef

def Edit()
  var choice = panel.choices[panel.index]
  var lines = g:VimrcMergeChoice(panel.blocks[panel.index], Pending(choice) ? 'both' : choice)
  noautocmd keepalt keepjumps botright new
  noautocmd panel.editor = Scratch('edit')
  noautocmd setlocal filetype=vimrcmergeedit modifiable noreadonly
  b:vimrc_merge_status = ' 手工编辑  Enter 采纳  Esc 放弃 '
  &l:statusline = b:vimrc_merge_status
  setline(1, empty(lines) ? [''] : lines)
  nnoremap <buffer> <silent> <nowait> <CR> <Cmd>call <SID>Finish(v:true)<CR>
  nnoremap <buffer> <silent> <nowait> q <Cmd>call <SID>Finish(v:false)<CR>
  nnoremap <buffer> <silent> <nowait> <Esc> <Cmd>call <SID>Finish(v:false)<CR>
enddef

def Action(key: string)
  try
    Check()
    panel.help = key ==# '?' && !panel.help
    if key ==# 'a'
      Preview()
      return
    elseif key ==# 'e'
      Edit()
      return
    elseif key ==# 'd'
      if !panel.blocks[panel.index].has_base
        throw '此块没有基线标记，可在 Git 冲突列表用 g2 或 g3 对比'
      endif
      panel.pair = (panel.pair + 1) % 3
    elseif index(['[x', ']x', 'p', 'n'], key) >= 0
      Step(key)
    elseif key ==# 'u' || key ==# 'redo'
      Undo(key ==# 'u')
    elseif key !=# '?'
      Choose(key, get(KEYS, key, ''))
    endif
    Render()
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Pane(role: string)
  add(panel.panes, Scratch(role))
  setlocal filetype=vimrcmerge readonly nomodifiable undolevels=-1
  if role ==# 'result'
    b:vimrc_merge_status = &columns >= 68
      ? ' [x ]x 切换  p n 待定  u 撤销  Ctrl-R 重做  a 预览  q 退出 '
      : ' [x ]x 切换  n 待定  u 撤销  a 预览  q 退 '
    matchadd('Title', '\%1l.*')
    matchadd('Comment', '\%2l.*')
  else
    b:vimrc_merge_label = ''
    b:vimrc_merge_status = ' %{b:vimrc_merge_label} %=%l/%L '
    diffthis
    setlocal nofoldenable foldcolumn=0
  endif
  &l:statusline = b:vimrc_merge_status
  for key in keys(KEYS) + ['[x', ']x', 'n', 'p', 'O', 'T', 'u', 'a', 'd', 'e', '?']
    execute 'nnoremap <buffer> <silent> <nowait> ' .. key .. " <Cmd>call <SID>Action('" .. key .. "')<CR>"
  endfor
  nnoremap <buffer> <silent> <nowait> <C-R> <Cmd>call <SID>Action('redo')<CR>
  nnoremap <buffer> <silent> <nowait> q <Cmd>call g:VimrcCloseMerge()<CR>
  nnoremap <buffer> <silent> <nowait> <Esc> <Cmd>call g:VimrcCloseMerge()<CR>
enddef

def g:VimrcMerge(): bool
  if !g:VimrcCanMerge()
    g:VimrcWarn('请关闭已有预览，从本地可编辑文件或 Git 冲突行打开合并')
    return false
  endif
  var review = g:VimrcConflictSelected()
  if review
    if !g:VimrcOpenConflict()
      return false
    elseif !Editable()
      g:VimrcWarn('合并需要本地可编辑的 UTF-8 文件')
      return false
    endif
  endif
  try
    if line2byte(line('$') + 1) >= 5 * 1024 * 1024
      throw '文件过大，无法合并'
    endif
    var root = g:VimrcProjectRoot('', true)
    var file = g:VimrcDocumentSnapshot(root, bufnr(), b:changedtick)
    var blocks = g:VimrcMergeBlocks(file.before)
    if empty(blocks)
      throw '编辑区没有文本冲突标记'
    endif
    b:vimrc_merge_progress = {tick: file.tick, remaining: len(blocks)}
    var choices: list<any> = []
    for _ in blocks
      add(choices, '')
    endfor
    g:VimrcClosePeek()
    var i = review ? 0 : indexof(blocks, (_, block) => block.last >= line('.'))
    panel = {root: root, source: Source(), file: file, blocks: blocks, choices: choices, tabstop: &tabstop,
      index: i < 0 ? len(blocks) - 1 : i, name: strtrans(fnamemodify(file.path, ':t')),
      help: false, panes: [], editor: {}, timer: -1, pair: 0, display: [], undo: [], redo: []}
    noautocmd keepalt keepjumps tabnew
    noautocmd Pane('left')
    noautocmd keepalt keepjumps rightbelow vertical new
    noautocmd Pane('right')
    noautocmd keepalt keepjumps botright new
    noautocmd Pane('result')
    Render()
    return true
  catch
    var reason = v:exception
    g:VimrcCloseMerge()
    g:VimrcWarn(reason)
    return false
  endtry
enddef

command! VimrcMerge call g:VimrcMerge()
command! VimrcMergeCancel call g:VimrcCloseMerge()

# Source navigation also works while one of the marker lines is being
# repaired. Do not change the last search, or scan files on every redraw.
def g:VimrcMergeJump(direction: number, count: number)
  if !g:VimrcLocalSource() || get(b:, 'vimrc_large_file', 0) || &binary
      || !empty(get(b:, 'vimrc_remote', {})) || !empty(get(g:, 'vimrc_remote_workspace', {}))
    return
  endif
  var targets: list<number> = []
  var pos = getpos('.')
  if direction < 0
    cursor(line('.'), 1)
  endif
  for _ in range(min([count, 1000]))
    var found = search('^<\{3,}\%([ \t]\|$\)', direction > 0 ? 'w' : 'bw', 0, 100)
    if found == 0 || (!empty(targets) && targets[0] == found)
      break
    endif
    add(targets, found)
  endfor
  if empty(targets)
    setpos('.', pos)
    g:VimrcInfo('未找到冲突起始标记')
  else
    if len(targets) < count
      cursor(targets[(count - 1) % len(targets)], 1)
    endif
    normal! zv
  endif
enddef

augroup vimrc_merge
  autocmd!
  autocmd User SimpleRemoteConnected,SimpleRemoteDisconnected,SimpleRemoteWorkspaceChanged call g:VimrcCloseMerge()
augroup END
