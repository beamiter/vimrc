vim9script

const MAX_BYTES = 5 * 1024 * 1024
const MAX_TOTAL = 16 * 1024 * 1024
const MAX_LINES = 100000
const MAX_COLUMN = 20000

def Base(root: string): string
  var base = substitute(root, '/\+$', '', '')
  if base !~# '^/[^/]' || !isdirectory(base) || resolve(base) !=# base
      || !empty(get(g:, 'simpleremote_workspace', {})) || !empty(get(g:, 'vimrc_remote_workspace', {}))
    throw '编辑预览需要本地项目目录'
  endif
  return base
enddef

def Path(prefix: string, uri: any): string
  if type(uri) != v:t_string || strlen(uri) > 12288
      || (uri !~# '^/' && (uri !~? '^file:///[^/]' || uri =~# '%00\|[?#]\|%\%(\x\x\)\@!'))
    throw '无效的文件地址'
  endif
  var path = uri =~# '^/' ? uri : simplecc#UriToPath(uri)
  if stridx(path, prefix) != 0 || strlen(path) >= 4096
      || path =~# '[[:cntrl:]]\|\%uFFFD\|//\|/\.\.\?/\|/\.\%(git\|hg\|svn\)/'
      || resolve(path) !=# path || getftype(path) !=# 'file'
      || !filereadable(path) || filewritable(path) != 1
    throw '仅支持项目内可读写且无符号链接的普通文件'
  endif
  return path
enddef

# Check text before converting any UTF-16 offsets. Vim also accepts invalid
# Unicode scalars which can survive a string -> codepoints -> string round trip.
def Validate(lines: list<string>, checked: list<string> = [])
  var bytes = 0
  if empty(lines) || len(lines) >= MAX_LINES
    throw '目标文件行数超限'
  endif
  for i in range(len(lines))
    var text = lines[i]
    bytes += strlen(text) + 1
    if bytes >= MAX_BYTES || strlen(text) >= MAX_COLUMN
      throw '文件过大或存在超长行'
    endif
    if i < len(checked) && text ==# checked[i]
      continue
    endif
    if stridx(text, "\r") >= 0 || stridx(text, "\n") >= 0
      throw '不支持二进制文件或混合行尾'
    endif
    if strlen(text) != strchars(text) || text !=# strtrans(text)
      var chars = str2list(text, true)
      var high = max(chars)
      # Only sequences headed by ED can encode a surrogate. Avoid visiting
      # every scalar via a Vim callback on each line containing an emoji.
      if list2str(chars, true) !=# text || high > 0x10ffff
          || (high >= 0xd800 && stridx(text, "\xed") >= 0
            && indexof(chars, (_, c) => c >= 0xd800 && c <= 0xdfff) >= 0)
        throw '编辑预览仅支持 UTF-8 文件'
      endif
    endif
  endfor
enddef

def Snapshot(path: string, info: dict<any>, versions: dict<any>, from_disk: bool = false): dict<any>
  var buf = get(info, 'bufnr', 0)
  var tick = get(info, 'changedtick', -1)
  var saved = get(versions, path, {})
  if type(saved) != v:t_dict || (buf == 0 ? has_key(versions, path)
      : get(saved, 'buf', 0) isnot buf || get(saved, 'tick', -1) isnot tick)
    throw '等待期间缓冲区已变化，请重新请求 ' .. path
  endif
  if buf > 0 && (info.linecount >= MAX_LINES || getbufvar(buf, '&buftype') !=# ''
      || getbufvar(buf, '&readonly') || !getbufvar(buf, '&modifiable')
      || getbufvar(buf, '&binary') || getbufvar(buf, '&undolevels') < 0
      || getbufvar(buf, 'vimrc_large_file', 0) || !empty(getbufvar(buf, 'vimrc_remote', {}))
      || index(['', 'utf-8'], getbufvar(buf, '&fileencoding')) < 0)
    throw '需要可编辑且启用撤销的本地 UTF-8 文件 ' .. path
  endif
  var mtime = getftime(path)
  var size = getfsize(path)
  if mtime < 0 || size < 0 || size >= MAX_BYTES
    throw '文件过大或无法读取 ' .. path
  endif
  # Hash and decode the same bytes. In binary mode Vim represents NUL by
  # an embedded newline and preserves the empty item after a final newline.
  var disk = readfile(path, 'b', MAX_LINES + 1)
  if getftime(path) != mtime || getfsize(path) != size || len(disk) > MAX_LINES
    throw '文件已变化或行数超限 ' .. path
  endif
  var hash = sha256(join(disk, "\n"))
  if disk[0] =~# '^\%uFEFF'
    disk[0] = strpart(disk[0], 3)
  endif
  var endings = len(disk) - 1
  if endings > 0 && empty(disk[-1])
    remove(disk, -1)
  endif
  if endings > 0 && disk[0] =~# '\r$'
    for i in range(endings)
      if disk[i] !~# '\r$'
        throw '不支持混合行尾 ' .. path
      endif
      disk[i] = strpart(disk[i], 0, strlen(disk[i]) - 1)
    endfor
  endif
  Validate(disk)
  var before = buf > 0 ? getbufline(buf, 1, '$') : disk
  if buf > 0 && before !=# disk
    if !info.changed
      throw '磁盘文件与缓冲区不一致，请重新载入 ' .. path
    endif
    Validate(before, disk)
  endif
  var file = {path: path, buf: buf, tick: tick, mtime: mtime, size: size, disk_hash: hash, before: before}
  if from_disk
    # Keep the exact bytes that were fingerprinted as the source of the proposal.
    file.after = disk
    file.count = 1
  endif
  return file
enddef

def Byte(lines: list<string>, row: any, units: any, document: bool): number
  if type(row) != v:t_number || row < 0 || row > len(lines)
      || type(units) != v:t_number || units < 0 || units >= MAX_COLUMN
      || (row == len(lines) && (!document || units != 0))
    throw '无效的文本编辑行列位置'
  endif
  if row == len(lines)
    return 0
  endif
  var pos = byteidxcomp(lines[row], units, true)
  if pos < 0 || utf16idx(lines[row], pos, true) != units
    throw '无效的 UTF-16 编辑位置'
  endif
  return pos
enddef

def Transform(file: dict<any>, edits: list<any>, document: bool, budget: dict<number> = {}): bool
  var lines: list<string> = file.before
  var offsets = [0]
  for text in lines
    add(offsets, offsets[-1] + strlen(text) + 1)
  endfor
  var ranges: list<dict<any>> = []
  var inserted = 0
  for edit in edits
    if type(edit) != v:t_dict || type(get(edit, 'new_text', 0)) != v:t_string
      throw '无效的文本编辑'
    endif
    var col = Byte(lines, get(edit, 'line', -1), get(edit, 'character', -1), document)
    var last = Byte(lines, get(edit, 'end_line', -1), get(edit, 'end_character', -1), document)
    inserted += strlen(edit.new_text)
    if inserted >= MAX_BYTES
      throw '插入内容过大'
    endif
    add(ranges, {start: offsets[edit.line] + col, stop: offsets[edit.end_line] + last,
      lnum: edit.line + 1, col: col + 1, text: substitute(edit.new_text, '\%#=2\r\n\ze\%C', "\n", 'g')})
  endfor
  # Stable sorting preserves the wire order of inserts at the same position.
  # All ranges refer to the original document, including multiline changes.
  sort(ranges, (a, b) => a.start - b.start)
  # For one open document SimpleCC sends a trailing LF even with 'noeol'.
  # Its virtual last line is addressable at UTF-16 column zero. Workspace
  # renames can also touch unopened files with no such synthetic newline.
  var source = join(lines, "\n") .. (document ? "\n" : '')
  var parts: list<string> = []
  var pos = 0
  file.count = 0
  for item in ranges
    if item.start < pos || item.stop < item.start
      throw '文本编辑范围重叠或起止顺序错误'
    endif
    if !document || strpart(source, item.start, item.stop - item.start) !=# item.text
      if file.count == 0
        file.lnum = item.lnum
        file.col = item.col
      endif
      file.count += 1
    endif
    add(parts, strpart(source, pos, item.start - pos))
    add(parts, item.text)
    pos = item.stop
  endfor
  add(parts, strpart(source, pos))
  var result = join(parts, '')
  # Vim stores EOL policy in options. Strip exactly the virtual LF, keeping
  # any extra blank lines introduced by an edit and never changing 'eol'.
  if document && result =~# '\n$'
    result = strpart(result, 0, strlen(result) - 1)
  endif
  if strlen(result) >= MAX_BYTES || count(result, "\n") >= MAX_LINES
    throw '编辑结果过大 ' .. file.path
  endif
  # A line can begin with a combining mark. A bare LF pattern in Vim can
  # then miss that separator, while \Z would consume the mark with it.
  file.after = split(result, '\%#=2\n\ze\%C', true)
  if lines ==# file.after
    return false
  endif
  if !empty(budget)
    budget.before -= strlen(source)
    budget.after -= strlen(result)
    budget.lines -= len(lines) + len(file.after)
    if min(budget) < 0
      throw '重命名内容总量超过 16 MiB 或预览总行数超过 50 万'
    endif
  endif
  Validate(file.after, lines)
  if document && file.lnum > min([len(lines), len(file.after)])
    file.lnum = min([len(lines), len(file.after)])
    file.col = strlen(lines[file.lnum - 1]) + 1
  endif
  return true
enddef

def g:VimrcDocumentSnapshot(root: string, buf: number, tick: number, from_disk: bool = false): dict<any>
  var info = get(getbufinfo(buf), 0, {})
  if buf <= 0 || !get(info, 'loaded', false) || info.bufnr != buf || info.changedtick != tick
    throw '缓冲区已变化或关闭，请重新请求'
  endif
  var path = Path(Base(root) .. '/', info.name)
  return Snapshot(path, info, {[path]: {buf: buf, tick: tick}}, from_disk)
enddef

def g:VimrcDiskRestorePlan(root: string, buf: number, tick: number): list<dict<any>>
  var file = g:VimrcDocumentSnapshot(root, buf, tick, true)
  return file.before ==# file.after ? [] : [file]
enddef

def g:VimrcRestorePlan(root: string, buf: number, tick: number, lines: list<string>): list<dict<any>>
  var file = g:VimrcDocumentSnapshot(root, buf, tick)
  if file.before ==# lines
    return []
  endif
  Validate(lines, file.before)
  return [extend(file, {after: lines, count: 1})]
enddef

def g:VimrcDocumentPlan(root: string, buf: number, tick: number, edits: list<any>): list<dict<any>>
  if len(edits) > 4096
    throw '单个文档不能超过 4096 项编辑'
  endif
  var file = g:VimrcDocumentSnapshot(root, buf, tick)
  return !empty(edits) && Transform(file, edits, true) ? [file] : []
enddef

def g:VimrcRenamePlan(root: string, edit: dict<any>, versions: dict<any>): list<dict<any>>
  var base = Base(root)
  # SimpleCC mirrors text operations into changes. Never fall back to that
  # projection when the ordered stream contains resource operations.
  var operations = get(edit, 'operations', [])
  var legacy = type(operations) == v:t_list && empty(operations)
  var groups = legacy ? get(edit, 'changes', []) : operations
  if type(groups) != v:t_list || empty(groups) || len(groups) > 100 || has_key(edit, 'documentChanges')
    throw '无效的重命名操作或超过 100 个文件'
  endif
  var targets: dict<any> = {}
  var total = 0
  for group in groups
    if type(group) != v:t_dict || type(get(group, 'kind', '')) != v:t_string
        || get(group, 'kind', legacy ? 'edit' : '') !=# 'edit'
      throw '重命名仅支持文本编辑，不能创建、移动或删除文件'
    endif
    var edits = get(group, 'edits', [])
    if type(edits) != v:t_list || empty(edits) || total + len(edits) > 4096
      throw '重命名编辑为空或超过 4096 项'
    endif
    var path = Path(base .. '/', get(group, 'uri', ''))
    if has_key(targets, path)
      throw '同一文件包含多组重命名操作，无法确认版本 ' .. path
    endif
    targets[path] = edits
    total += len(edits)
  endfor
  var loaded: dict<any> = {}
  for info in getbufinfo({bufloaded: 1})
    loaded[info.name] = info
  endfor
  var files: list<dict<any>> = []
  var budget = {before: MAX_TOTAL, after: MAX_TOTAL, lines: 500000}
  for path in sort(keys(targets))
    var file = Snapshot(path, get(loaded, path, {}), versions)
    if !Transform(file, targets[path], false, budget)
      throw '重命名没有变化 ' .. path
    endif
    add(files, file)
  endfor
  return files
enddef
