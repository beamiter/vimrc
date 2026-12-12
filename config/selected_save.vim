vim9script

# A checked row owns one exact buffer version and disk image. File timestamps
# alone cannot distinguish two equal-size writes in the same second.
var busy = false
var writing: dict<any> = {}

def Disk(path: string): dict<any>
  if resolve(path) !=# path
    throw '路径包含符号链接，无法选择保存 ' .. path
  endif
  var kind = getftype(path)
  if empty(kind) && filewritable(fnamemodify(path, ':h')) == 2
    return {size: -1}
  endif
  if kind !=# 'file' || !filereadable(path) || filewritable(path) != 1
    throw '目标文件或目录不可读写 ' .. path
  endif
  var size = getfsize(path)
  if size < 0 || size >= 5 * 1024 * 1024
    throw '文件过大，无法核对磁盘内容 ' .. path
  endif
  var lines = readfile(path, 'b')
  if match(lines, '\n') >= 0
    throw '无法批量保存二进制文件 ' .. path
  endif
  return {size: size, mtime: getftime(path), hash: sha256(join(lines, "\n"))}
enddef

def SafeToHide(buf: number): bool
  return index(['', 'hide'], getbufvar(buf, '&bufhidden')) >= 0
enddef

def g:VimrcSaveCandidate(root: string, buf: number): dict<any>
  var info = get(getbufinfo(buf), 0, {})
  var path = get(info, 'name', '')
  if root !~# '^/' || root =~# '/$' || !isdirectory(root) || resolve(root) !=# root
      || stridx(path, root .. '/') != 0 || path =~# '[[:cntrl:]]'
      || !empty(get(g:, 'simpleremote_workspace', {}))
    throw '只允许保存当前本地项目内的文件 ' .. path
  endif
  if !info.loaded || !info.listed || !info.changed || !SafeToHide(buf)
      || getbufvar(buf, '&buftype') !=# '' || getbufvar(buf, '&readonly')
      || !getbufvar(buf, '&modifiable') || getbufvar(buf, 'vimrc_large_file', 0)
      || getbufvar(buf, '&binary') || !empty(getbufvar(buf, '&key'))
      || index(['', 'utf-8'], getbufvar(buf, '&fileencoding')) < 0
      || match(getbufline(buf, 1, '$'), '\n') >= 0
    throw '只允许保存已修改且未受保护的普通 UTF-8 文件 ' .. path
  endif
  var format = mapnew(['&filetype', '&fileformat', '&fileencoding', '&bomb',
    '&endofline', '&fixendofline'], (_, key) => getbufvar(buf, key))
  return {buf: buf, path: path, tick: info.changedtick, format: format, disk: Disk(path)}
enddef

def Check(root: string, item: dict<any>)
  var fresh = g:VimrcSaveCandidate(root, item.buf)
  if item.path !=# fresh.path || item.tick != fresh.tick || item.format !=# fresh.format
      || item.disk !=# fresh.disk
    throw '勾选后文件已变化，请刷新并重新勾选 ' .. fresh.path
  endif
enddef

# Formatting can defer the actual :write. Recheck the target after any
# earlier BufWritePre hooks, allowing the formatter to update buffer text.
def BeforeWrite()
  if bufnr() != writing.buf || !g:VimrcLocalSource() || expand('%:p') !=# writing.path
      || Disk(writing.path) !=# writing.disk
    throw '写入前磁盘文件已变化 ' .. writing.path
  endif
enddef

augroup vimrc_selected_save
  autocmd!
augroup END

# A BufWriteCmd may clear 'modified' without writing the expected bytes.
# Compare the actual payload, including CRLF, BOM and missing final newline.
def Verify(item: dict<any>): dict<any>
  if bufnr() != item.buf || expand('%:p') !=# item.path || &modified
    throw '未确认保存结果 ' .. item.path
  endif
  var disk = Disk(item.path)
  var eol = &fileformat ==# 'dos' ? "\r\n" : &fileformat ==# 'mac' ? "\r" : "\n"
  var text = (&bomb ? "\ufeff" : '') .. join(getline(1, '$'), eol)
  # A genuinely empty buffer writes zero text bytes, unlike a blank line.
  if (&endofline || &fixendofline) && !(line('$') == 1 && empty(getline(1)) && disk.size == strlen(text))
    text ..= eol
  endif
  if get(disk, 'hash', '') !=# sha256(text)
    setlocal modified
    throw '保存后磁盘内容与缓冲区不一致 ' .. item.path
  endif
  return disk
enddef

def SaveOne(item: dict<any>, timeout_ms: number): dict<any>
  var policy = g:VimrcSavePolicy()
  var result: dict<any> = {}
  var win = 0
  writing = item
  autocmd vimrc_selected_save BufWritePre <buffer> ++once call BeforeWrite()
  try
    if !empty(policy) && (get(policy, 'format', true) || get(policy, 'imports', false))
      # SimpleCC verifies the initiating window ID before every async edit or
      # write. Retire that ID on timeout even when saving the source itself.
      noautocmd win = popup_create(item.buf, {hidden: true})
      if win <= 0
        throw '无法隔离异步保存窗口'
      endif
      win_execute(win, printf('silent call setwinvar(win_getid(), "vimrc_save_result", g:VimrcSaveWait(%d))', timeout_ms))
      result = getwinvar(win, 'vimrc_save_result', {status: 'error', message: '保存窗口已变化'})
    else
      silent result = g:VimrcSaveWait(timeout_ms)
    endif
  finally
    autocmd! vimrc_selected_save
    writing = {}
    if win > 0
      noautocmd popup_close(win)
    endif
  endtry
  if result.status ==# 'pending'
    result.message = '保存请求尚未确认，请核对文件状态后再试'
  endif
  return result
enddef

def g:VimrcSaveSelected(root: string, candidates: list<dict<any>>, timeout_ms: number = 10000): dict<any>
  var result: dict<any> = {status: 'error', saved: [], message: ''}
  if busy || empty(candidates) || mode(1) =~# '^\([iR]\|ni\|c$\)'
      || !g:VimrcLocalSource() || !SafeToHide(bufnr())
      || g:VimrcProjectRoot('', true) !=# root
    result.message = '请从同一项目的普通文件保存已勾选的内容'
    return result
  endif
  var queue = deepcopy(candidates)
  var start = reltime()
  var origin = win_getid()
  var source = bufnr()
  var view = winsaveview()
  var target = source
  busy = true
  try
    # Reject stale or duplicate selections before writing the first file.
    var seen: dict<bool> = {}
    for item in queue
      Check(root, item)
      if has_key(seen, item.path)
        throw '重复勾选文件 ' .. item.path
      endif
      seen[item.path] = true
    endfor
    for item in queue
      target = item.buf
      if target != bufnr()
        execute 'keepalt keepjumps hide buffer ' .. target
      endif
      if win_getid() != origin || bufnr() != target || !g:VimrcLocalSource()
        throw '切换文件时窗口或缓冲区已变化'
      endif
      Check(root, item)
      var remaining = timeout_ms - float2nr(reltimefloat(reltime(start)) * 1000)
      if remaining <= 0
        result.status = 'pending'
        result.message = '选择保存已超时，后续文件未写入'
        break
      endif
      var response = SaveOne(item, remaining)
      if response.status !=# 'success'
        result.status = response.status
        result.message = item.path .. '  ' .. response.message
        break
      endif
      if win_getid() != origin
        throw '保存时窗口已变化'
      endif
      item.written = Verify(item)
      add(result.saved, target)
    endfor
    if len(result.saved) == len(queue)
      result.status = 'success'
    endif
  catch
    result.message = v:exception
  finally
    try
      # Don't replace a window or buffer taken over by a user hook.
      if win_getid() == origin && bufnr() == target && bufloaded(source) && SafeToHide(target)
        if source != target
          execute 'keepalt keepjumps hide buffer ' .. source
        endif
        if win_getid() == origin && bufnr() == source
          winrestview(view)
        endif
      endif
      if result.status ==# 'success'
        if win_getid() != origin || bufnr() != source
          throw '保存后原编辑窗口已变化'
        endif
        # Restoring the source window may itself run BufEnter hooks.
        for item in queue
          if !bufloaded(item.buf) || getbufvar(item.buf, '&modified')
              || getbufinfo(item.buf)[0].name !=# item.path || Disk(item.path) !=# item.written
            throw '批量保存期间文件再次发生变化 ' .. item.path
          endif
        endfor
      endif
    catch
      result.status = 'error'
      result.message = v:exception
    finally
      busy = false
    endtry
  endtry
  return result
enddef
