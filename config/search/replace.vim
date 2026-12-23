vim9script

import './replace_peek.vim' as Peek

# A review lives in one disposable split. Its text is presentation only:
# neither paths nor proposed edits are parsed back out of displayed lines.
var panel: dict<any> = {}

def g:VimrcReplaceActive(): bool
  return !empty(panel)
enddef

def g:VimrcBatchApplied(count: number)
  var msg = printf('已%s %d %s，未写盘', g:VimrcLastEditName(), count,
    g:VimrcLastEditKind() ==# 'replace' ? '行' : '处')
  if maparg(g:mapleader .. 'sc', 'n') ==# '<Cmd>VimrcReplaceChanges<CR>'
      && maparg(g:mapleader .. 'su', 'n') ==# '<Cmd>VimrcReplaceUndo<CR>'
    var leader = g:mapleader ==# ' ' ? 'Space ' : keytrans(g:mapleader)
    var hint = printf('。%ssc 审阅保存，%ssu 撤回', leader, leader)
    if strdisplaywidth(msg .. hint) + 10 < &columns
      msg ..= hint
    endif
  endif
  g:VimrcInfo(msg)
enddef

def g:VimrcReplaceState(): dict<bool>
  var local = g:VimrcLocalSource() && !g:VimrcRenameActive() && !g:VimrcDocumentActive()
  return {
    available: local && empty(panel) && !get(b:, 'vimrc_large_file', 0),
    review: !empty(panel) && win_id2win(panel.win) > 0 && win_getid() != panel.win,
    undo: local && empty(panel) && !empty(g:VimrcCachedRoot())
      && g:VimrcCanUndoReplacements(g:VimrcCachedRoot()),
  }
enddef

def Abandon(buf: number)
  if !empty(panel) && panel.buf == buf
    var pending = panel.phase ==# 'running'
    panel = {}
    if pending
      g:VimrcStopReplaceScan()
    endif
  endif
enddef

def g:VimrcCancelReplace()
  if !empty(panel)
    var review = panel
    Abandon(review.buf)
    if bufexists(review.buf)
      execute 'silent keepalt bwipeout ' .. review.buf
    endif
    if win_getid() == review.origin && bufnr() == review.source && b:changedtick == review.tick
        && line('.') == review.view.lnum && col('.') == review.view.col + 1
      winrestview(review.view)
    endif
  endif
enddef

def Resume()
  if empty(panel) || win_id2win(panel.win) <= 0 || winbufnr(panel.win) != panel.buf
    g:VimrcWarn('当前标签页没有替换预览')
    return
  endif
  win_gotoid(panel.win)
enddef

def Summary(): string
  var files: dict<bool> = {}
  var selected = 0
  for row in panel.rows
    if row.selected
      files[row.path] = true
      selected += row.count
    endif
  endfor
  return printf('%s   %d/%d 处   %d/%d 文件%s   %s',
    has_key(panel, 'peek') ? '替换预览 · 项目文本筛选结果'
      : panel.phase ==# 'limited' ? '部分预览' : '替换预览', selected, panel.count,
    len(files), panel.files, panel.notice, strtrans(fnamemodify(panel.root, ':~')))
enddef

def Diff(row: dict<any>): list<string>
  return [
    printf('[%s] %5d  - %s', row.selected ? 'x' : ' ', row.lnum, row.before),
    (row.selected ? '           + ' : '        ·  + ') .. row.after,
  ]
enddef

def Render(id: number, initial: bool, previous: dict<any>, result: dict<any>)
  if empty(panel) || id != panel.buf || !bufloaded(id)
    return
  endif
  panel.phase = result.phase
  panel.rows = result.rows
  var lines = ['', printf('  %s  →  %s', string(panel.needle), string(panel.replacement)),
    'Space/x 选行  f 文件  A 全选/清空  Enter 查看  e 改词  r 刷新  a 应用  q 取消']
  var last = ''
  for [i, row] in items(panel.rows)
    if last !=# row.path
      last = row.path
      var dirty = row.buf > 0 && getbufvar(row.buf, '&modified')
      add(lines, '▸ ' .. strpart(last, strlen(panel.root) + 1) .. (dirty ? '  [未保存]' : ''))
      panel.at[len(lines)] = i
      panel.files += 1
    endif
    # Never select an unseen change automatically when a review is refreshed.
    var old = get(previous, row.path .. "\n" .. row.lnum, {})
    row.selected = initial || (!empty(old) && old.before ==# row.before && old.selected)
    row.pos = len(lines) + 1
    panel.at[row.pos] = i
    panel.at[row.pos + 1] = i
    panel.count += row.count
    extend(lines, Diff(row))
  endfor
  panel.notice = result.skipped > 0 ? printf('   跳过 %d 项', result.skipped) : ''
  if !empty(result.reason)
    panel.notice ..= '   ' .. strtrans(result.reason)
  endif
  if empty(panel.rows)
    var status = get({failed: '搜索失败', cancelled: '已取消'}, result.phase, '没有可替换的匹配行')
    lines[0] = status .. panel.notice
    lines[2] = 'r 刷新  e 修改替换词  q 关闭'
  else
    lines[0] = Summary()
  endif
  setbufvar(id, '&modifiable', 1)
  try
    setbufline(id, 1, lines)
    setbufvar(id, 'vimrc_replace_phase', panel.phase)
  finally
    setbufvar(id, '&modified', 0)
    setbufvar(id, '&modifiable', 0)
  endtry
  if !empty(panel.rows) && winbufnr(panel.win) == id
    win_execute(panel.win, 'call cursor(5, 1)')
  endif
enddef

def Scan(scoped: list<dict<any>> = [])
  var initial = panel.phase ==# 'idle'
  var previous: dict<any> = {}
  for row in panel.rows
    previous[row.path .. "\n" .. row.lnum] = row
  endfor
  panel.rows = []
  panel.at = {}
  panel.count = 0
  panel.files = 0
  if has_key(panel, 'peek')
    # A refresh or a new replacement must never fall through to a project scan.
    Render(panel.buf, initial, previous, {phase: 'done', rows: scoped, skipped: 0, reason: ''})
    return
  endif
  panel.phase = 'running'
  b:vimrc_replace_phase = 'running'
  setlocal modifiable
  try
    setline(1, ['正在搜索项目…', strtrans(panel.root), 'q 取消'])
    if line('$') > 3
      deletebufline(panel.buf, 4, '$')
    endif
  finally
    setlocal nomodified nomodifiable
  endtry
  g:VimrcScanReplacements(panel.root, panel.needle, panel.replacement,
    function(Render, [panel.buf, initial, previous]))
enddef

def Refresh(edit: bool)
  if panel.phase ==# 'running'
    return
  endif
  var replacement = panel.replacement
  if edit
    var id = panel.buf
    replacement = inputdialog('替换为（留空删除） ', panel.replacement, "\n")
    if empty(panel) || bufnr() != id || replacement =~# '[\r\n]' || panel.needle ==# replacement
      return
    endif
  endif
  var rows: list<dict<any>> = []
  if has_key(panel, 'peek')
    try
      rows = Peek.Plan(panel.root, panel.needle, replacement, panel.peek)
      for [i, row] in items(rows)
        if row.disk_hash !=# panel.rows[i].disk_hash
          throw '磁盘文件已变化，请从项目文本重新搜索 ' .. row.path
        endif
      endfor
    catch
      g:VimrcWarn(v:exception)
      return
    endtry
  endif
  panel.replacement = replacement
  Scan(rows)
enddef

def Index(): number
  return get(panel.at, line('.'), -1)
enddef

def Move(direction: number, by_file: bool = false)
  var i = Index()
  if i < 0
    if !empty(panel.rows)
      cursor(panel.rows[0].pos, 1)
    endif
    return
  endif
  var path = panel.rows[i].path
  while i + direction >= 0 && i + direction < len(panel.rows)
    i += direction
    if !by_file || panel.rows[i].path !=# path
      cursor(panel.rows[i].pos, 1)
      return
    endif
  endwhile
enddef

def Toggle(scope: string)
  var i = Index()
  if empty(panel.rows) || (i < 0 && scope !=# 'all')
    return
  endif
  var rows = scope ==# 'all' ? panel.rows : scope ==# 'line' ? [panel.rows[i]]
    : filter(copy(panel.rows), (_, row) => row.path ==# panel.rows[i].path)
  var select = indexof(rows, (_, row) => !row.selected) >= 0
  setlocal modifiable
  try
    for row in rows
      row.selected = select
      setline(row.pos, Diff(row))
    endfor
    setline(1, Summary())
  finally
    setlocal nomodified nomodifiable
  endtry
enddef

def Visit()
  var i = Index()
  if i < 0
    return
  endif
  var row = panel.rows[i]
  var win = panel.origin
  if win_id2win(win) <= 0 || getbufvar(winbufnr(win), '&buftype') !=# ''
    g:VimrcWarn('原编辑窗口已关闭或不可用')
    return
  endif
  if resolve(row.path) !=# row.path || getftype(row.path) !=# 'file'
      || getftime(row.path) != row.mtime || getfsize(row.path) != row.size
      || (row.buf > 0 && getbufvar(row.buf, 'changedtick', -1) != row.tick)
    g:VimrcWarn('目标文件已变化，请重新预览')
    return
  endif
  try
    var target = bufadd(row.path)
    if target <= 0 || !win_gotoid(win)
      return
    endif
    if bufnr() != target
      if has_key(panel, 'peek')
        if index(['', 'hide'], &bufhidden) < 0
          throw '切换文件会卸载原缓冲区'
        endif
        # Keep the source intact even with 'autowriteall' and 'nohidden'.
        execute 'hide buffer ' .. target
      else
        execute 'buffer ' .. target
      endif
    endif
    if bufnr() == target && getline(row.lnum) ==# row.before
      setlocal buflisted
      cursor(row.lnum, row.col)
      normal! zvzz
    else
      g:VimrcWarn('目标文件已变化，请重新预览')
    endif
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Apply()
  if panel.phase ==# 'running'
    g:VimrcWarn('正在生成预览')
    return
  endif
  var selected = filter(copy(panel.rows), (_, row) => row.selected)
  if empty(selected)
    g:VimrcWarn('没有选中的替换行')
    return
  endif
  try
    var count = g:VimrcApplyReplacements(panel.root, selected)
    g:VimrcCancelReplace()
    g:VimrcBatchApplied(count)
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Undo(): bool
  if !empty(panel) || g:VimrcRenameActive() || g:VimrcDocumentActive() || !g:VimrcLocalSource()
      || !g:VimrcCanUndoReplacements(g:VimrcProjectRoot('', true))
    g:VimrcWarn('请关闭预览，确认上次批量编辑的文件尚未修改、保存或关闭')
    return false
  endif
  try
    var kind = g:VimrcLastEditName()
    var count = g:VimrcUndoReplacements()
    g:VimrcInfo(printf('已撤回 %d %s%s', count, kind ==# '替换' ? '行' : '处', kind))
    return true
  catch
    g:VimrcWarn(v:exception)
    return false
  endtry
enddef

def Refuse(scope: dict<any>, reason: string): bool
  if empty(scope) || !exists('*g:VimrcPeekReplaceWarning') || !g:VimrcPeekReplaceWarning(reason)
    g:VimrcWarn(reason)
  endif
  return false
enddef

def Open(needle: string, replacement: string, scope: dict<any> = {}): bool
  if g:VimrcRenameActive() || g:VimrcDocumentActive()
    return Refuse(scope, '请先关闭编辑预览')
  elseif !empty(panel)
    if !empty(scope)
      return Refuse(scope, '请先关闭已有的替换预览')
    endif
    Resume()
    return false
  elseif !g:VimrcLocalSource() || get(b:, 'vimrc_large_file', 0)
    return Refuse(scope, '请从本地普通文件发起替换')
  elseif empty(needle) || needle ==# replacement || needle =~# '[\r\n]' || replacement =~# '[\r\n]'
    return Refuse(scope, '请提供不同的单行查找词和替换内容')
  endif
  var root = g:VimrcProjectRoot('', true)
  var rows: list<dict<any>> = []
  if !empty(scope)
    if scope.root !=# root || !g:VimrcLocalProjectSource()
      return Refuse(scope, '请在原项目中预览替换')
    endif
    try
      rows = Peek.Plan(root, needle, replacement, scope.hits)
    catch
      return Refuse(scope, v:exception)
    endtry
    scope.hits = deepcopy(scope.hits)
    g:VimrcClosePeek()
  endif
  var origin = win_getid()
  var source = bufnr()
  var tick = b:changedtick
  var view = winsaveview()
  botright keepalt :12new
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted nomodeline undolevels=-1
  setlocal filetype=vimrcreplace
  setlocal nowrap nonumber norelativenumber nolist signcolumn=no nofoldenable cursorline
  panel = {buf: bufnr(), win: win_getid(), origin: origin, source: source, tick: tick, view: view,
    root: root, needle: needle,
    replacement: replacement, phase: 'idle', rows: []}
  if !empty(scope)
    panel.peek = scope.hits
  endif
  autocmd BufWipeout <buffer> ++once call Abandon(str2nr(expand('<abuf>')))
  nnoremap <buffer> <silent> <nowait> <Space> <Cmd>call <SID>Toggle('line')<CR>
  nnoremap <buffer> <silent> <nowait> x <Cmd>call <SID>Toggle('line')<CR>
  nnoremap <buffer> <silent> <nowait> f <Cmd>call <SID>Toggle('file')<CR>
  nnoremap <buffer> <silent> A <Cmd>call <SID>Toggle('all')<CR>
  nnoremap <buffer> <silent> j <Cmd>call <SID>Move(1)<CR>
  nnoremap <buffer> <silent> k <Cmd>call <SID>Move(-1)<CR>
  nnoremap <buffer> <silent> ]f <Cmd>call <SID>Move(1, v:true)<CR>
  nnoremap <buffer> <silent> [f <Cmd>call <SID>Move(-1, v:true)<CR>
  nnoremap <buffer> <silent> <CR> <Cmd>call <SID>Visit()<CR>
  nnoremap <buffer> <silent> e <Cmd>call <SID>Refresh(v:true)<CR>
  nnoremap <buffer> <silent> r <Cmd>call <SID>Refresh(v:false)<CR>
  nnoremap <buffer> <silent> a <Cmd>call <SID>Apply()<CR>
  nnoremap <buffer> <silent> q <Cmd>VimrcReplaceCancel<CR>
  nnoremap <buffer> <silent> <Esc> <Cmd>VimrcReplaceCancel<CR>
  matchadd('Title', '^▸ .*')
  matchadd('DiffDelete', '^\[x\].*')
  matchadd('DiffAdd', '^           + .*')
  matchadd('Comment', '^\[ \].*')
  matchadd('Comment', '^        · .*')
  Scan(rows)
  return true
enddef

def g:VimrcReplace(needle: string, replacement: string): bool
  return Open(needle, replacement)
enddef

def g:VimrcReplaceFromPeek(root: string, needle: string, replacement: string, rows: list<dict<any>>): bool
  return Open(needle, replacement, {root: root, hits: rows})
enddef

def g:VimrcReplacePrompt(text: string = ''): bool
  if g:VimrcRenameActive() || g:VimrcDocumentActive()
    g:VimrcWarn('请先关闭编辑预览')
    return false
  elseif !empty(panel)
    Resume()
    return false
  elseif !g:VimrcLocalSource() || get(b:, 'vimrc_large_file', 0)
    g:VimrcWarn('请从本地普通文件发起替换')
    return false
  endif
  var source = [win_getid(), bufnr()]
  var needle = empty(text) ? input('项目查找（区分大小写） ') : text
  if empty(needle)
    return false
  endif
  var replacement = inputdialog('替换为（留空删除） ', '', "\n")
  if replacement ==# "\n" || source !=# [win_getid(), bufnr()]
    return false
  endif
  return g:VimrcReplace(needle, replacement)
enddef

def g:VimrcReplaceVisual()
  var first = min([col('v'), col('.')])
  var last = max([col('v'), col('.')])
  var single = line('v') == line('.')
  # In a Visual <Cmd> mapping mode() reports 'c' under -es. Commit the
  # selection before asking Vim for its type, keeping the original endpoints.
  execute "normal! \<Esc>"
  var kind = visualmode()
  if !single || (kind !=# 'v' && kind !=# 'V')
    g:VimrcWarn('请选取单行文字')
    return
  endif
  var text = getline('.')
  if kind ==# 'v'
    var end = last - 1
    if &selection !=# 'exclusive' || first == last
      end += strlen(matchstr(strpart(text, end), '^.'))
    endif
    text = strpart(text, first - 1, end - first + 1)
  endif
  if !empty(text)
    g:VimrcReplacePrompt(text)
  endif
enddef

command! -nargs=* VimrcReplace call g:VimrcReplacePrompt(<q-args>)
command! VimrcReplaceWord call g:VimrcReplacePrompt(expand('<cword>'))
command! VimrcReplacePreview call Resume()
command! VimrcReplaceUndo call Undo()
command! VimrcReplaceCancel call g:VimrcCancelReplace()
