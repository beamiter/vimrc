vim9script

# Requested explicitly from the file tree or closed-file list. Never :edit,
# bufload, run a modeline, or fetch a remote projection just to inspect it.
const MAX_BYTES = 1024 * 1024
const MAX_ROWS = 20000
const LIMIT = '预览限 1 MiB、2 万行以内的普通文本'
const PRIVATE = '此文件不提供预览'

def Unavailable(message: string): dict<any>
  return {lines: [], buf: 0, error: message}
enddef

def g:VimrcPreviewText(path: string): dict<any>
  if !empty(get(g:, 'simpleremote_workspace', {})) || !empty(get(g:, 'vimrc_remote_workspace', {}))
      || get(g:, 'simpleremote_status', '') =~# '^connecting '
      || (exists('*g:SimpleRemoteIsVirtual') && g:SimpleRemoteIsVirtual())
      || path =~# '^\a[[:alnum:]+.-]*://' || fnamemodify(path, ':p') !=# path
      || !g:VimrcTerminalPath(path)
    return Unavailable(PRIVATE)
  endif
  try
    var resolved = resolve(path)
    if path !=# resolved && !g:VimrcTerminalPath(resolved)
      return Unavailable(PRIVATE)
    endif
    var lines: list<string> = []
    var buf = 0
    # A literal match is important for paths containing [brackets].
    for info in getbufinfo({bufloaded: 1})
      if info.name !=# path
        continue
      endif
      buf = info.bufnr
      if !empty(getbufvar(buf, '&buftype')) || !g:VimrcProjectBuffer(buf)
          || (exists('+key') && !empty(getbufvar(buf, '&key')))
        return Unavailable(PRIVATE)
      endif
      if info.linecount > MAX_ROWS
        return Unavailable(LIMIT)
      endif
      # Unsaved changes can make a small on-disk file much larger.
      var size = 0
      for first in range(1, info.linecount, 64)
        var part = getbufline(buf, first, first + 63)
        for text in part
          size += strlen(text) + 1
          if size > MAX_BYTES || strlen(text) > 16384
            return Unavailable(LIMIT)
          endif
        endfor
        extend(lines, part)
      endfor
      g:VimrcValidateDiffText(lines)
      break
    endfor
    if buf == 0
      if getftype(resolved) !=# 'file' || !filereadable(resolved)
        return Unavailable('文件已不存在或不可读')
      endif
      var bytes = getfsize(resolved)
      if bytes < 0 || bytes > MAX_BYTES
        return Unavailable(LIMIT)
      endif
      # The diff reader normalizes CRLF and removes only a leading BOM.
      # Plain readfile() also removes interior U+FEFF and shifts columns.
      lines = g:VimrcDiffFile(resolved).text
      if len(lines) > MAX_ROWS || indexof(lines, (_, text) => strlen(text) > 16384) >= 0
        return Unavailable(LIMIT)
      endif
    endif
    if stridx(get(lines, 0, ''), 'VimCrypt~') == 0
      return Unavailable(PRIVATE)
    endif
    return {lines: empty(lines) ? [''] : lines, buf: buf, error: ''}
  catch
    return Unavailable('无法预览，请选择可读的 UTF-8 文本')
  endtry
enddef
