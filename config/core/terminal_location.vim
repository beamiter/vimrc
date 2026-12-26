vim9script

# Shared by the editor and read-only previews. Check the name and target
# again at copy time. A file may have been replaced by a link meanwhile.
export def Readable(path: string): bool
  if !g:VimrcTerminalPath(path) || !filereadable(path)
    return false
  endif
  try
    var target = resolve(path)
    return getftype(target) ==# 'file' && (path ==# target || g:VimrcTerminalPath(target))
  catch
    return false
  endtry
enddef

# A POSIX shell must receive a single literal file argument, even if Vim's
# 'shell' is set to csh or fish. Neither form runs a command or opens a file.
export def Copy(path: string, row: number, column: number, command: bool): string
  var point = printf('%d:%d', row, column)
  var value = command ? printf("jvide --tui --at %s -- '%s'", point, join(split(path, "'", true), "'\"'\"'"))
    : path .. ':' .. point
  return CopyText(value)
enddef

# Both paths infer a linewise register from a final newline.
export def CopyText(value: string): string
  if exists('*simpleclipboard#CopyText') || exists(':SimpleCopyYank') == 2
    if simpleclipboard#CopyText(value)
      return simpleclipboard#LastCopy().outcome
    endif
  else
    setreg('"', value)
  endif
  return 'register'
enddef
