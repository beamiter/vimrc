vim9script

# Peek returns individual UTF-16 ranges. The replacement UI groups them by
# source line, so compute the result from the supplied edits, never by
# searching the line (or the project) for other occurrences of the needle.
const PREVIEW_BYTES = 4 * 1024 * 1024

def CheckHit(row: dict<any>, prefix: string, needle: string, units: number)
  if type(get(row, 'path', 0)) != v:t_string || stridx(row.path, prefix) != 0
      || strpart(row.path, strlen(prefix)) =~# '\(^\|/\)\(node_modules\|target\)/'
      || type(get(row, 'needle', 0)) != v:t_string || row.needle !=# needle
      || type(get(row, 'line_hash', 0)) != v:t_string || strlen(row.line_hash) != 64
    throw '请选择当前项目的文本匹配'
  endif
  for field in ['lnum', 'character', 'end_character', 'buf', 'tick', 'size', 'mtime']
    if type(get(row, field, '')) != v:t_number
      throw '缺少匹配范围或文件版本，请重新搜索'
    endif
  endfor
  if row.lnum < 1 || row.lnum >= 100000 || row.character < 0 || row.character >= 20000
      || row.end_character != row.character + units || row.buf < 0
      || (row.buf == 0 ? row.tick != -1 : row.tick < 0)
    throw '无效的文本匹配位置或版本'
  endif
  if row.size < 0 || row.mtime < 0
    throw '仅可替换磁盘上已有的可读写文件 ' .. row.path
  endif
enddef

export def Plan(root: string, needle: string, replacement: string, hits: list<dict<any>>): list<dict<any>>
  if empty(hits) || len(hits) > 512
    throw '请选择 1 至 512 处文本匹配'
  endif
  for word in [needle, replacement]
    if strlen(word) > 512 || stridx(word, "\n") >= 0 || stridx(word, "\r") >= 0
      throw '查找词和替换词均限单行 512 字节'
    endif
  endfor
  var loaded: dict<any> = {}
  for info in getbufinfo({bufloaded: 1})
    loaded[info.name] = info
  endfor
  var units = utf16idx(needle, strlen(needle), true)
  var versions: dict<any> = {}
  var groups: dict<any> = {}
  for hit in hits
    CheckHit(hit, root .. '/', needle, units)
    var path = hit.path
    var info = get(loaded, path, {})
    if hit.buf > 0
      if get(info, 'bufnr', 0) != hit.buf || info.changedtick != hit.tick
        throw '缓冲区已变化或关闭，请重新搜索 ' .. path
      endif
    elseif get(info, 'changed', false)
      throw '文件已有新修改，请重新搜索 ' .. path
    endif
    if !has_key(groups, path)
      if !empty(info)
        if !info.listed || !g:VimrcProjectBuffer(info.bufnr)
          throw '仅可替换本地可编辑的项目文件 ' .. path
        endif
        # Visiting a result may have loaded a previously unopened file.
        # The snapshot planner still requires this clean buffer to match disk.
        versions[path] = {buf: info.bufnr, tick: info.changedtick}
      endif
      if len(groups) >= 100
        throw '替换预览最多支持 100 个文件，请缩小筛选范围'
      endif
      groups[path] = {uri: path, edits: [], hits: []}
    endif
    add(groups[path].hits, hit)
    add(groups[path].edits, {line: hit.lnum - 1, end_line: hit.lnum - 1,
      character: hit.character, end_character: hit.end_character, new_text: replacement})
  endfor

  # Reuse the workspace edit planner for canonical paths, protected files,
  # UTF-16 boundaries, overlapping ranges and the aggregate byte/line limits.
  var rows: list<dict<any>> = []
  var bytes = 0
  for file in g:VimrcRenamePlan(root, {changes: values(groups)}, versions)
    var matches = sort(groups[file.path].hits, (a, b) => a.lnum == b.lnum
      ? a.character - b.character : a.lnum - b.lnum)
    var lnum = 0
    var hash = ''
    for hit in matches
      var before = file.before[hit.lnum - 1]
      var start = byteidxcomp(before, hit.character, true)
      if lnum != hit.lnum
        lnum = hit.lnum
        hash = sha256(before)
        var after = file.after[lnum - 1]
        bytes += strlen(before) + strlen(after)
        if bytes > PREVIEW_BYTES
          throw '替换预览超过 4 MiB，请缩小筛选范围'
        endif
        add(rows, {path: file.path, buf: file.buf, tick: file.tick, size: file.size,
          mtime: file.mtime, disk_hash: file.disk_hash, lnum: lnum, col: start + 1,
          before: before, after: after, count: 0})
      endif
      if hit.size != file.size || hit.mtime != file.mtime || hash !=# hit.line_hash
          || strpart(before, start, strlen(needle)) !=# needle
        throw printf('第 %d 行或文件版本已变化，请重新搜索 %s', lnum, file.path)
      endif
      rows[-1].count += 1
    endfor
  endfor
  return rows
enddef
