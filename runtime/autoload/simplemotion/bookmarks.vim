vim9script

# Vim owns the line numbers. Keep only the buffer numbers, so navigating a
# handful of bookmarks need not scan every line, buffer or diagnostic sign.
const GROUP = 'simplemotion_bookmarks'
const SIGN = 'SimpleMotionBookmark'
var marked: dict<bool> = {}

def Forget(buf: number)
  if has_key(marked, buf)
    remove(marked, buf)
    sign_unplace(GROUP, {buffer: buf})
  endif
enddef

augroup SimpleMotionBookmarks
  autocmd!
  autocmd BufUnload * call Forget(str2nr(expand('<abuf>')))
augroup END

def LocalPath(buf: number): string
  var name = bufname(buf)
  if empty(name) || !bufloaded(buf) || !buflisted(buf)
      || getbufvar(buf, '&buftype') !=# '' || getbufvar(buf, '&binary')
      || getbufvar(buf, 'vimrc_large_file', 0) || !empty(getbufvar(buf, 'vimrc_remote', {}))
      || name =~# '^\a[[:alnum:]+.-]*://' || !empty(get(g:, 'simpleremote_workspace', {}))
      || !empty(get(g:, 'vimrc_remote_workspace', {}))
      || (exists('*g:SimpleRemoteIsVirtual') && g:SimpleRemoteIsVirtual())
    return ''
  endif
  return resolve(fnamemodify(name, ':p'))
enddef

def Project(path: string): string
  if exists('*g:VimrcProjectRoot')
    return g:VimrcProjectRoot(path, true)
  endif
  var parent = fnamemodify(path, ':h')
  var dir = parent
  while true
    if isdirectory(dir .. '/.git') || filereadable(dir .. '/.git')
        || isdirectory(dir .. '/.hg') || isdirectory(dir .. '/.svn')
      return dir
    endif
    var next = fnamemodify(dir, ':h')
    if next ==# dir
      return parent
    endif
    dir = next
  endwhile
  return ''
enddef

def Signs(buf: number, lnum: number = 0): list<dict<any>>
  var options: dict<any> = {group: GROUP}
  if lnum > 0
    options.lnum = lnum
  endif
  return get(get(sign_getplaced(buf, options), 0, {}), 'signs', [])
enddef

export def Toggle(): bool
  var buf = bufnr()
  if empty(LocalPath(buf))
    echo '[SimpleMotion] Bookmarks require a named local file'
    return false
  endif
  var row = line('.')
  var existing = Signs(buf, row)
  if !empty(existing)
    # Deleting intervening lines can bring two signs to the same line.
    for sign in existing
      sign_unplace(GROUP, {buffer: buf, id: sign.id})
    endfor
    if has_key(marked, buf) && empty(Signs(buf))
      remove(marked, buf)
    endif
    return true
  endif
  if empty(sign_getdefined(SIGN))
    sign_define(SIGN, {text: 'B', texthl: 'Special'})
  endif
  if sign_place(0, GROUP, SIGN, buf, {lnum: row, priority: 5}) <= 0
    return false
  endif
  marked[buf] = true
  return true
enddef

def Files(root: string): list<dict<any>>
  var dirs: dict<string> = {}
  var items: list<dict<any>> = []
  for key in keys(marked)
    var buf = str2nr(key)
    var path = LocalPath(buf)
    if empty(path)
      continue
    endif
    var dir = fnamemodify(path, ':h')
    if !has_key(dirs, dir)
      dirs[dir] = Project(path)
    endif
    if dirs[dir] ==# root
      add(items, {bufnr: buf, path: path})
    endif
  endfor
  sort(items, (a, b) => a.path ==# b.path ? 0 : a.path <# b.path ? -1 : 1)
  return items
enddef

def Open(item: dict<any>, mark: dict<any>, root: string): bool
  var tick = getbufvar(item.bufnr, 'changedtick')
  var win = win_getid()
  var switched = false
  if item.bufnr != bufnr()
    var split = bufwinid(item.bufnr)
    if split > 0
      win = split
      if !win_gotoid(win)
        return false
      endif
    elseif index(['wipe', 'delete', 'unload'], &bufhidden) >= 0
      echo '[SimpleMotion] Switching would unload the current buffer'
      return false
    else
      # No filename or source text enters Ex. Keep unsaved text with nohidden.
      try
        execute 'hide buffer ' .. item.bufnr
        switched = true
      catch
        echo '[SimpleMotion] Cannot switch to the bookmarked file'
        return false
      endtry
    endif
  endif
  # WinEnter and BufEnter handlers may replace the window, file or bookmark.
  if win_getid() != win || bufnr() != item.bufnr || b:changedtick != tick
      || LocalPath(bufnr()) !=# item.path || Project(item.path) !=# root
      || indexof(Signs(item.bufnr, mark.lnum), (_, sign) => sign.id == mark.id) < 0
    echo '[SimpleMotion] Bookmark changed during the jump'
    return false
  endif
  # :buffer already recorded the source. A second jump would return to
  # the destination's previous cursor instead of the invoking document.
  if !switched
    normal! m'
  endif
  cursor(mark.lnum, 1)
  normal! zv^
  return true
enddef

export def Move(backward: bool): bool
  var path = LocalPath(bufnr())
  if empty(path)
    echo '[SimpleMotion] Bookmarks require a named local file'
    return false
  endif
  var root = Project(path)
  # Native signs are already ordered by line. Try this file first,
  # without collecting signs or reading text in any other buffer.
  var here = Signs(bufnr())
  for mark in backward ? reverse(here) : here
    if backward ? mark.lnum < line('.') : mark.lnum > line('.')
      return Open({bufnr: bufnr(), path: path}, mark, root)
    endif
  endfor

  # Walk the sorted files once, wrapping past the last one. This buffer,
  # when marked, comes last so a one-file project also wraps correctly.
  var files = Files(root)
  if backward
    reverse(files)
  endif
  var start = indexof(files, (_, file) => backward ? file.path <# path : file.path ># path)
  for file in start > 0 ? files[start :] + files[: start - 1] : files
    var signs = Signs(file.bufnr)
    if !empty(signs)
      return Open(file, signs[backward ? -1 : 0], root)
    endif
  endfor
  echo '[SimpleMotion] No bookmarks in this project'
  return false
enddef

export def Export(location: bool = false): bool
  var path = LocalPath(bufnr())
  if empty(path)
    echo '[SimpleMotion] Bookmarks require a named local file'
    return false
  endif
  var root = Project(path)
  var rows: list<dict<any>> = []
  for item in Files(root)
    var previous = 0
    for mark in Signs(item.bufnr)
      if mark.lnum == previous
        continue
      endif
      previous = mark.lnum
      var text = getbufline(item.bufnr, mark.lnum)
      if !empty(text)
        add(rows, {bufnr: item.bufnr, lnum: mark.lnum, col: max([1, match(text[0], '\S') + 1]),
          text: strcharpart(text[0], 0, 500)})
      endif
    endfor
  endfor
  if empty(rows)
    echo '[SimpleMotion] No bookmarks in this project'
    return false
  endif
  var spec = {nr: '$', title: 'Project bookmarks', items: rows,
    context: {simplemotion: 'bookmarks', root: root}}
  if (location ? setloclist(0, [], ' ', spec) : setqflist([], ' ', spec)) != 0
    echo '[SimpleMotion] Could not publish bookmarks'
    return false
  endif
  try
    silent doautocmd <nomodeline> User SimpleResultsChanged
  catch
    # Publishing succeeded even if a redraw hook failed.
  endtry
  echo printf('[SimpleMotion] %d bookmarks in %s', len(rows), location ? 'location list' : 'quickfix')
  return true
enddef
