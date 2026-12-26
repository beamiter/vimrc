vim9script

import '../core/terminal_location.vim' as Location

# Git's range refers to the worktree, not the current buffer. Even an
# unmodified buffer can lag behind a change made by another process.
export def Read(path: string): dict<any>
  if !g:VimrcLocalTerminal() || !Location.Readable(path)
    return {error: '改动块不可用', lines: []}
  endif
  var current = g:VimrcPreviewText(path)
  if !empty(current.error)
    return {error: '改动块不可用', lines: []}
  elseif current.buf > 0 && getbufvar(current.buf, '&modified')
    return {error: '有未保存的修改', lines: []}
  endif
  if current.buf > 0
    try
      if g:VimrcDiffFile(resolve(path)).text !=# current.lines
        return {error: '预览已变化', lines: []}
      endif
    catch
      return {error: '改动块不可用', lines: []}
    endtry
  endif
  return {error: '', lines: current.lines}
enddef

# The launcher normalizes each worktree line with one trailing LF.
# A pure deletion points at a neighbor for navigation only.
export def Check(lines: list<string>, first: number, count: number, digest: string): string
  if count == 0
    return '纯删除，无可选行'
  elseif first < 1 || count < 0 || count > len(lines) - first + 1
    return '改动块已越界'
  endif
  var text = join(lines[first - 1 : first + count - 2], "\n") .. "\n"
  return digest ==# strpart(sha256(text), 0, 16) ? '' : '改动块已变化'
enddef
