vim9script

# A review is a read-only list of comparisons. The same file can appear in
# several layers. Never parse names or object IDs back from the display.
const LAYERS = ['all', 'conflict', 'staged', 'working', 'untracked', 'unsaved']
const LABELS = ['全部', '冲突', '已暂存', '工作区', '未跟踪', '未保存']
const HEADER = 3
var panel: dict<any> = {}

# Git roots can be above nested Cargo.toml, package.json, etc. A linked
# worktree has a .git file. Do not follow a .git symlink into another repo.
def g:VimrcGitRoot(dir: string): string
  var here = dir
  while here =~# '^/.' && here !~# '/\.git$'
    if index(['dir', 'file'], getftype(here .. '/.git')) >= 0
      return here
    endif
    var parent = fnamemodify(here, ':h')
    if parent ==# here
      break
    endif
    here = parent
  endwhile
  return ''
enddef

def Local(): bool
  return empty(get(g:, 'simpleremote_workspace', {}))
    && empty(get(g:, 'vimrc_remote_workspace', {}))
    && empty(get(b:, 'vimrc_remote', {}))
enddef

def Status(): bool
  return &buftype ==# 'nofile' && bufname() ==# 'simplegit://status'
    && !get(b:, 'simplegit_remote', true) && type(get(b:, 'simplegit_paths', 0)) == v:t_list
    && type(get(b:, 'simplegit_root', 0)) == v:t_string && b:simplegit_root =~# '^/.'
enddef

def Here(): bool
  return !empty(panel) && win_id2win(panel.win) > 0 && winbufnr(panel.win) == panel.buf
enddef

def g:VimrcCanReviewGit(cached_root: string): bool
  var repo = Status() ? b:simplegit_root : g:VimrcLocalSource() ? cached_root : ''
  return Local() && !empty(repo) && (empty(panel) || (Here() && panel.root ==# repo))
enddef

def Forget()
  panel = {}
  g:VimrcStopGitScan()
  g:VimrcStopGitDiff()
enddef

def g:VimrcCloseGitReview()
  if empty(panel)
    return
  endif
  var old = panel
  Forget()
  if bufexists(old.buf)
    execute 'silent keepalt bwipeout ' .. old.buf
  endif
  if win_getid() == old.origin && bufnr() == old.source && b:changedtick == old.tick
      && line('.') == old.view.lnum && col('.') == old.view.col + 1
    winrestview(old.view)
  endif
enddef

def Selected(): dict<any>
  var index = line('.', panel.win) - HEADER - 1
  return index < 0 ? {} : get(panel.shown, index, {})
enddef

def g:VimrcGitReviewPath(): string
  if win_getid() != get(panel, 'win', 0) || bufnr() != panel.buf
    return ''
  endif
  var row = Selected()
  return empty(row) ? '' : panel.root .. '/' .. row.path
enddef

def g:VimrcConflictSelected(): bool
  return Local() && !empty(g:VimrcGitReviewPath()) && get(Selected(), 'layer', '') ==# 'conflict'
enddef

# Index state and unsaved resolutions can differ. Display editor progress
# alongside the unmerged record without opening files or guessing from Git.
def Progress(): dict<number>
  var results: dict<number> = {}
  for info in getbufinfo({bufloaded: 1, buflisted: 1})
    var entry = get(info.variables, 'vimrc_merge_progress', {})
    if get(entry, 'tick', -1) == info.changedtick && stridx(info.name, panel.root .. '/') == 0
      results[strpart(info.name, strlen(panel.root) + 1)] = entry.remaining
    endif
  endfor
  return results
enddef

def g:VimrcRefreshConflict(path: string)
  if Here() && Local() && indexof(panel.shown,
      (_, row) => row.layer ==# 'conflict' && panel.root .. '/' .. row.path ==# path) >= 0
    Render(Selected())
  endif
enddef

def Render(keep: dict<any> = {})
  var rows = copy(panel.rows)
  if panel.layer > 0
    filter(rows, (_, row) => row.layer ==# LAYERS[panel.layer])
  endif
  for word in split(tolower(panel.query))
    filter(rows, (_, row) => stridx(row.search, word) >= 0)
  endfor
  panel.shown = rows
  var title = printf('Git 审阅  %s  [%s]  %d/%d%s%s', strtrans(panel.branch),
    LABELS[panel.layer], len(rows), len(panel.rows), panel.limited ? '+' : '',
    panel.skipped > 0 ? printf('  跳过 %d 项', panel.skipped) : '')
  var conflicts = indexof(rows, (_, row) => row.layer ==# 'conflict') >= 0
  var progress = conflicts ? Progress() : {}
  var lines = [title,
    'Enter/d 对比  o 编辑  t 时间线  Tab 分层  / 筛选  Ctrl-U 清空  r 刷新  q 关闭',
    empty(panel.query) ? (conflicts ? '冲突  m 合并  g2 基线对 ours  g3 基线对 theirs  d 双方对比'
      : '差异页 [f ]f 上一项/下一项   ' .. strtrans(fnamemodify(panel.root, ':~')))
      : '/ ' .. panel.query]
  var selected = -1
  for [i, row] in items(rows)
    var detail = empty(row.orig) ? '' : '  ← ' .. row.orig
    if has_key(row, 'old_mode')
      detail ..= '  · ' .. row.old_mode .. ' → ' .. row.new_mode
    elseif row.layer ==# 'conflict' && has_key(progress, row.path)
      detail ..= progress[row.path] == 0 ? '  · 编辑区无冲突标记'
        : printf('  · 编辑区未决 %d', progress[row.path])
    endif
    add(lines, printf('[%s] %-2s  %s%s', LABELS[row.rank], row.status, row.path, detail))
    if row.path ==# get(keep, 'path', '') && (selected < 0 || row.layer ==# get(keep, 'layer', ''))
      selected = i
    endif
  endfor
  if empty(rows)
    add(lines, !empty(panel.message) ? panel.message
      : panel.layer == 1 && empty(panel.query) ? '未列出冲突文件'
      : empty(panel.rows) ? '当前仓库没有可审阅的改动' : '未匹配到改动，Ctrl-U 显示全部')
  endif
  var id = panel.buf
  setbufvar(id, '&modifiable', 1)
  try
    setbufline(id, 1, lines)
    if getbufinfo(id)[0].linecount > len(lines)
      deletebufline(id, len(lines) + 1, '$')
    endif
    setbufvar(id, 'vimrc_git_review_phase', panel.phase)
  finally
    setbufvar(id, '&modified', 0)
    setbufvar(id, '&modifiable', 0)
  endtry
  if winbufnr(panel.win) == id
    var target = HEADER + 1 + max([0, selected])
    win_execute(panel.win, printf("call cursor(%d, 1)\nnormal! zb", target))
  endif
enddef

def AddUnsaved()
  var prefix = panel.root .. '/'
  for info in getbufinfo({bufmodified: 1, bufloaded: 1, buflisted: 1})
    if !info.loaded || !info.listed || !info.changed || stridx(info.name, prefix) != 0
        || getbufvar(info.bufnr, '&buftype') !=# '' || !empty(getbufvar(info.bufnr, 'vimrc_remote', {}))
      continue
    endif
    if len(panel.rows) >= 2000
      panel.limited = true
      break
    endif
    if info.name =~# '[[:cntrl:]]' || resolve(info.name) !=# info.name
        || g:VimrcGitRoot(fnamemodify(info.name, ':h')) !=# panel.root
      continue
    endif
    add(panel.rows, {path: strpart(info.name, strlen(prefix)), layer: 'unsaved', status: '+',
      orig: '', buf: info.bufnr, tick: info.changedtick})
  endfor
enddef

def Done(id: number, version: number, result: dict<any>)
  if get(panel, 'buf', 0) != id || panel.version != version || !bufloaded(id)
    return
  endif
  if !Local()
    g:VimrcCloseGitReview()
    return
  endif
  if has_key(result, 'error')
    panel.phase = 'error'
    panel.message = '扫描失败  ' .. strtrans(result.error)
  else
    panel.phase = 'done'
    panel.message = ''
    panel.branch = result.branch
    panel.limited = result.limited
    panel.skipped = result.skipped
    panel.rows = result.rows
    AddUnsaved()
    for row in panel.rows
      row.rank = index(LAYERS, row.layer)
      row.search = tolower(row.path .. ' ' .. row.orig)
    endfor
    sort(panel.rows, (a, b) => a.rank != b.rank ? a.rank - b.rank
      : a.path ==# b.path ? 0 : a.path <# b.path ? -1 : 1)
  endif
  Render(panel.keep)
enddef

def Scan()
  g:VimrcStopGitDiff()
  var row = Selected()
  if !empty(row)
    panel.keep = row
  endif
  panel.rows = []
  panel.phase = 'running'
  panel.version += 1
  panel.skipped = 0
  panel.limited = false
  panel.message = '正在读取 Git 状态…'
  Render()
  try
    g:VimrcGitScan(panel.root, function(Done, [panel.buf, panel.version]))
  catch
    Done(panel.buf, panel.version, {error: v:exception})
  endtry
enddef

def Cycle(step: number)
  g:VimrcStopGitDiff()
  for _ in LAYERS
    panel.layer = (panel.layer + step + len(LAYERS)) % len(LAYERS)
    if panel.layer == 0 || indexof(panel.rows, (_, r) => r.layer ==# LAYERS[panel.layer]) >= 0
      break
    endif
  endfor
  Render(Selected())
enddef

def Filter(clear: bool)
  g:VimrcStopGitDiff()
  if clear
    panel.layer = 0
    panel.query = ''
  else
    var state = panel
    var query = inputdialog('筛选路径  ', panel.query, "\n")
    if query ==# "\n" || panel isnot state || bufnr() != panel.buf
      return
    endif
    panel.query = strtrans(strcharpart(query, 0, 120))
  endif
  Render(Selected())
enddef

def Compare(pair: string = '')
  var row = Selected()
  if empty(row) || !Local()
    return
  endif
  g:VimrcStopGitDiff()
  if !empty(pair) && pair !=# 'sides' && row.layer !=# 'conflict'
    g:VimrcWarn('请在冲突行对比共同基线')
    return
  endif
  panel.pair = row.layer ==# 'conflict' ? (empty(pair) ? get(panel, 'pair', 'sides') : pair) : 'sides'
  if row.layer ==# 'unsaved'
    var info = get(getbufinfo(row.buf), 0, {})
    if empty(info) || !info.loaded || !info.changed || info.changedtick != row.tick
        || info.name !=# panel.root .. '/' .. row.path
      g:VimrcWarn('编辑区已变化，请按 r 刷新后再对比')
      return
    endif
    g:VimrcDiskDiff(row.buf)
  else
    g:VimrcGitDiff(panel.root, row, panel.pair)
  endif
enddef

def g:VimrcOpenConflict(): bool
  if !g:VimrcConflictSelected()
    g:VimrcWarn('请选择有文本冲突的文件')
    return false
  endif
  var path = g:VimrcGitReviewPath()
  var win = panel.editor
  OpenFile()
  return win_getid() == win && g:VimrcLocalSource() && expand('%:p') ==# path
enddef

def OpenFile()
  var row = Selected()
  if empty(row) || !Local()
    return
  endif
  g:VimrcStopGitDiff()
  var path = panel.root .. '/' .. row.path
  if path =~# '[[:cntrl:]]\|/\.\.\?/' || resolve(path) !=# path
      || g:VimrcGitRoot(fnamemodify(path, ':h')) !=# panel.root
    g:VimrcWarn('文件路径已变化，请按 r 刷新')
    return
  endif
  var loaded = getbufinfo({bufloaded: 1})
  var index = indexof(loaded, (_, b) => b.name ==# path)
  var target = index < 0 ? 0 : loaded[index].bufnr
  if target > 0 && (getbufvar(target, '&buftype') !=# '' || !empty(getbufvar(target, 'vimrc_remote', {})))
    g:VimrcWarn('目标不是本地普通文件')
    return
  endif
  if target == 0 && (getftype(path) !=# 'file' || !filereadable(path))
    g:VimrcWarn('工作区没有可打开的文件，请按 d 查看差异')
    return
  endif
  var win = panel.editor
  if win_id2win(win) <= 0 || getbufvar(winbufnr(win), '&buftype') !=# ''
      || (target != winbufnr(win) && index(['', 'hide'], getbufvar(winbufnr(win), '&bufhidden')) < 0)
    g:VimrcWarn('原编辑窗口已关闭或无法安全切换文件')
    return
  endif
  var source = winbufnr(win)
  if win_gotoid(win) && win_getid() == win && bufnr() == source && g:VimrcLocalSource(false)
      && index(['', 'hide'], &bufhidden) >= 0 && bufnr() != target
    try
      execute target > 0 ? 'hide buffer ' .. target : 'hide edit ' .. fnameescape(path)
    catch
      g:VimrcWarn(v:exception)
    endtry
  endif
enddef

def g:VimrcGitReview(layer: string = ''): bool
  var mode = empty(layer) ? 0 : index(LAYERS, layer)
  if mode < 0
    g:VimrcWarn('可审阅 ' .. join(LAYERS, '、'))
    return false
  endif
  if !Local() || !executable('git')
    g:VimrcWarn('需要本地 Git 仓库和 git 命令')
    return false
  endif
  # SimpleGit owns its interactive status buffer. Read its path table, not
  # the rendered text, and keep it open so q returns to the selected file.
  var status = Status()
  var inside = bufnr() == get(panel, 'buf', -1)
  if !inside && !status && !g:VimrcLocalSource(false)
    g:VimrcWarn('请从本地源码或 SimpleGit 状态页打开审阅')
    return false
  endif
  var dir = status ? b:simplegit_root : empty(bufname()) ? getcwd() : expand('%:p:h')
  var root = inside ? panel.root : g:VimrcGitRoot(resolve(dir))
  if empty(root) || (status && root !=# b:simplegit_root)
    g:VimrcWarn('当前目录不在可审阅的 Git 仓库中')
    return false
  endif
  var focus = status ? get(b:simplegit_paths, line('.') - 1, '') : strpart(expand('%:p'), strlen(root) + 1)
  if !empty(panel)
    if !Here() || root !=# panel.root || !win_gotoid(panel.win)
      g:VimrcWarn('请先关闭其他仓库或标签页的 Git 审阅')
      return false
    endif
    if status || !empty(layer)
      g:VimrcStopGitDiff()
      panel.layer = mode
      panel.query = ''
      panel.keep = status ? {path: focus} : Selected()
      Render(panel.keep)
    endif
    return true
  endif
  var state = {root: root, layer: mode, origin: win_getid(), source: bufnr(),
    editor: status ? win_getid(winnr('#')) : win_getid(), tick: b:changedtick, view: winsaveview(),
    query: '', branch: '', keep: {path: focus}, shown: [], version: 0}
  execute 'botright keepalt :' .. min([12, max([6, winheight(0)])]) .. 'new'
  # Creating a third split can shrink SimpleGit's status window enough
  # for Vim to move its selection. Keep the requested path under the cursor.
  if winbufnr(state.origin) == state.source && getbufvar(state.source, 'changedtick') == state.tick
    win_execute(state.origin, 'call winrestview(' .. string(state.view) .. ')')
  endif
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted nomodeline undolevels=-1
  setlocal filetype=vimrcgitreview nowrap nonumber norelativenumber nolist
  setlocal signcolumn=no nofoldenable cursorline
  panel = extend(state, {buf: bufnr(), win: win_getid()})
  b:vimrc_diff_list = {first: HEADER + 1, Show: Compare}
  autocmd BufWipeout <buffer> ++once call Forget()
  nnoremap <buffer> <silent> <CR> <Cmd>call <SID>Compare('sides')<CR>
  nnoremap <buffer> <silent> d <Cmd>call <SID>Compare('sides')<CR>
  nnoremap <buffer> <silent> g2 <Cmd>call <SID>Compare('ours')<CR>
  nnoremap <buffer> <silent> g3 <Cmd>call <SID>Compare('theirs')<CR>
  nnoremap <buffer> <silent> m <Cmd>VimrcMerge<CR>
  nnoremap <buffer> <silent> o <Cmd>call <SID>OpenFile()<CR>
  nnoremap <buffer> <silent> t <Cmd>VimrcTimeline<CR>
  nnoremap <buffer> <silent> <Tab> <Cmd>call <SID>Cycle(1)<CR>
  nnoremap <buffer> <silent> <S-Tab> <Cmd>call <SID>Cycle(-1)<CR>
  nnoremap <buffer> <silent> / <Cmd>call <SID>Filter(v:false)<CR>
  nnoremap <buffer> <silent> <C-U> <Cmd>call <SID>Filter(v:true)<CR>
  nnoremap <buffer> <silent> r <Cmd>call <SID>Scan()<CR>
  nnoremap <buffer> <silent> q <Cmd>call g:VimrcCloseGitReview()<CR>
  nnoremap <buffer> <silent> <Esc> <Cmd>call g:VimrcCloseGitReview()<CR>
  matchadd('MoreMsg', '^\[已暂存\]')
  matchadd('WarningMsg', '^\[未保存\]')
  matchadd('Identifier', '^\[未跟踪\]')
  matchadd('ErrorMsg', '^\[冲突\]')
  Scan()
  return true
enddef

def Complete(lead: string, _: string, _: number): list<string>
  return filter(copy(LAYERS), (_, name) => stridx(name, lead) == 0)
enddef

command! -nargs=? -complete=customlist,Complete VimrcGitReview call g:VimrcGitReview(<q-args>)
augroup vimrc_git_review
  autocmd!
  autocmd User SimpleRemoteConnected,SimpleRemoteWorkspaceChanged call g:VimrcCloseGitReview()
augroup END
