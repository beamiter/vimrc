vim9script

# Keep closed-file history across configuration reloads, bounded and in memory.
if !exists('g:vimrc_closed_buffers')
  g:vimrc_closed_buffers = []
endif
if !exists('g:vimrc_closed_serial')
  g:vimrc_closed_serial = 0
endif

def FileBuffer(number: number): bool
  return index(['', 'acwrite'], getbufvar(number, '&buftype')) >= 0
enddef

# Only file navigation initiated by JVide restores a view. A global
# 'nostartofline' would also change G, page motions and linewise operators.
const terminal_views = !has('gui_running') && exists('*g:VimrcNativeIde')
    && exists('*g:VimrcTerminalHost') && !g:VimrcNativeIde() && !empty(g:VimrcTerminalHost())

def TrackView(): bool
  return terminal_views && get(g:, 'jvide_terminal_views', true) && empty(&buftype) && !empty(bufname())
      && !&previewwindow && !&diff && !&scrollbind && !&cursorbind && empty(win_gettype())
enddef

def RememberView()
  if !TrackView()
    return
  endif
  # A window's history dies with the split. Do not copy the view from
  # another split showing the same file, or keep a cache of source text.
  var views = get(w:, 'jvide_buffer_views', [])
  var number = bufnr()
  filter(views, (_, item) => item.buf != number)
  insert(views, {buf: number, tick: b:changedtick, view: winsaveview()})
  if len(views) > 32
    remove(views, 32, -1)
  endif
  w:jvide_buffer_views = views
enddef

def g:VimrcSavedBufferView(win: number, number: number): dict<number>
  if !terminal_views || !get(g:, 'jvide_terminal_views', true) || win_id2win(win) == 0
    return {}
  endif
  for item in getwinvar(win, 'jvide_buffer_views', [])
    if item.buf == number && item.tick == getbufvar(number, 'changedtick', -1)
      return copy(item.view)
    endif
  endfor
  return {}
enddef

def g:VimrcRestoreBufferView()
  if TrackView()
    var view = g:VimrcSavedBufferView(win_getid(), bufnr())
    if !empty(view)
      winrestview(view)
    endif
  endif
enddef

def Replacement(number: number): number
  var alternate = bufnr('#')
  if alternate > 0 && alternate != number && buflisted(alternate) && FileBuffer(alternate)
    return alternate
  endif
  for info in getbufinfo({buflisted: 1})
    if info.bufnr != number && FileBuffer(info.bufnr)
      return info.bufnr
    endif
  endfor
  var replacement = bufadd('')
  setbufvar(replacement, '&buflisted', 1)
  return replacement
enddef

def g:VimrcCloseBuffer(number: number = 0)
  var target = number > 0 ? number : bufnr()
  if !bufexists(target) || !buflisted(target)
    throw 'The requested buffer is no longer open'
  endif
  if get(getbufvar(target, 'vimrc_remote_write_state', {}), 'status', '') ==# 'pending'
    throw 'Remote write pending: wait for its acknowledgement before closing this buffer'
  endif
  if getbufvar(target, '&modified')
    throw 'Unsaved changes: save this buffer before closing it'
  endif
  if !FileBuffer(target)
    throw 'This buffer belongs to a plugin; close its window with :close'
  endif
  var origin = win_getid()
  var name = getbufinfo(target)[0].name
  g:vimrc_closed_serial += 1
  var entry: dict<any> = {name: name, buffer: target, serial: g:vimrc_closed_serial, view: {lnum: 1, col: 0}}
  var windows = win_findbuf(target)
  if index(windows, origin) >= 0
    entry.view = winsaveview()
  elseif !empty(windows)
    var position = getcurpos(windows[0])
    entry.view = {lnum: position[1], col: position[2] - 1}
  elseif terminal_views && get(g:, 'jvide_terminal_views', true)
    var saved = g:VimrcSavedBufferView(origin, target)
    if !empty(saved)
      entry.view = saved
    endif
  endif
  try
    # Switch each existing window before bdelete so Vim keeps split/tab geometry.
    for window in windows
      var replacement = Replacement(target)
      win_execute(window, 'keepalt keepjumps buffer ' .. replacement
          .. (terminal_views ? ' | call g:VimrcRestoreBufferView()' : ''))
    endfor
    if !empty(win_findbuf(target))
      throw 'A plugin kept the buffer visible; close was cancelled'
    endif
    execute 'bdelete ' .. target
    if !empty(name)
      filter(g:vimrc_closed_buffers, (_, closed) => closed.name !=# name)
      insert(g:vimrc_closed_buffers, entry)
      if len(g:vimrc_closed_buffers) > 20
        remove(g:vimrc_closed_buffers, 20, -1)
      endif
    endif
  finally
    win_gotoid(origin)
  endtry
enddef

def g:VimrcCanReopenBuffer(): bool
  return type(g:vimrc_closed_buffers) == v:t_list && !empty(g:vimrc_closed_buffers)
enddef

# bufnr(name) accepts patterns. Treat brackets in a filename literally.
def LoadedFile(path: string): number
  for info in getbufinfo({bufloaded: 1})
    if info.name ==# path
      return info.bufnr
    endif
  endfor
  return 0
enddef

# :tabedit continues its :edit even when a TabEnter hook redirects focus
# back to the source. Split first and only load a file in the new view.
def g:VimrcOpenFileTab(path: string)
  var existing = mapnew(getwininfo(), (_, w) => w.winid)
  var origin = win_getid()
  var source = bufnr()
  var target = LoadedFile(path)
  var tick = target > 0 ? getbufvar(target, 'changedtick') : 0
  tab split
  var opened = win_getid()
  try
    if index(existing, opened) >= 0 || bufnr() != source
      throw '标签页已切换，已取消打开'
    endif
    if target != LoadedFile(path) || (target > 0 && getbufvar(target, 'changedtick') != tick)
      throw '文件内容已变化，请重新预览'
    endif
    if target == 0
      if getftype(resolve(path)) !=# 'file' || !filereadable(path)
        throw '文件已不存在或无法读取'
      endif
      execute 'edit ' .. fnameescape(path)
    elseif target != source
      execute 'buffer ' .. target
    endif
    if win_getid() != opened || expand('%:p') !=# path
      throw '目标窗口或文件已变化，已取消定位'
    endif
  catch
    # Only remove a redundant, untouched copy of the source tab. Never
    # close a window populated or split by a user's autocommand.
    var added = filter(getwininfo(), (_, w) => index(existing, w.winid) < 0)
    if len(added) == 1 && added[0].bufnr == source && tabpagebuflist(added[0].tabnr) == [source]
        && get(get(getwininfo(origin), 0, {}), 'bufnr', 0) == source
      execute 'tabclose ' .. added[0].tabnr
    endif
    throw '打开标签页失败：' .. v:exception
  endtry
enddef

# A popup row is identified by its serial. A newer close or a pending
# remote read may have changed the order while the menu was visible.
def g:VimrcReopenBuffer(serial: number = 0, split: string = '')
  if !g:VimrcCanReopenBuffer()
    throw 'No recently closed file'
  endif
  var index = serial == 0 ? 0 : indexof(g:vimrc_closed_buffers, (_, item) => item.serial == serial)
  if index < 0
    throw 'This entry is no longer in the closed file history'
  endif
  var entry = g:vimrc_closed_buffers[index]
  if !empty(split) && (index(['vsplit', 'split', 'tabedit'], split) < 0 || !terminal_views
      || entry.name =~# '^remote://' || &diff || &scrollbind || &cursorbind || &previewwindow)
    throw '请在普通编辑窗口中使用分屏或标签页重开本地文件'
  endif
  if entry.name =~# '^remote://'
    # Arm before :edit so both synchronous and asynchronous transports can
    # acknowledge success. A failed/no-op BufReadCmd must not consume history.
    var target = bufadd(entry.name)
    setbufvar(target, 'vimrc_reopen_pending', deepcopy(entry))
    try
      execute 'edit ' .. fnameescape(entry.name)
      if empty(getbufvar(target, 'vimrc_reopen_pending', {})) && bufnr() == target
        winrestview(entry.view)
      endif
    catch
      setbufvar(target, 'vimrc_reopen_pending', {})
      throw v:exception
    endtry
    return
  endif
  # A file reopened elsewhere may have a new buffer number after :bwipeout.
  # Reuse its live view rather than reloading or rewinding unsaved text.
  var target = LoadedFile(entry.name)
  if target == 0 && (getftype(resolve(entry.name)) !=# 'file' || !filereadable(entry.name))
    throw 'The closed file is no longer available on disk'
  endif
  var live = terminal_views && target > 0 && buflisted(target)
  # A new split or tab shows the historical position independently of
  # the current cursor in any other view of this same live buffer.
  if split ==# 'tabedit'
    g:VimrcOpenFileTab(entry.name)
  elseif !empty(split)
    execute 'rightbelow ' .. split .. ' ' .. fnameescape(entry.name)
  elseif !live
    execute 'edit ' .. fnameescape(entry.name)
  elseif bufnr() != target
    var windows = filter(win_findbuf(target), (_, id) => win_id2win(id) > 0
      && empty(win_gettype(id)) && !getwinvar(id, '&previewwindow') && !getwinvar(id, '&diff'))
    if !empty(windows)
      win_gotoid(windows[0])
    else
      execute 'buffer ' .. target
      if bufnr() == target
        g:VimrcRestoreBufferView()
      endif
    endif
  endif
  if getbufinfo(bufnr())[0].name !=# entry.name
    throw 'The editor did not open the requested file'
  endif
  if !live || !empty(split)
    winrestview(entry.view)
  endif
  filter(g:vimrc_closed_buffers, (_, closed) => closed.serial != entry.serial)
enddef

def RestoreReopenView(number: number)
  if number <= 0 || !bufloaded(number)
    return
  endif
  var entry = getbufvar(number, 'vimrc_reopen_pending', {})
  if empty(entry) || getbufvar(number, '&modified') || getbufinfo(number)[0].name !=# entry.name
    return
  endif
  for window in win_findbuf(number)
    win_execute(window, 'call winrestview(' .. string(entry.view) .. ')')
  endfor
  filter(g:vimrc_closed_buffers, (_, closed) => get(closed, 'serial', -1) != entry.serial)
  setbufvar(number, 'vimrc_reopen_pending', {})
enddef

def RestoreRemoteReopen()
  var event: any = get(g:, 'simpleremote_event', {})
  var number: any = type(event) == v:t_dict ? get(event, 'bufnr', 0) : 0
  if type(number) == v:t_number
    RestoreReopenView(number)
  endif
enddef

augroup vimrc_buffer_history
  autocmd!
  autocmd User SimpleRemoteBufferRead call RestoreRemoteReopen()
  if terminal_views
    # BufWinLeave is skipped while another split still shows this buffer.
    autocmd BufLeave * call RememberView()
  endif
augroup END

command! VimrcCloseBuffer call g:VimrcCloseBuffer()
command! VimrcReopenBuffer call g:VimrcReopenBuffer()
