vim9script

const MAX_LINES = 100000
const MAX_COLUMN = 20000

def Local()
  if !g:VimrcLocalProjectSource(false)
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

def ValidRow(row: dict<any>): bool
  return type(get(row, 'path', 0)) == v:t_string && LocalPath(row.path)
    && Offset(get(row, 'lnum', -1), MAX_LINES + 1) && row.lnum > 0
    && Offset(get(row, 'character', -1), MAX_COLUMN)
enddef

def Readable(info: dict<any>): bool
  return info.linecount < MAX_LINES && getbufvar(info.bufnr, '&buftype') ==# ''
    && index(['', 'utf-8'], getbufvar(info.bufnr, '&fileencoding')) >= 0
    && g:VimrcProjectBuffer(info.bufnr)
enddef

def Disk(path: string, budget: dict<number> = {}): list<string>
  var size = getfsize(path)
  if size < 0 || size >= 5 * 1024 * 1024 || getftype(resolve(path)) !=# 'file' || !filereadable(path)
    return []
  endif
  if !empty(budget)
    if size > budget.bytes
      budget.limited = 1
      return []
    endif
    budget.bytes -= size
  endif
  # Early Vim 9.1 requires a return outside try/catch when compiling
  # the Quick Open action dispatcher.
  var lines: list<string>
  try
    lines = readfile(path, '', MAX_LINES)
  catch /^Vim\%((\a\+)\)\=:E484:/
    # The file may disappear between the size check and readfile().
    return []
  endtry
  return len(lines) >= MAX_LINES || match(lines, '\n') >= 0 ? [] : lines
enddef

# LSP locations may have just a start. Text search always has an exact
# range, which must still contain the requested bytes in the live source.
def Range(row: dict<any>, text: string): dict<number>
  var start = Byte(text, row.character)
  if start < 0
    return {}
  endif
  var stop = Offset(get(row, 'end_character', -1), MAX_COLUMN) ? Byte(text, row.end_character) : -1
  if has_key(row, 'needle') && (stop <= start || type(row.needle) != v:t_string
      || strpart(text, start, stop - start) !=# row.needle)
    return {}
  endif
  return stop > start ? {col: start + 1, length: stop - start} : {col: start + 1}
enddef

def g:VimrcPeekTarget(row: dict<any>, context: number = 6): dict<any>
  Local()
  if !ValidRow(row)
    throw '无效的符号位置'
  endif
  var path = row.path
  # getbufinfo(path) accepts partial names and wildcard patterns. A sibling
  # such as abc.txt must never shadow the literal path a[bc]c.txt.
  var loaded = getbufinfo({bufloaded: 1})
  var index = indexof(loaded, (_, b) => b.name ==# path)
  var radius = min([100, max([6, context])])
  var first = max([1, row.lnum - radius])
  var target = {path: path, lnum: row.lnum, first: first, buf: 0, tick: -1}
  if radius != 6
    target.context = radius
  endif
  var lines: list<string>
  if index >= 0
    var info = loaded[index]
    if !Readable(info)
      throw '无法预览特殊、非 UTF-8 或受保护的缓冲区'
    endif
    target.buf = info.bufnr
    target.tick = info.changedtick
    lines = getbufline(info.bufnr, first, row.lnum + radius)
  else
    var disk = Disk(path)
    if empty(disk)
      throw '文件不可读、过大或不含可预览的文本'
    endif
    target.hash = sha256(join(disk, "\n"))
    lines = disk[first - 1 : row.lnum + radius - 1]
  endif
  for text in lines
    if !ValidText(text)
      throw '无法预览超长行或非 UTF-8 文本'
    endif
  endfor
  var offset = row.lnum - first
  var found = offset < len(lines) ? Range(row, lines[offset]) : {}
  if empty(found)
    throw has_key(row, 'needle') ? '匹配已变化，请按 Ctrl-R 刷新' : '符号位置超出文件范围或位于字符中间'
  endif
  target.lines = lines
  return extend(target, found)
enddef

# Read one file at a time and retain only matched lines. Fill the original
# slots so interleaved files keep their result order and selected position.
def Collect(rows: list<dict<any>>, indices: list<number>, info: dict<any>,
    output: list<dict<any>>, budget: dict<number>)
  var path = rows[indices[0]].path
  var disk: list<string> = []
  if empty(info)
    disk = Disk(path, budget)
    if empty(disk)
      return
    endif
  elseif !Readable(info)
    return
  endif
  var lines: dict<any> = {}
  for i in indices
    var row = rows[i]
    var n = row.lnum
    if !has_key(lines, n)
      var line = empty(info) ? get(disk, n - 1, v:null) : get(getbufline(info.bufnr, n), 0, v:null)
      lines[n] = type(line) == v:t_string && ValidText(line) ? line : v:null
    endif
    var text = lines[n]
    if type(text) != v:t_string
      continue
    endif
    var found = Range(row, text)
    if empty(found)
      continue
    endif
    var item = {lnum: n, col: found.col, text: text}
    if empty(info)
      item.filename = path
    else
      item.bufnr = info.bufnr
    endif
    if has_key(found, 'length')
      item.end_lnum = n
      item.end_col = found.col + found.length
      item.user_data = {vimrc_grep: true, line: text, matches: [[found.col - 1, item.end_col - 1]]}
    endif
    output[i] = item
  endfor
enddef

def g:VimrcPeekExport(rows: list<dict<any>>, title: string, local: bool, selected: number = 0): number
  Local()
  var size = min([512, len(rows)])
  var output: list<dict<any>> = repeat([{}], size)
  var groups: dict<list<number>> = {}
  var paths: list<string> = []
  var budget = {bytes: 16 * 1024 * 1024, limited: size < len(rows) ? 1 : 0}
  for i in range(size)
    if !ValidRow(rows[i])
      continue
    endif
    var path = rows[i].path
    if !has_key(groups, path)
      if len(paths) >= 128
        budget.limited = 1
        continue
      endif
      add(paths, path)
      groups[path] = []
    endif
    add(groups[path], i)
  endfor
  var loaded: dict<dict<any>> = {}
  for info in getbufinfo({bufloaded: 1})
    if has_key(groups, info.name)
      loaded[info.name] = info
    endif
  endfor
  for path in paths
    Collect(rows, groups[path], get(loaded, path, {}), output, budget)
  endfor
  var idx = selected > 0 ? len(filter(output[0 : selected - 1], (_, item) => !empty(item))) + 1 : 1
  filter(output, (_, item) => !empty(item))
  var count = len(output)
  var limit = budget.limited ? '，达到导出上限，请缩小范围' : ''
  if count == 0
    g:VimrcWarn('没有可导出的位置，原列表未变' .. limit)
    return 0
  endif
  var skipped = len(rows) - count
  var target = {nr: '$', title: title, items: output, idx: min([idx, count]),
    context: {vimrc: 'peek', skipped: skipped, limited: !!budget.limited}}
  if (local ? setloclist(0, [], ' ', target) : setqflist([], ' ', target)) != 0
    g:VimrcWarn('无法创建结果列表')
    return 0
  endif
  g:VimrcResultsChanged()
  g:VimrcInfo(printf('已导出 %d 项%s%s，%s 查看', count, skipped > 0 ? printf('，跳过 %d 项', skipped) : '',
    limit, local ? ':lopen' : ':copen'))
  return count
enddef

# Hand off only exact spans from the source buffer. Other files stay in
# Peek, and a bad local hit must not silently shrink the user's edit set.
def g:VimrcPeekSelect(rows: list<dict<any>>, selected: number): bool
  if !exists('*simplemulti#SelectRanges') || !g:VimrcLocalProjectSource()
      || !&modifiable || &readonly || !Readable(getbufinfo(bufnr())[0])
    g:VimrcWarn('需要 SimpleMulti 和可编辑的本地源码')
    return false
  endif
  if !Offset(selected, len(rows)) || len(rows) > 512
    g:VimrcWarn('请先筛选并选择有效的预览结果')
    return false
  endif
  var path = getbufinfo(bufnr())[0].name
  var ranges: list<dict<any>> = []
  var preferred: dict<any> = {}
  var lines: dict<string> = {}
  for i in range(len(rows))
    var row = rows[i]
    if type(get(row, 'path', 0)) == v:t_string && row.path !=# path
      continue
    endif
    if !ValidRow(row) || row.lnum > line('$')
      g:VimrcWarn('匹配位置已变化，请按 Ctrl-R 刷新')
      return false
    endif
    if !has_key(lines, row.lnum)
      var text = getline(row.lnum)
      if !ValidText(text)
        g:VimrcWarn('无法选择超长行或非 UTF-8 文本')
        return false
      endif
      lines[row.lnum] = text
    endif
    var found = Range(row, lines[row.lnum])
    if !has_key(found, 'length')
      g:VimrcWarn('匹配已变化或缺少准确范围，请刷新或切换到文本搜索')
      return false
    endif
    var span = {lnum: row.lnum, col: found.col, length: found.length}
    add(ranges, span)
    if i == selected
      preferred = span
    endif
  endfor
  if empty(ranges)
    g:VimrcWarn('筛选结果中没有当前文件的匹配')
    return false
  endif
  if !call('simplemulti#SelectRanges', [ranges, preferred])
    g:VimrcWarn('选区重叠、字符边界无效或超出 SimpleMulti 选择上限')
    return false
  endif
  return true
enddef

def g:VimrcPeekJump(row: dict<any>, snapshot: dict<any>, split: bool)
  var radius = get(snapshot, 'context', 6)
  if !g:VimrcLocalSource() || g:VimrcPeekTarget(row, radius) !=# snapshot
    throw '目标文件已变化，请重新预览'
  endif
  if !split && snapshot.buf != bufnr() && index(['', 'hide'], &bufhidden) < 0
    throw '切换文件会卸载原缓冲区，请使用竖分跳转'
  endif
  if snapshot.buf == bufnr() && !split
    normal! m'
  elseif snapshot.buf > 0
    # :sbuffer can reuse another window or tab via 'switchbuf'. Ctrl-V
    # explicitly requests a new split next to the source.
    if split
      vsplit
    endif
    execute 'hide buffer ' .. snapshot.buf
  else
    execute (split ? 'vertical split ' : 'hide edit ') .. fnameescape(row.path)
  endif
  # Opening a file runs user callbacks. Do not apply a position to a
  # different buffer, or to text modified by an enter/read hook.
  var current = g:VimrcPeekTarget(row, radius)
  if bufnr() != current.buf || (snapshot.buf > 0 ? current !=# snapshot
      : sha256(join(getline(1, '$'), "\n")) !=# snapshot.hash)
    throw '打开时目标文件已变化，请重新预览'
  endif
  cursor(row.lnum, current.col)
  normal! zvzz
enddef
