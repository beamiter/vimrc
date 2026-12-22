vim9script

# Native diff uses two separate buffers. Never put the user's document into
# diff mode or reload it to obtain the on-disk side of a comparison.
const MAX_BYTES = 5 * 1024 * 1024
const MAX_LINES = 100000

def g:VimrcValidateDiffText(lines: list<string>, checked: list<string> = [])
  var bytes = 0
  if len(lines) >= MAX_LINES
    throw '文件行数过多，无法对比'
  endif
  for i in range(len(lines))
    var text = lines[i]
    bytes += strlen(text) + 1
    if bytes >= MAX_BYTES || strlen(text) >= 20000
      throw '文件过大或存在超长行，无法对比'
    endif
    if i < len(checked) && text ==# checked[i]
      continue
    endif
    if stridx(text, "\n") >= 0
      throw '不支持二进制文件对比'
    endif
    # readfile(..., 'b') preserves malformed byte sequences. The round trip
    # catches both stray continuation bytes and overlong UTF-8 encodings.
    if strlen(text) != strchars(text) || text !=# strtrans(text)
      var chars = str2list(text, true)
      var high = max(chars)
      if list2str(chars, true) !=# text || high > 0x10ffff
          || (high >= 0xd800 && indexof(chars, (_, c) => c >= 0xd800 && c <= 0xdfff) >= 0)
        throw '仅支持 UTF-8 文件对比'
      endif
    endif
  endfor
enddef

# Bound the copy before requesting any lines. A small document can have
# a very large earlier version in a temporary undo window.
def g:VimrcDiffWindow(win: number, buf: number, checked: list<string> = []): list<string>
  if win <= 0 || buf <= 0 || winbufnr(win) != buf
    throw '对比窗口已变化'
  endif
  noautocmd var size = str2nr(trim(win_execute(win, "echo line2byte(line('$') + 1)")))
  if size == 0 || size >= MAX_BYTES || getbufinfo(buf)[0].linecount >= MAX_LINES
    throw '文件过大，无法对比'
  endif
  var text = getbufline(buf, 1, '$')
  g:VimrcValidateDiffText(text, checked)
  return text
enddef

def Label(format: string, bom: bool, eol: bool): string
  return get({unix: 'LF', dos: 'CRLF', mac: 'CR'}, format, format)
    .. (bom ? ' BOM' : '') .. (eol ? '' : ' 无末尾换行')
enddef

def g:VimrcDiffFile(path: string, mac: bool = false): dict<any>
  var kind = getftype(path)
  if empty(kind)
    return {text: [''], label: '尚未创建'}
  endif
  if kind !=# 'file' || !filereadable(path) || getfsize(path) >= MAX_BYTES
    throw '需要可读且未受大文件保护的本地普通文件'
  endif
  var lines = readfile(path, 'b', MAX_LINES + 1)
  var bom = lines[0] =~# '^\%uFEFF'
  if bom
    lines[0] = strpart(lines[0], 3)
  endif
  var format = 'unix'
  if mac && len(lines) == 1 && stridx(lines[0], "\r") >= 0
    lines = split(lines[0], "\r", true)
    format = 'mac'
  endif
  var eol = len(lines) > 1 && empty(lines[-1])
  if eol
    remove(lines, -1)
  endif
  if format ==# 'unix' && (eol || len(lines) > 1)
    var endings = eol ? lines : lines[: -2]
    if match(endings, '\r$') >= 0
      if indexof(endings, (_, text) => text !~# '\r$') < 0
        format = 'dos'
        for i in range(len(endings))
          lines[i] = strpart(lines[i], 0, strlen(lines[i]) - 1)
        endfor
      else
        format = '混合行尾'
      endif
    endif
  endif
  g:VimrcValidateDiffText(lines)
  return {text: lines, label: Label(format, bom, eol)}
enddef

def Snapshot(data: dict<any>, origin: dict<any>, pair: number)
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted nomodeline undolevels=-1
  setlocal filetype=vimrcdiskdiff number norelativenumber nolist signcolumn=no nowrap
  &l:tabstop = get(data, 'tabstop', origin.tabstop)
  if setline(1, data.text) != 0
    throw '无法创建对比快照'
  endif
  setlocal readonly nomodified nomodifiable
  b:vimrc_diff_pair = pair
  b:vimrc_diff_origin = origin
  b:vimrc_diff_label = data.side .. '  ' .. data.label
  b:vimrc_diff_side = data.side
  b:vimrc_diff_name = strtrans(data.name)
  # SimpleLine resets window-local statuslines when focus moves. Buffer-local
  # autocmds disappear with the snapshots. Paths are data, never format text.
  b:vimrc_diff_status = ' %{b:vimrc_diff_label}  %<%{b:vimrc_diff_name} %=%l/%L  q 返回 '
  if has_key(origin, 'first') && origin.last > origin.first
    b:vimrc_diff_status = ' %{b:vimrc_diff_label} %<%{b:vimrc_diff_name}%='
      .. printf(' %d/%d', origin.view.lnum - origin.first + 1, origin.last - origin.first + 1)
      .. (&columns >= 108 ? ' [f ]f  q ' : ' q')
    nnoremap <silent> <nowait> <buffer> [f <Cmd>call <SID>Step(-1)<CR>
    nnoremap <silent> <nowait> <buffer> ]f <Cmd>call <SID>Step(1)<CR>
  endif
  &l:statusline = b:vimrc_diff_status
  autocmd WinEnter,WinLeave,BufWinEnter,BufEnter <buffer> &l:statusline = b:vimrc_diff_status
  autocmd BufWinLeave <buffer> setlocal statusline<
  nnoremap <silent> <nowait> <buffer> q <Cmd>call g:VimrcCloseDiskDiff()<CR>
  nnoremap <silent> <nowait> <buffer> <Esc> <Cmd>call g:VimrcCloseDiskDiff()<CR>
  diffthis
enddef

# Travel within the exact list that opened this snapshot, including any
# active filter or confirmation subset. Never act on a refreshed list.
def Step(delta: number)
  var origin = b:vimrc_diff_origin
  var target = origin.view.lnum + delta
  if getbufvar(origin.buf, 'changedtick', -1) != origin.tick
      || get(get(getwininfo(origin.win), 0, {}), 'bufnr', 0) != origin.buf
    g:VimrcWarn('原审阅列表已变化，请重新打开对比')
    return
  endif
  if target < origin.first || target > origin.last
    g:VimrcInfo(delta < 0 ? '已经是第一项' : '已经是最后一项')
    return
  endif
  g:VimrcCloseDiskDiff()
  if win_getid() == origin.win && bufnr() == origin.buf && b:changedtick == origin.tick
      && exists('b:vimrc_diff_list')
    cursor(target, 1)
    b:vimrc_diff_list.Show()
  endif
enddef

def g:VimrcCloseDiskDiff()
  var pair = get(b:, 'vimrc_diff_pair', 0)
  if pair <= 0
    return
  endif
  var origin = b:vimrc_diff_origin
  var buffers = tabpagebuflist()
  var owned = filter(copy(buffers), (_, n) => getbufvar(n, 'vimrc_diff_pair', 0) == pair)
  if len(owned) == len(buffers) && tabpagenr('$') > 1
    tabclose
  else
    # A user may have added a separate editing window to the comparison tab.
    for n in uniq(sort(owned))
      if bufexists(n)
        execute 'silent keepalt bwipeout ' .. n
      endif
    endfor
  endif
  if win_getid() != origin.win && win_id2tabwin(origin.win)[0] > 0
    win_gotoid(origin.win)
  endif
  if win_getid() == origin.win && bufnr() == origin.buf && b:changedtick == origin.tick
      && line('.') == origin.view.lnum && col('.') == origin.view.col + 1
    winrestview(origin.view)
  endif
enddef

# Both disk and Git comparisons open the same independent pair. Callers
# supply decoded snapshots, never an Ex command or an editable file buffer.
def g:VimrcShowDiff(left: dict<any>, right: dict<any>, tabstop: number = &tabstop,
    vertical: bool = true): bool
  var origin = {win: win_getid(), buf: bufnr(), tick: b:changedtick, view: winsaveview(),
    tabstop: tabstop}
  if &buftype ==# 'nofile' && exists('b:vimrc_diff_list')
    origin.first = b:vimrc_diff_list.first
    origin.last = line('$')
  endif
  var created = false
  try
    # No normal-file lifecycle hooks should run for an unnamed duplicate.
    noautocmd keepalt keepjumps tabnew
    created = true
    var pair = win_getid()
    noautocmd Snapshot(left, origin, pair)
    if vertical
      noautocmd keepalt keepjumps rightbelow vertical new
    else
      noautocmd keepalt keepjumps rightbelow new
    endif
    noautocmd Snapshot(right, origin, pair)
    diffupdate
    # User diff options may collapse whitespace-only or case-only edits.
    # Never fold the only visible evidence in a proposed change.
    if left.text ==# right.text || &diffopt =~# '\<i\%(case\|white\|blank\)'
      setlocal nofoldenable
      win_execute(pair, 'setlocal nofoldenable')
    elseif diff_hlID(1, 1) == 0 && diff_filler(1) == 0
      silent! normal! ]c
    endif
    return true
  catch
    var reason = v:exception
    if created
      silent! noautocmd tabclose
      win_gotoid(origin.win)
    endif
    g:VimrcWarn(reason)
    return false
  endtry
enddef

def g:VimrcDiskDiff(buf: number = bufnr()): bool
  var info = get(getbufinfo(buf), 0, {})
  if empty(info) || !info.loaded || empty(info.name) || getbufvar(buf, '&buftype') !=# ''
      || bufname(buf) =~# '^\a[[:alnum:]+.-]*://' || !empty(get(g:, 'simpleremote_workspace', {}))
      || !empty(get(g:, 'vimrc_remote_workspace', {})) || get(g:, 'simpleremote_status', '') =~# '^connecting '
      || !g:VimrcProjectBuffer(buf) || info.linecount >= MAX_LINES
      || index(['', 'utf-8'], getbufvar(buf, '&fileencoding')) < 0
    g:VimrcWarn('磁盘对比需要未受大文件保护的本地 UTF-8 普通文件')
    return false
  endif
  try
    var format = getbufvar(buf, '&fileformat')
    var disk = g:VimrcDiffFile(info.name, format ==# 'mac')
    var current = {text: getbufline(buf, 1, '$'),
      label: Label(format, getbufvar(buf, '&bomb'), getbufvar(buf, '&endofline'))}
    g:VimrcValidateDiffText(current.text, disk.text)
    var name = fnamemodify(info.name, ':t')
    return g:VimrcShowDiff(extend(disk, {side: '磁盘', name: name}),
      extend(current, {side: '编辑区', name: name}), getbufvar(buf, '&tabstop'))
  catch
    g:VimrcWarn(v:exception)
    return false
  endtry
enddef

command! VimrcDiff call g:VimrcDiskDiff()
