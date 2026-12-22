vim9script

# Only this private list determines what can be saved. The scratch buffer is
# a read-only rendering, including during the separate confirmation step.
var review: dict<any> = {}
const HEADER = 3

def g:VimrcChangesState(): dict<bool>
  var local = g:VimrcLocalSource()
  var here = !empty(review) && win_id2win(review.win) > 0
  return {
    project: local && (empty(review) || (here && !review.batch)),
    batch: local && (empty(review) ? g:VimrcHasReplacementChanges(g:VimrcCachedRoot())
      : here && review.batch),
    diff: &modified && g:VimrcLocalProjectSource() && index(['', 'utf-8'], &fileencoding) >= 0,
  }
enddef

def g:VimrcCloseChanges()
  if empty(review)
    return
  endif
  var old = review
  review = {}
  if bufexists(old.buf)
    execute 'silent keepalt bwipeout ' .. old.buf
  endif
  if win_getid() == old.origin && bufnr() == old.source && b:changedtick == old.tick
      && line('.') == old.view.lnum && col('.') == old.view.col + 1
    winrestview(old.view)
  endif
enddef

def SameFile(row: dict<any>): bool
  var info = get(getbufinfo(row.buf), 0, {})
  return !empty(info) && info.loaded && info.listed && info.name ==# row.path
    && getbufvar(row.buf, '&buftype') ==# ''
enddef

def Choose(row: dict<any>)
  # Selecting the rest must never renew a previous selection's disk fingerprint.
  if !empty(row.blocked) || !empty(row.selected)
    return
  endif
  try
    if !SameFile(row) || getbufvar(row.buf, 'changedtick') != row.tick
      throw '文件已变化，请刷新'
    endif
    if review.batch
      g:VimrcCheckReplacement(review.root, row.buf)
    endif
    row.selected = g:VimrcSaveCandidate(review.root, row.buf)
  catch
    row.blocked = v:exception
    row.selected = {}
  endtry
enddef

def Rows(root: string, batch: bool): list<dict<any>>
  var kind = g:VimrcLastEditName()
  var files: dict<any> = {}
  for file in g:VimrcReplacementFiles(root)
    files[file.buf] = file
  endfor
  var rows: list<dict<any>> = []
  var prefix = root ==# '/' ? '/' : root .. '/'
  for info in getbufinfo({bufmodified: 1, buflisted: 1, bufloaded: 1})
    if !info.loaded || !info.listed || !info.changed || stridx(info.name, prefix) != 0
        || getbufvar(info.bufnr, '&buftype') !=# ''
      continue
    endif
    var file = get(files, info.bufnr, {})
    var member = !empty(file) && file.path ==# info.name
    if batch && !member
      continue
    endif
    var row = {buf: info.bufnr, tick: info.changedtick, path: info.name,
      label: strtrans(strpart(info.name, strlen(prefix))), selected: {}, blocked: '', note: ''}
    if member
      if get(file, 'remaining', 0) > 0
        row.note = printf('仍有 %d 处冲突', file.remaining)
      elseif file.dirty
        row.note = kind .. '前已有修改'
      elseif file.tick != info.changedtick
        row.note = kind .. '后又有修改'
      endif
      if batch
        row.blocked = row.note
      endif
      if empty(row.note)
        row.note = printf('%s %d %s', kind, file.count, kind ==# '替换' ? '行' : '处')
      endif
    elseif getftype(info.name) ==# ''
      row.note = '新文件'
    endif
    if getbufvar(info.bufnr, 'vimrc_large_file', 0)
      row.blocked = '大文件保护'
    elseif getbufvar(info.bufnr, '&readonly') || !getbufvar(info.bufnr, '&modifiable')
      row.blocked = '只读'
    endif
    add(rows, row)
  endfor
  return sort(rows, (a, b) => a.path ==# b.path ? 0 : a.path <# b.path ? -1 : 1)
enddef

def Chosen(): list<dict<any>>
  return filter(copy(review.rows), (_, row) => !empty(row.selected))
enddef

def Render(reset: bool = false)
  var selected = Chosen()
  var title = review.batch ? review.kind .. '结果' : '项目改动'
  var lines = [
    printf('%s  已选 %d/%d 个文件   %s', title, len(selected), len(review.rows),
      strtrans(fnamemodify(review.root, ':~'))),
    'Space/x 勾选  A 全选/清空  d 对比  Enter 查看  s 审阅保存  r 刷新  q 关闭',
    review.batch ? '仅可保存由上次' .. review.kind .. '单独修改的文件' : '保存会写入所选文件的全部修改',
  ]
  if review.confirm
    lines[1] = 'Enter 确认保存下列完整文件   Esc 返回选择   q 取消'
    lines[2] = '按已有项目保存策略逐个写入，可能包含格式化和整理导入'
  endif
  review.shown = review.confirm ? selected : review.rows
  for row in review.shown
    var marker = review.confirm ? '保存' : !empty(row.blocked) ? '-' : empty(row.selected) ? ' ' : 'x'
    var note = empty(row.blocked) ? row.note : row.blocked
    add(lines, printf('[%s] %s%s', marker, row.label, empty(note) ? '' : '   · ' .. strtrans(note)))
  endfor
  if empty(review.rows)
    add(lines, '当前没有未保存的文件')
  endif
  setlocal modifiable
  try
    setline(1, lines)
    if line('$') > len(lines)
      deletebufline(bufnr(), len(lines) + 1, '$')
    endif
  finally
    setlocal nomodified nomodifiable
  endtry
  if reset
    cursor(HEADER + 1, 1)
    normal! zb
  endif
enddef

def Refresh(initial: bool = false)
  review.confirm = false
  review.kind = g:VimrcLastEditName()
  review.rows = Rows(review.root, review.batch)
  if initial && review.batch
    for row in review.rows
      Choose(row)
    endfor
  endif
  Render(true)
enddef

def Current(): dict<any>
  return line('.') <= HEADER ? {} : get(review.shown, line('.') - HEADER - 1, {})
enddef

def Toggle(all: bool)
  if review.confirm
    return
  endif
  var row = Current()
  if !all && empty(row)
    return
  endif
  var rows = all ? review.rows : [row]
  var select = indexof(rows, (_, item) => empty(item.blocked) && empty(item.selected)) >= 0
  for item in rows
    if select
      Choose(item)
    else
      item.selected = {}
    endif
  endfor
  Render()
enddef

def Confirm()
  if empty(Chosen())
    g:VimrcWarn('请先勾选可保存的文件')
    return
  endif
  review.confirm = true
  Render(true)
enddef

def Save()
  var state = review
  var candidates = mapnew(Chosen(), (_, row) => row.selected)
  if empty(candidates) || win_id2win(state.origin) <= 0
    g:VimrcWarn('原编辑窗口已关闭，请重新打开改动面板')
    return
  endif
  state.confirm = false
  Render()
  if !win_gotoid(state.origin)
    return
  endif
  var result: dict<any>
  try
    if review isnot state || !g:VimrcLocalSource()
      throw '源窗口已变化，请重新审阅'
    endif
    # A second replacement may have superseded the reviewed batch while
    # the user was inspecting a source window.
    if state.batch
      for item in candidates
        g:VimrcCheckReplacement(state.root, item.buf)
      endfor
    endif
    result = g:VimrcSaveSelected(state.root, candidates)
  catch
    result = {status: 'error', saved: [], message: v:exception}
  endtry
  var count = len(result.saved)
  if result.status ==# 'success'
    if review is state
      g:VimrcCloseChanges()
    endif
    g:VimrcInfo(printf('已保存所选的 %d 个文件', count))
    return
  endif
  if review is state && win_getid() == state.origin && winbufnr(state.win) == state.buf
      && win_gotoid(state.win)
    Refresh()
  endif
  g:VimrcWarn(printf('保存未完成，已保存 %d/%d 个文件。%s', count, len(candidates), result.message))
enddef

def Enter()
  if review.confirm
    Save()
    return
  endif
  var row = Current()
  if empty(row) || !SameFile(row)
    return
  endif
  var win = review.origin
  if win_id2win(win) <= 0 || getbufvar(winbufnr(win), '&buftype') !=# ''
    g:VimrcWarn('原编辑窗口已关闭或不可用')
    return
  endif
  # :hide cannot override 'bufhidden' values that discard buffer contents.
  var source = winbufnr(win)
  if source != row.buf && index(['', 'hide'], getbufvar(source, '&bufhidden')) < 0
    g:VimrcWarn('切换文件会卸载原缓冲区，请按 d 查看对比')
    return
  endif
  if win_gotoid(win) && win_getid() == win && bufnr() == source && source != row.buf
      && index(['', 'hide'], &bufhidden) >= 0 && SameFile(row)
    execute 'hide buffer ' .. row.buf
  endif
enddef

def Compare()
  var row = Current()
  if !empty(row) && SameFile(row)
    g:VimrcDiskDiff(row.buf)
  endif
enddef

def Escape()
  if review.confirm
    review.confirm = false
    Render(true)
  else
    g:VimrcCloseChanges()
  endif
enddef

def Forget()
  review = {}
enddef

def g:VimrcOpenChanges(batch: bool = false): bool
  if !empty(review)
    if review.batch == batch && win_id2win(review.win) > 0
      return !!win_gotoid(review.win)
    endif
    g:VimrcWarn('请先关闭已有的改动面板')
    return false
  endif
  if !g:VimrcLocalSource()
    g:VimrcWarn('请从本地项目文件打开改动面板')
    return false
  endif
  var root = g:VimrcProjectRoot('', true)
  if batch && !g:VimrcHasReplacementChanges(root)
    g:VimrcWarn('当前项目没有待审阅的批量编辑结果')
    return false
  endif
  var state = {root: root, batch: batch, origin: win_getid(), source: bufnr(),
    tick: b:changedtick, view: winsaveview()}
  botright keepalt :10new
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted nomodeline undolevels=-1
  setlocal filetype=vimrcchanges
  setlocal nowrap nonumber norelativenumber nolist signcolumn=no nofoldenable cursorline
  review = extend(state, {buf: bufnr(), win: win_getid()})
  b:vimrc_diff_list = {first: HEADER + 1, Show: Compare}
  autocmd BufWipeout <buffer> ++once call Forget()
  nnoremap <buffer> <silent> <nowait> <Space> <Cmd>call <SID>Toggle(v:false)<CR>
  # In a macro Vim may already have the complete <leader>jj in typeahead.
  nnoremap <buffer> <silent> <nowait> x <Cmd>call <SID>Toggle(v:false)<CR>
  nnoremap <buffer> <silent> A <Cmd>call <SID>Toggle(v:true)<CR>
  nnoremap <buffer> <silent> r <Cmd>call <SID>Refresh()<CR>
  nnoremap <buffer> <silent> s <Cmd>call <SID>Confirm()<CR>
  nnoremap <buffer> <silent> d <Cmd>call <SID>Compare()<CR>
  nnoremap <buffer> <silent> <CR> <Cmd>call <SID>Enter()<CR>
  nnoremap <buffer> <silent> <Esc> <Cmd>call <SID>Escape()<CR>
  nnoremap <buffer> <silent> q <Cmd>call g:VimrcCloseChanges()<CR>
  matchadd('Comment', '^\[-\].*')
  matchadd('MoreMsg', '^\[\(x\|保存\)\]')
  Refresh(true)
  return true
enddef

command! VimrcChanges call g:VimrcOpenChanges()
command! VimrcReplaceChanges call g:VimrcOpenChanges(true)
