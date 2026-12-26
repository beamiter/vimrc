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

# Do not load a file, run filetype detection or use a filename as a fence
# info string. Unknown formats still get an ordinary fenced code block.
const LANGUAGES = {
  py: 'python', pyi: 'python', js: 'javascript', mjs: 'javascript', cjs: 'javascript',
  ts: 'typescript', mts: 'typescript', cts: 'typescript', jsx: 'jsx', tsx: 'tsx',
  rs: 'rust', go: 'go', java: 'java', kt: 'kotlin', swift: 'swift', cs: 'csharp',
  c: 'c', h: 'c', cc: 'cpp', cpp: 'cpp', cxx: 'cpp', hpp: 'cpp', hxx: 'cpp',
  rb: 'ruby', php: 'php', lua: 'lua', vim: 'vim', sh: 'sh', bash: 'bash', zsh: 'zsh',
  sql: 'sql', html: 'html', htm: 'html', css: 'css', scss: 'scss', vue: 'vue',
  md: 'markdown', markdown: 'markdown', yaml: 'yaml', yml: 'yaml', json: 'json',
  toml: 'toml', ini: 'ini', xml: 'xml', diff: 'diff', patch: 'diff',
}

# A filename can contain backticks too. Grow the marker only on rows
# containing a long enough run, keeping scratch space bounded by one row.
def Backticks(rows: list<string>, minimum: number): string
  var marker = repeat('`', minimum)
  for row in rows
    if stridx(row, marker) >= 0
      for run in split(row, '\m[^`]\+')
        if strlen(run) >= strlen(marker)
          marker = repeat('`', strlen(run) + 1)
        endif
      endfor
    endif
  endfor
  return marker
enddef

# Use the same checked snapshot as the preview. Never include a parent
# directory in text destined for a review, even for files outside cwd.
export def Markdown(path: string, lines: list<string>, first: number, last: number): string
  var name = fnamemodify(path, ':t')
  var label = name .. ':' .. first .. (last == first ? '' : '-' .. last)
  var tick = Backticks([label], 1)
  # CommonMark removes a single padding space at each end of a code span.
  var pad = name[0] ==# '`' || name[0] ==# ' ' ? ' ' : ''
  var heading = tick .. pad .. label .. pad .. tick
  var rows = lines[first - 1 : last - 1]
  var fence = Backticks(rows, 3)
  var language = get({makefile: 'makefile', dockerfile: 'dockerfile', 'cmakelists.txt': 'cmake'},
    tolower(name), get(LANGUAGES, tolower(fnamemodify(name, ':e')), ''))
  return heading .. "\n\n" .. fence .. language .. "\n" .. join(rows, "\n") .. "\n" .. fence .. "\n"
enddef
