vim9script

import './inspector_card.vim' as Card
import './inspector_data.vim' as Data

# Each tab owns one ordinary read-only Vim split. A real nofile split can
# receive native pointer/scroll input and leaves the host's paint path intact.
const SID = expand('<SID>')
const SHORT = 5

def Panel(): dict<any>
  var p = get(t:, 'vimrc_inspector', {})
  return !empty(p) && win_id2win(p.win) > 0 && winbufnr(p.win) == p.buf
    && getbufvar(p.buf, '&buftype') ==# 'nofile'
    && getbufvar(p.buf, 'vimrc_inspector', false) ? p : {}
enddef

def Selected(p: dict<any>): dict<any>
  return get(p.lines, line('.', p.win) - 1, {})
enddef

def Preview()
  var p = Panel()
  if empty(p) || win_getid() != p.win || !p.preview
    return
  endif
  var row = get(Selected(p), 'row', {})
  var origin = get(p.model, 'identity', [])
  if !has_key(row, 'lnum') || empty(origin) || win_id2win(p.source) == 0
      || winbufnr(p.source) != origin[1] || getbufvar(origin[1], 'changedtick') != origin[2]
      || !g:VimrcProjectBuffer(origin[1]) || !empty(get(g:, 'simpleremote_workspace', {}))
    Card.Close()
    return
  endif
  Card.Show(p.source, row.label, row.lnum, row.column)
enddef

def TogglePreview()
  var p = Panel()
  if get(p, 'win', 0) != win_getid()
    return
  endif
  p.preview = !p.preview
  if p.preview
    Preview()
  else
    Card.Close()
  endif
enddef

def Lines(p: dict<any>): list<dict<any>>
  var data = p.model
  if empty(data)
    return [{text: '  请切换到本地源码窗口', style: 'Comment'}]
  endif
  var rows: list<dict<any>> = [{text: '  ' .. data.file, style: 'Title'}]
  if !empty(data.details)
    add(rows, {text: '  ' .. data.details, style: 'Identifier'})
  endif
  add(rows, {text: '  p 预览  r 运行  a 修复  q 关闭', style: 'Type'})
  for group in data.groups
    if empty(group.rows)
      continue
    endif
    var key = group.key
    var folded = get(p.folded, key, false)
    var count = len(group.rows)
    var label = printf(' %s %s  %s  %d%s', folded ? '▸' : '▾', key, group.title,
      count, group.partial ? '+' : '')
    add(rows, {text: label, key: key, style: 'Title', head: true})
    if folded
      continue
    endif
    var limit = get(p.expanded, key, false) ? count : min([SHORT, count])
    for row in group.rows[: limit - 1]
      var prefix = has_key(row, 'lnum') ? printf('   %s %4d  ', row.icon, row.lnum) : '   ›  '
      add(rows, {text: prefix .. row.label, key: key, style: row.style, row: row,
        accent: strlen(prefix)})
    endfor
    if count > SHORT
      add(rows, {text: limit == count ? '     收起' : printf('     展开其余 %d 项…', count - limit),
        key: key, style: 'MoreMsg', more: true})
    endif
  endfor
  return rows
enddef

def SameItem(item: dict<any>, selected: dict<any>): bool
  var key = get(selected, 'key', '')
  if get(item, 'key', '') !=# key
    return false
  endif
  if key ==# 't' && has_key(item, 'row') && has_key(selected, 'row')
    # A test's status changes independently of its selector.
    return item.row.revision == selected.row.revision && item.row.lnum == selected.row.lnum
      && item.row.label ==# selected.row.label
  endif
  return item ==# selected
enddef

# Source positions and action IDs are kept separately from clipped text.
# Retain the selected item on asynchronous refresh. If it went away, select
# a harmless header instead of the new occupant of the same screen row.
def Paint()
  var p = Panel()
  if empty(p) || win_getid() != p.win
    return
  endif
  var selected = Selected(p)
  var rows = Lines(p)
  var at = 0
  if !empty(selected)
    var key = get(selected, 'key', '')
    at = indexof(rows, (_, item) => SameItem(item, selected))
    if at < 0
      at = max([0, indexof(rows, (_, item) => get(item, 'key', '') ==# key)])
    endif
  else
    at = max([0, indexof(rows, (_, item) => has_key(item, 'row'))])
  endif
  p.width = winwidth(0)
  var text = mapnew(rows, (_, row) => Card.Clip(row.text, max([1, p.width - 1])))
  noautocmd setlocal modifiable
  try
    setbufline(p.buf, 1, text)
    if line('$') > len(text)
      deletebufline(p.buf, len(text) + 1, '$')
    endif
    if has('textprop')
      for [i, item] in items(rows)
        var kind = 'Inspector' .. item.style
        if empty(prop_type_get(kind, {bufnr: p.buf}))
          prop_type_add(kind, {bufnr: p.buf, highlight: item.style})
        endif
        var size = strlen(text[i])
        prop_add(i + 1, 1, {type: kind, length: min([size, get(item, 'accent', size)])})
      endfor
    endif
    p.lines = rows
    cursor(at + 1, 1)
  finally
    noautocmd setlocal nomodified nomodifiable
  endtry
enddef

def Collect()
  t:vimrc_inspector.pending = Data.Model()
enddef

def Refresh(force: bool = false)
  var p = Panel()
  if empty(p)
    return
  endif
  p.pending = {}
  if win_id2win(p.source) > 0
    win_execute(p.source, 'call ' .. SID .. 'Collect()')
  endif
  if force || p.pending !=# p.model || p.width != winwidth(p.win)
    if get(p.pending, 'identity', [])[: 1] !=# get(p.model, 'identity', [])[: 1]
      p.lines = []
    endif
    p.model = p.pending
    win_execute(p.win, 'call ' .. SID .. 'Paint()')
    Preview()
  elseif p.reflow
    Preview()
  endif
  p.reflow = false
enddef

# One coalesced update per burst. A timer from a hidden/closed tab must
# never inspect a different project or change the active editing window.
def Schedule()
  if !exists('t:vimrc_inspector')
    return
  endif
  var p = Panel()
  if !empty(p) && p.timer < 0
    p.timer = timer_start(90, (_) => {
      p.timer = -1
      if Panel() is p && mode() !~# '^[iR]'
        Refresh()
      endif
    })
  endif
enddef

def Resize()
  if exists('t:vimrc_inspector')
    t:vimrc_inspector.reflow = true
    Schedule()
  endif
enddef

def Section(key: string)
  var p = Panel()
  if get(p, 'win', 0) != win_getid()
    return
  endif
  var idx = indexof(p.lines, (_, item) => get(item, 'key', '') ==# key)
  if idx < 0
    g:VimrcInfo('此文件暂无该组条目')
    return
  endif
  if get(p.folded, key, false)
    p.folded[key] = false
    Paint()
  endif
  cursor(idx + 2, 1)
  Preview()
enddef

def Leave()
  if get(b:, 'vimrc_inspector', false)
    Card.Close()
    if exists('t:vimrc_inspector')
      t:vimrc_inspector.preview = false
    endif
  endif
enddef

def Activate(mode: string = '')
  var p = Panel()
  if get(p, 'win', 0) != win_getid()
    g:VimrcWarn('请从原侧栏选择条目')
    return
  endif
  var item = Selected(p)
  if empty(mode) && has_key(item, 'head')
    p.folded[item.key] = !get(p.folded, item.key, false)
    Paint()
    Preview()
    return
  elseif empty(mode) && has_key(item, 'more')
    p.expanded[item.key] = !get(p.expanded, item.key, false)
    var pos = line('.')
    Paint()
    var more = indexof(p.lines, (_, entry) => get(entry, 'key', '') ==# item.key
      && has_key(entry, 'more'))
    cursor(p.expanded[item.key] ? pos : more + 1, 1)
    Preview()
    return
  endif
  var row = get(item, 'row', {})
  if empty(row) || (mode ==# 'run' && item.key !=# 't')
      || (mode ==# 'fix' && item.key !=# 'd')
    g:VimrcInfo('Enter 跳转或展开，r 运行所选测试，a 预览诊断修复')
    return
  endif
  var identity = p.model.identity
  # Re-enter first, then recheck after all WinEnter/BufEnter handlers.
  if win_id2win(p.source) == 0 || !win_gotoid(p.source) || identity !=# Data.Identity()
      || index(Data.Section(item.key).rows, row) < 0
    g:VimrcWarn('来源或条目已变化，请刷新后重新选择')
    Schedule()
    return
  endif
  try
    if mode ==# 'run'
      if empty(g:VimrcWorkbenchCapabilities(['simple_test_nearest']))
        g:VimrcWarn('请先保存文件，确认测试已启用且没有运行中的任务')
        return
      endif
      g:VimrcRunIndexedTest(row.runner, row.lnum, row.target.label, row.revision)
    elseif mode ==# 'fix'
      g:VimrcWorkbenchAction('simple_fix_preview', row.target)
    elseif has_key(row, 'action')
      g:VimrcWorkbenchAction(row.action)
    else
      normal! m'
      cursor(row.lnum, row.column)
      normal! zvzz
    endif
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Setup(vertical: bool)
  if vertical
    setlocal winfixwidth
  else
    setlocal winfixheight
  endif
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted undolevels=-1
  # Give the native title bar a stable name without taking a file's name.
  var name = '[Inspector]'
  var suffix = 1
  while bufexists(fnamemodify(name, ':p')) || !empty(getftype(name))
    name = '[Inspector ' .. suffix .. ']'
    suffix += 1
  endwhile
  execute 'silent keepalt file ' .. fnameescape(name)
  setlocal nonumber norelativenumber nowrap nolist nospell nofoldenable foldcolumn=0
  setlocal signcolumn=no conceallevel=0 cursorline scrolloff=2 noscrollbind nocursorbind
  setlocal nomodifiable
  b:vimrc_inspector = true
  nnoremap <buffer> <silent> q <Cmd>VimrcInspector<CR>
  nnoremap <buffer> <silent> <Esc> <Cmd>VimrcInspectorFocus<CR>
  nnoremap <buffer> <silent> <CR> <ScriptCmd>Activate()<CR>
  nnoremap <buffer> <silent> <2-LeftMouse> <LeftMouse><ScriptCmd>Activate()<CR>
  nnoremap <buffer> <silent> r <ScriptCmd>Activate('run')<CR>
  nnoremap <buffer> <silent> a <ScriptCmd>Activate('fix')<CR>
  nnoremap <buffer> <silent> p <ScriptCmd>TogglePreview()<CR>
  nnoremap <buffer> <silent> R <ScriptCmd>Refresh(true)<CR>
  for key in ['d', 'h', 't', 's', 'o']
    execute 'nnoremap <buffer> <silent> ' .. key .. ' <ScriptCmd>Section(' .. string(key) .. ')<CR>'
  endfor
enddef

def Close(p: dict<any>)
  var source = p.source
  if win_getid() != p.win
    win_execute(p.win, 'close')
  elseif winnr('$') > 1 || tabpagenr('$') > 1
    close
    if win_id2win(source) > 0
      win_gotoid(source)
    endif
  else
    enew
  endif
enddef

def Open(focus: bool): bool
  if empty(Data.Identity()) || !empty(getcmdwintype())
    g:VimrcWarn('请从本地普通文件打开侧栏')
    return false
  endif
  var source = win_getid()
  var previous = bufnr('$')
  var windows = gettabinfo(tabpagenr())[0].windows
  var vertical = &columns >= 100
  var keep = &splitkeep
  try
    noautocmd set splitkeep=cursor
    if vertical
      execute 'botright :' .. min([48, &columns / 3]) .. 'vnew'
    else
      botright :10new
    endif
  catch /^Vim\%((\a\+)\)\=:E36:/
    g:VimrcWarn('请为侧栏留出更多空间')
    return false
  finally
    execute 'noautocmd set splitkeep=' .. keep
  endtry
  # BufEnter can redirect :new into an existing file. Only take ownership
  # of a new empty buffer in a new window, never the caller's live text.
  if index(windows, win_getid()) >= 0 || win_id2win(source) == 0 || bufnr() <= previous
      || !empty(&buftype) || !empty(bufname()) || &modified || line('$') != 1 || !empty(getline(1))
    g:VimrcWarn('窗口已切换，取消打开侧栏')
    return false
  endif
  noautocmd call Setup(vertical)
  t:vimrc_inspector = {win: win_getid(), buf: bufnr(), source: source, model: {},
    folded: {}, expanded: {}, lines: [], width: 0, timer: -1, preview: false, reflow: false}
  # FileType handlers may also close or refocus the new window.
  setlocal filetype=vimrcinspector
  if empty(Panel())
    return false
  endif
  t:vimrc_inspector_opened = true
  Refresh(true)
  if !focus
    win_gotoid(source)
  endif
  if get(g:, 'jterm_vim9_connected', false)
    # Synchronize the PTY backing grid with the new native split boundaries.
    redraw!
  endif
  return true
enddef

# Optional first-file launch. Only a live host may change the initial
# layout, and a manually closed inspector stays closed for this tab.
def AutoOpen()
  if !get(g:, 'vimrc_inspector_auto', false) || !get(g:, 'jterm_vim9_connected', false)
      || get(t:, 'vimrc_inspector_opened', false) || empty(g:VimrcTerminalHost())
      || winnr('$') != 1 || &columns < 132 || &lines < 28 || empty(Data.Identity())
    return
  endif
  var source = Data.Identity()
  timer_start(0, (_) => {
    if !get(t:, 'vimrc_inspector_opened', false) && get(g:, 'jterm_vim9_connected', false)
        && winnr('$') == 1 && mode() ==# 'n' && !pumvisible()
        && (!has('popupwin') || empty(popup_list())) && source ==# Data.Identity()
      Open(false)
    endif
  })
enddef

def g:VimrcInspector(focus: bool = false): bool
  var p = Panel()
  if get(b:, 'vimrc_inspector', false) && get(p, 'win', 0) != win_getid()
    # A manually duplicated panel has no source binding of its own.
    Close({win: win_getid(), source: 0})
  elseif empty(p)
    return Open(true)
  elseif !focus
    Close(p)
  elseif win_getid() == p.win
    if win_id2win(p.source) > 0
      win_gotoid(p.source)
    else
      Close(p)
    endif
  else
    Refresh()
    win_gotoid(p.win)
  endif
  return true
enddef

def Follow()
  if exists('t:vimrc_inspector')
    if win_getid() == t:vimrc_inspector.win && bufnr() != t:vimrc_inspector.buf
      # :edit can replace the panel without closing the split.
      setlocal nowinfixwidth nowinfixheight
      Closed(win_getid())
      return
    endif
    if &buftype ==# '' || &buftype ==# 'acwrite'
      t:vimrc_inspector.source = win_getid()
    endif
    Schedule()
  endif
enddef

def Closed(win: number)
  var p = get(t:, 'vimrc_inspector', {})
  if get(p, 'win', 0) == win
    if p.timer >= 0
      timer_stop(p.timer)
    endif
    Card.Close()
    unlet t:vimrc_inspector
  elseif get(p, 'source', 0) == win
    Card.Close()
    Schedule()
  endif
enddef

command! VimrcInspector call g:VimrcInspector()
command! VimrcInspectorFocus call g:VimrcInspector(true)

def Highlights()
  # The native cursor line may replace ErrorMsg's background. Use a
  # foreground-only accent that stays legible on the selection as well.
  if &background ==# 'light'
    highlight default VimrcInspectorError guifg=#b42333 ctermfg=DarkRed gui=bold cterm=bold
  else
    highlight default VimrcInspectorError guifg=#ff8585 ctermfg=LightRed gui=bold cterm=bold
  endif
enddef

def g:VimrcConfigureInspector()
  Highlights()
  augroup vimrc_inspector
    autocmd!
    autocmd ColorScheme * call Highlights()
    autocmd WinEnter,BufEnter,TabEnter,DirChanged * call Follow()
    autocmd User JTermVim9Ready call AutoOpen()
    autocmd BufWinEnter * call AutoOpen()
    autocmd WinClosed * call Closed(str2nr(expand('<amatch>')))
    autocmd BufLeave,WinLeave,TabLeave * call Leave()
    autocmd CursorMoved * if get(b:, 'vimrc_inspector', false) | call Preview() | endif
    autocmd WinResized,VimResized * call Resize()
    autocmd TextChanged,InsertLeave,BufWritePost,BufFilePost,QuickFixCmdPost * call Schedule()
    autocmd User SimpleCCDiagnosticsChanged,SimpleGitUpdate,SimpleGitHunksChanged,SimpleTreeSitterSymbolsChanged call Schedule()
    autocmd User SimpleResultsChanged,VimrcWorkbenchChanged,VimrcLargeFileChanged call Schedule()
    autocmd User SimpleRemoteConnected,SimpleRemoteWorkspaceChanged,SimpleRemoteDisconnected call Schedule()
  augroup END
  Schedule()
enddef

g:VimrcConfigureInspector()
