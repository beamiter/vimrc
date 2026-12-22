vim9script

const MAX_LINES = 100000
const MAX_COLUMN = 20000

def Local()
  if !g:VimrcLocalSource(false) || !empty(get(g:, 'vimrc_remote_workspace', {}))
      || !empty(get(b:, 'vimrc_remote', {}))
    throw '符号预览仅支持本地文件'
  endif
enddef

def LocalPath(path: string): bool
  return path =~# '^/[^/]' && path !~# '[[:cntrl:]]\|/$\|/\.\.\?/'
    && strlen(path) < 4096
enddef

def Offset(value: any, bound: number): bool
  return type(value) == v:t_number && value >= 0 && value < bound
enddef

# Decode each distinct URI once. No filesystem probes or buffer creation
# until the user actually selects a location for preview.
def g:VimrcPeekLocations(locs: list<any>, root: string): dict<any>
  Local()
  var prefix = substitute(root, '/\+$', '', '') .. '/'
  var paths: dict<string> = {}
  var seen: dict<bool> = {}
  var rows: list<dict<any>> = []
  var skipped = 0
  var budget = 256 * 1024
  for i in range(min([2048, len(locs)]))
    var loc = locs[i]
    if type(loc) != v:t_dict || !Offset(get(loc, 'line', -1), MAX_LINES)
        || !Offset(get(loc, 'character', -1), MAX_COLUMN)
        || type(get(loc, 'uri', 0)) != v:t_string || strlen(loc.uri) > 12288
      skipped += 1
      continue
    endif
    var uri = loc.uri
    if !has_key(paths, uri)
      budget -= strlen(uri)
      if budget < 0
        break
      endif
      # SimpleCC also accepts already decoded absolute paths. Reject URI
      # authorities before decoding, as well as an encoded NUL (lost in Vim).
      var file = uri =~? '^file:///[^/]' && uri !~# '%00\|[?#]'
      paths[uri] = file ? simplecc#UriToPath(uri) : uri
    endif
    var path = paths[uri]
    if !LocalPath(path)
      skipped += 1
      continue
    endif
    var key = printf('%d:%d:%s', loc.line, loc.character, path)
    if has_key(seen, key)
      continue
    endif
    seen[key] = true
    var row = {path: path, lnum: loc.line + 1, character: loc.character,
      label: stridx(path, prefix) == 0 ? strpart(path, strlen(prefix)) : path}
    if Offset(get(loc, 'end_line', -1), MAX_LINES) && loc.end_line == loc.line
        && Offset(get(loc, 'end_character', -1), MAX_COLUMN) && loc.end_character > loc.character
      row.end_character = loc.end_character
    endif
    add(rows, row)
    if len(rows) == 512
      return {rows: rows, skipped: skipped, limited: i + 1 < len(locs)}
    endif
  endfor
  return {rows: rows, skipped: skipped, limited: budget < 0 || len(locs) > 2048}
enddef

# Count combining characters separately. byteidxcomp() rounds an offset
# inside a UTF-16 surrogate pair down, so also check the reverse mapping.
def Byte(text: string, units: number): number
  var index = byteidxcomp(text, units, true)
  return index >= 0 && utf16idx(text, index, true) == units ? index : -1
enddef

def ValidText(text: string): bool
  if strlen(text) >= MAX_COLUMN || stridx(text, "\n") >= 0
    return false
  endif
  # Vim can round-trip UTF-8 encoded surrogates and codepoints above the
  # Unicode maximum. Neither is a valid source of UTF-16 offsets.
  var chars = str2list(text, true)
  var high = max(chars)
  return high <= 0x10ffff && list2str(chars, true) ==# text
    && (high < 0xd800 || indexof(chars, (_, c) => c >= 0xd800 && c <= 0xdfff) < 0)
enddef

def g:VimrcPeekTarget(row: dict<any>): dict<any>
  Local()
  var path = row.path
  if !LocalPath(path) || !Offset(row.lnum - 1, MAX_LINES) || !Offset(row.character, MAX_COLUMN)
    throw '无效的符号位置'
  endif
  # getbufinfo(path) accepts partial names and wildcard patterns. A sibling
  # such as abc.txt must never shadow the literal path a[bc]c.txt.
  var loaded = getbufinfo({bufloaded: 1})
  var index = indexof(loaded, (_, b) => b.name ==# path)
  var first = max([1, row.lnum - 6])
  var target = {path: path, lnum: row.lnum, first: first, buf: 0, tick: -1}
  var lines: list<string>
  if index >= 0
    var info = loaded[index]
    var buf = info.bufnr
    if getbufvar(buf, '&buftype') !=# '' || getbufvar(buf, '&binary')
        || index(['', 'utf-8'], getbufvar(buf, '&fileencoding')) < 0
        || !empty(getbufvar(buf, 'vimrc_remote', {}))
        || info.linecount >= MAX_LINES || getbufvar(buf, 'vimrc_large_file', 0)
      throw '无法预览特殊、非 UTF-8 或受保护的缓冲区'
    endif
    target.buf = buf
    target.tick = info.changedtick
    lines = getbufline(buf, first, row.lnum + 6)
  else
    var size = getfsize(path)
    if size < 0 || size >= 5 * 1024 * 1024 || getftype(resolve(path)) !=# 'file' || !filereadable(path)
      throw '文件不可读或过大，无法预览'
    endif
    var disk = readfile(path, '', MAX_LINES)
    if len(disk) >= MAX_LINES || match(disk, '\n') >= 0
      throw '无法预览二进制文件或大文件'
    endif
    target.hash = sha256(join(disk, "\n"))
    lines = disk[first - 1 : row.lnum + 5]
  endif
  for text in lines
    if !ValidText(text)
      throw '无法预览超长行或非 UTF-8 文本'
    endif
  endfor
  var offset = row.lnum - first
  var start = offset < len(lines) ? Byte(lines[offset], row.character) : -1
  if start < 0
    throw '符号位置超出文件范围或位于字符中间'
  endif
  target.lines = lines
  target.col = start + 1
  if has_key(row, 'end_character')
    var stop = Byte(lines[offset], row.end_character)
    if stop > start
      target.length = stop - start
    endif
  endif
  return target
enddef

def g:VimrcPeekJump(row: dict<any>, snapshot: dict<any>, split: bool)
  if !g:VimrcLocalSource() || g:VimrcPeekTarget(row) !=# snapshot
    throw '目标文件已变化，请重新预览'
  endif
  if !split && snapshot.buf != bufnr() && index(['', 'hide'], &bufhidden) < 0
    throw '切换文件会卸载原缓冲区，请使用竖分跳转'
  endif
  if snapshot.buf == bufnr() && !split
    normal! m'
  elseif snapshot.buf > 0
    execute (split ? 'vertical sbuffer ' : 'hide buffer ') .. snapshot.buf
  else
    execute (split ? 'vertical split ' : 'hide edit ') .. fnameescape(row.path)
  endif
  # Opening a file runs user callbacks. Do not apply a position to a
  # different buffer, or to text modified by an enter/read hook.
  var current = g:VimrcPeekTarget(row)
  if bufnr() != current.buf || (snapshot.buf > 0 ? current !=# snapshot
      : sha256(join(getline(1, '$'), "\n")) !=# snapshot.hash)
    throw '打开时目标文件已变化，请重新预览'
  endif
  cursor(row.lnum, current.col)
  normal! zvzz
enddef
