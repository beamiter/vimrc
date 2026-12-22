vim9script

# A pending request owns a popup. Once both replies have arrived, a scratch
# split owns the immutable review. Neither UI is a source of edit data.
var panel: dict<any> = {}
const HEADER = 3

def g:VimrcRenameActive(): bool
  return !empty(panel)
enddef

def g:VimrcCanRenamePreview(): bool
  return empty(panel) && g:VimrcEditablePreview() && g:VimrcCanPeek() && !g:VimrcReplaceActive()
    && !g:VimrcDocumentActive()
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), expand('%:p'), &filetype, b:changedtick]
enddef

def StopTimer()
  if panel.timer >= 0
    timer_stop(panel.timer)
    panel.timer = -1
  endif
enddef

def g:VimrcCancelRename()
  if empty(panel)
    return
  endif
  StopTimer()
  var old = panel
  panel = {}
  if old.id > 0
    g:VimrcDismissPreview(old.id)
  elseif old.buf > 0 && bufexists(old.buf)
    execute 'silent keepalt bwipeout ' .. old.buf
    if Source() ==# old.source && line('.') == old.view.lnum && col('.') == old.view.col + 1
      winrestview(old.view)
    endif
  endif
enddef

def Close(id: number, _: any)
  if get(panel, 'id', 0) == id
    StopTimer()
    panel = {}
  endif
enddef

def Leave()
  if get(panel, 'id', 0) > 0
    g:VimrcCancelRename()
  endif
enddef

def Forget()
  panel = {}
enddef

def CheckSource(pending: bool)
  if panel.source !=# Source() || !g:VimrcEditablePreview() || panel.root !=# g:VimrcProjectRoot('', true)
      || (pending && (line('.') != panel.view.lnum || col('.') != panel.view.col + 1))
    throw '源文件、窗口或光标已变化，请重新预览重命名'
  endif
enddef

def Excerpt(file: dict<any>): string
  # The first edit starts at the same byte in both snapshots. Keep the
  # surrounding call or declaration legible even when the line is long.
  var text = file.after[file.lnum - 1]
  var left = strpart(text, 0, file.col - 1)
  var context = strchars(left) > 24 ? '…' .. strcharpart(left, strchars(left) - 24) : left
  return trim(substitute(context .. strcharpart(strpart(text, file.col - 1), 0, 100), '\t', ' ', 'g'))
enddef

def Render()
  var lines = [
    printf('重命名  %s  →  %s', strtrans(panel.old), strtrans(panel.name)),
    printf('%d 个文件  %d 处修改   %s', len(panel.files), panel.count, strtrans(fnamemodify(panel.root, ':~'))),
    panel.confirm ? 'Enter 确认整批应用到缓冲区，不写盘   Esc 返回审阅   q 取消'
      : 'Enter/d 查看差异   a 应用全部   e 改名   r 刷新   q 取消',
  ]
  for file in panel.files
    var dirty = file.buf > 0 && getbufvar(file.buf, '&modified')
    add(lines, printf('%4d 处  %s:%d:%d%s   │  %s', file.count, file.label, file.lnum, file.col,
      dirty ? '   · 已有未保存修改' : '', file.excerpt))
  endfor
  setlocal modifiable
  try
    setline(1, lines)
  finally
    setlocal nomodified nomodifiable
  endtry
enddef

def Compare()
  if empty(panel) || panel.buf != bufnr() || panel.confirm || line('.') <= HEADER
    return
  endif
  var file = get(panel.files, line('.') - HEADER - 1, {})
  if !empty(file)
    var label = printf('%d 处', file.count)
    g:VimrcShowDiff({text: file.before, side: '重命名前', label: label, name: file.label},
      {text: file.after, side: '重命名后', label: label, name: file.label},
      file.buf > 0 ? getbufvar(file.buf, '&tabstop') : panel.tabstop)
  endif
enddef

def Confirm(armed: bool)
  if armed == panel.confirm
    return
  endif
  if armed
    panel.row = line('.')
  endif
  panel.confirm = armed
  Render()
  if armed
    cursor(HEADER, 1)
    normal! zz
  else
    cursor(panel.row, 1)
  endif
enddef

def Escape()
  if panel.confirm
    Confirm(false)
  else
    g:VimrcCancelRename()
  endif
enddef

def Origin()
  var state = panel
  if win_id2win(state.source[0]) <= 0 || !win_gotoid(state.source[0]) || panel isnot state
    throw '原编辑窗口已关闭，请重新预览重命名'
  endif
  CheckSource(false)
enddef

def Enter()
  if !panel.confirm
    Compare()
    return
  endif
  var state = panel
  Confirm(false)
  try
    Origin()
    var count = g:VimrcApplyRename(state.root, state.files)
    g:VimrcCancelRename()
    g:VimrcBatchApplied(count)
  catch
    var reason = v:exception
    if panel is state && win_id2win(state.win) > 0
      win_gotoid(state.win)
    endif
    g:VimrcWarn(reason)
  endtry
enddef

def Retry(edit: bool)
  var state = panel
  try
    Origin()
    g:VimrcCancelRename()
    cursor(state.view.lnum, state.view.col + 1)
    g:VimrcRenamePreview(edit ? '' : state.name)
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Review(timer: number)
  if get(panel, 'timer', -1) != timer
    return
  endif
  panel.timer = -1
  try
    CheckSource(true)
    if mode() !=# 'n' && mode(1) !=# 'ce'
      throw '请回到普通模式重新预览重命名'
    endif
    var id = panel.id
    panel.id = 0
    g:VimrcDismissPreview(id)
    botright keepalt :10new
    panel.buf = bufnr()
    panel.win = win_getid()
    setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted nomodeline undolevels=-1
    setlocal filetype=vimrcrename
    setlocal nowrap nonumber norelativenumber nolist signcolumn=no nofoldenable cursorline
    b:vimrc_diff_list = {first: HEADER + 1, Show: Compare}
    autocmd BufWipeout <buffer> ++once call Forget()
    nnoremap <buffer> <silent> d <Cmd>call <SID>Compare()<CR>
    nnoremap <buffer> <silent> <CR> <Cmd>call <SID>Enter()<CR>
    nnoremap <buffer> <silent> a <Cmd>call <SID>Confirm(v:true)<CR>
    nnoremap <buffer> <silent> r <Cmd>call <SID>Retry(v:false)<CR>
    nnoremap <buffer> <silent> e <Cmd>call <SID>Retry(v:true)<CR>
    nnoremap <buffer> <silent> <Esc> <Cmd>call <SID>Escape()<CR>
    nnoremap <buffer> <silent> q <Cmd>VimrcRenameCancel<CR>
    matchadd('Title', '^重命名  .*')
    matchadd('WarningMsg', '已有未保存修改\|确认整批应用')
    matchadd('Number', '^ *\d\+ 处')
    matchadd('Comment', '   │  .*')
    panel.confirm = false
    Render()
    cursor(HEADER + 1, 1)
  catch
    var reason = v:exception
    g:VimrcCancelRename()
    g:VimrcWarn(reason)
  endtry
enddef

def Name(result: any): string
  if type(result) != v:t_dict
    throw '语言服务未找到可重命名的符号'
  endif
  var placeholder = get(result, 'placeholder', '')
  if type(placeholder) == v:t_string && !empty(placeholder)
    return placeholder
  endif
  if get(result, 'default_behavior', false)
    return expand('<cword>')
  endif
  var text = getline('.')
  var start = get(result, 'character', -1)
  var stop = get(result, 'end_character', -1)
  if get(result, 'line', -1) != line('.') - 1 || get(result, 'end_line', -1) != line('.') - 1
      || type(start) != v:t_number || type(stop) != v:t_number || start < 0 || stop <= start
    throw '语言服务返回的重命名范围无效'
  endif
  var first = byteidxcomp(text, start, true)
  var last = byteidxcomp(text, stop, true)
  if first < 0 || last < 0 || utf16idx(text, first, true) != start || utf16idx(text, last, true) != stop
    throw '重命名范围不是有效的 UTF-16 位置'
  endif
  return strpart(text, first, last - first)
enddef

def Prompt()
  var status = panel.stage ==# 'prepareRename' ? '正在确认符号…' : strtrans(panel.old)
  var hint = panel.stage ==# 'rename' ? '正在获取修改…' : panel.submitted ? '正在等待语言服务…'
    : 'Enter 预览   Ctrl-L 取原名   Ctrl-U 清空'
  var text = panel.name
  if !panel.submitted
    text = strcharpart(text, 0, panel.pos) .. '│' .. strcharpart(text, panel.pos)
  endif
  popup_settext(panel.id, [status .. '  →  ' .. text, hint .. '   Esc 取消'])
enddef

def Expire(timer: number)
  if get(panel, 'timer', -1) == timer
    g:VimrcCancelRename()
    g:VimrcWarn('重命名请求超时，请稍后重试')
  endif
enddef

def Send(kind: string)
  CheckSource(true)
  panel.stage = kind
  Prompt()
  var timeout = get(g:, 'vimrc_rename_timeout', 10000)
  panel.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 10000, Expire)
  g:VimrcRenameRequest(kind, panel.name, function(Receive, [panel.id, kind]))
enddef

def Submit()
  if empty(trim(panel.name))
    return
  endif
  panel.submitted = true
  if panel.stage ==# 'prepareRename'
    Prompt()
  elseif panel.name ==# panel.old
    panel.submitted = false
    Prompt()
    g:VimrcWarn('请使用不同的新名称')
  else
    Send('rename')
  endif
enddef

def Receive(id: number, kind: string, event: dict<any>)
  # Keep just the popup ID and phase in the callback retained by SimpleCC.
  # Late replies are consumed even after cancellation, timeout or reload.
  if get(panel, 'id', 0) != id || panel.stage !=# kind || panel.timer < 0
    return
  endif
  StopTimer()
  try
    CheckSource(true)
    if get(event, 'type', '') !=# kind || get(event, '_failed', false)
      var message = get(event, 'message', '无法确认语言服务的响应')
      throw '重命名失败  ' .. strtrans(strcharpart(type(message) == v:t_string ? message : 'SimpleCC', 0, 240))
    endif
    if kind ==# 'prepareRename'
      panel.old = Name(get(event, 'result', v:null))
      if panel.old =~# '[[:cntrl:]]' || strchars(panel.old) > 512
        throw '不支持此符号名称'
      endif
      panel.stage = 'input'
      if panel.submitted
        Submit()
      else
        Prompt()
      endif
      return
    endif
    if type(get(event, 'edit', 0)) != v:t_dict
      throw '语言服务未返回重命名修改'
    endif
    panel.files = g:VimrcRenamePlan(panel.root, event.edit, panel.versions)
    panel.versions = {}
    panel.count = 0
    for file in panel.files
      file.label = strtrans(strpart(file.path, strlen(panel.root) + 1))
      file.excerpt = Excerpt(file)
      panel.count += file.count
    endfor
    panel.stage = 'review'
    # Leave the channel handler before opening a split and running hooks.
    panel.timer = timer_start(0, Review)
  catch
    var reason = v:exception
    g:VimrcCancelRename()
    g:VimrcWarn(reason)
  endtry
enddef

def Key(id: number, key: string): bool
  if key ==# "\<Esc>" || key ==# "\<C-C>"
    popup_close(id)
    return true
  endif
  if get(panel, 'id', 0) != id || panel.submitted
    return true
  endif
  var left = strcharpart(panel.name, 0, panel.pos)
  var right = strcharpart(panel.name, panel.pos)
  if key ==# "\<CR>" || key ==# "\<kEnter>"
    try
      Submit()
    catch
      var reason = v:exception
      g:VimrcCancelRename()
      g:VimrcWarn(reason)
    endtry
    return true
  elseif key ==# "\<C-L>" && !empty(panel.old)
    left = panel.old
    right = ''
  elseif key ==# "\<C-U>"
    left = ''
    right = ''
  elseif key ==# "\<C-W>"
    left = substitute(left, '\S*\s*$', '', '')
  elseif key ==# "\<BS>" || key ==# "\<C-H>"
    left = strcharpart(left, 0, max([0, panel.pos - 1]))
  elseif key ==# "\<Del>"
    right = strcharpart(right, 1)
  elseif key ==# "\<Left>" && panel.pos > 0
    right = strcharpart(left, panel.pos - 1) .. right
    left = strcharpart(left, 0, panel.pos - 1)
  elseif key ==# "\<Right>"
    left ..= strcharpart(right, 0, 1)
    right = strcharpart(right, 1)
  elseif key ==# "\<Home>" || key ==# "\<C-A>"
    left = ''
    right = panel.name
  elseif key ==# "\<End>" || key ==# "\<C-E>"
    left = panel.name
    right = ''
  elseif key =~# '^[[:print:]]$' && strchars(panel.name) < 512
    left ..= key
  else
    return true
  endif
  panel.name = left .. right
  panel.pos = strchars(left)
  Prompt()
  return true
enddef

def g:VimrcRenamePreview(name: string = ''): bool
  if !g:VimrcCanRenamePreview()
    g:VimrcWarn('请关闭已有预览，并在 SimpleCC 已就绪的本地可编辑源码中重命名')
    return false
  endif
  var path = expand('%:p')
  var root = g:VimrcProjectRoot('', true)
  if root ==# '/' || stridx(path, root .. '/') != 0 || resolve(path) !=# path
      || getftype(path) !=# 'file' || !filereadable(path) || filewritable(path) != 1
    g:VimrcWarn('重命名仅支持本地项目内可读写的普通文件')
    return false
  elseif name =~# '[[:cntrl:]]' || strchars(name) > 512 || (!empty(name) && empty(trim(name)))
    g:VimrcWarn('请输入不超过 512 个字符的单行名称')
    return false
  endif
  g:VimrcClosePeek()
  var versions: dict<any> = {}
  for info in getbufinfo({bufloaded: 1})
    if !empty(info.name) && getbufvar(info.bufnr, '&buftype') ==# ''
      versions[info.name] = {buf: info.bufnr, tick: info.changedtick}
    endif
  endfor
  panel = {source: Source(), root: root, versions: versions, view: winsaveview(), tabstop: &tabstop,
    id: 0, buf: 0, timer: -1, old: '', name: name, pos: strchars(name), submitted: !empty(name)}
  try
    var width = max([1, min([64, &columns - 6])])
    panel.id = popup_create([''], {
      minwidth: width, maxwidth: width, padding: [0, 1, 0, 1], border: [], zindex: 200,
      title: ' 符号重命名 ', mapping: false, filter: Key, callback: Close,
    })
    setwinvar(panel.id, 'vimrc_rename', true)
    Send('prepareRename')
    return !empty(panel)
  catch
    var reason = v:exception
    g:VimrcCancelRename()
    g:VimrcWarn(reason)
    return false
  endtry
enddef

command! -nargs=? VimrcRenamePreview call g:VimrcRenamePreview(<q-args>)
command! VimrcRenameCancel call g:VimrcCancelRename()

augroup vimrc_rename
  autocmd!
  autocmd VimResized,BufLeave,WinLeave * call Leave()
  autocmd User SimpleRemoteConnected,SimpleRemoteDisconnected,SimpleRemoteWorkspaceChanged call g:VimrcCancelRename()
augroup END
