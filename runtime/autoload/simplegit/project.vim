vim9script

# A review is a sequence of independent asynchronous file diffs. Snapshot
# the index trailer Git writes (including for linked worktrees) to avoid
# mixing hunks from two different staging states on fast, same-size edits.
def Index(repo: string): list<any>
  var dir = repo .. '.git'
  if getftype(dir) ==# 'file'
    var marker = get(readfile(dir, '', 1), 0, '')
    if marker !~# '^gitdir: .'
      throw 'invalid worktree marker'
    endif
    var path = strpart(marker, 8)
    dir = path =~# '^/\|^\a:[/\\]' ? path : repo .. path
  endif
  var index = dir .. '/index'
  var size = getfsize(index)
  if getftype(index) !=# 'file' || size < 32
    throw 'Git index unavailable'
  endif
  return [index, size, getftime(index), readblob(index, size - 32, 32)]
enddef

def CheckFile(path: string): bool
  return getftype(path) ==# 'file' && resolve(path) ==# path && filereadable(path)
enddef

# Relative names come from status --porcelain=v2. A staged rename has a
# usable destination. An unmerged or deleted file has no safe jump target.
export def Prepare(state: dict<any>, entries: list<any>)
  var paths: dict<bool> = {}
  for entry in entries
    var name = entry.path
    if name ==# '' || name =~# '^/\|//\|\%(^\|/\)\.\.\=\%(/\|$\)'
      throw 'invalid repository-relative path'
    endif
    if entry.xy ==# 'buffer' || (entry.xy =~# '^[.MARC][.M]$'
        && (entry.xy[1] ==# 'M' || has_key(state.modified, name)))
      paths[name] = true
    endif
  endfor
  if len(paths) > 128
    throw 'more than 128 changed files'
  endif
  state.paths = sort(keys(paths))
  state.loaded = simplegit#grep#Buffers(state.repo, false)
  state.stamps = {}
  state.items = []
  state.left = 8 * 1024 * 1024
  state.index = empty(paths) ? [] : Index(state.repo)
enddef

# Capture raw bytes up to the per-review budget. Final validation compares
# Blobs directly, avoiding a second round of allocating, decoding and joining
# every line in every file on the UI thread. Never load new Vim buffers.
export def Next(state: dict<any>): dict<any>
  while !empty(state.paths)
    var name = remove(state.paths, 0)
    var path = state.repo .. name
    if !CheckFile(path)
      continue
    endif
    var size = getfsize(path)
    if size < 0 || size > state.left || size > 2 * 1024 * 1024
      throw 'review exceeds 2 MiB per file or 8 MiB total'
    endif
    state.left -= size
    var bytes = readblob(path, 0, size + 1)
    if len(bytes) != size
      throw 'file changed during review'
    endif
    if index(bytes, 0) >= 0
      continue
    endif
    var lines = readfile(path, '', 250001)
    if len(lines) > 250000
      throw 'more than 250000 lines in one file'
    endif
    state.stamps[name] = bytes
    state.name = name
    state.lines = max([1, len(lines)])
    var loaded = get(state.loaded, name, [])
    if !empty(loaded)
      if loaded[2] > 250000
        throw 'more than 250000 lines in one buffer'
      endif
      state.lines = loaded[2]
      if !has_key(state.modified, name)
        # A loaded but externally edited file could send the user to a
        # different line than Git's on-disk diff. Require a reload first.
        if getbufline(loaded[0], 1, '$') !=# (empty(lines) ? [''] : lines)
          throw 'loaded file differs from disk. Reload it before review'
        endif
      endif
    endif
    return {type: 'hunks', path: path}
  endwhile
  return {}
enddef

export def Verify(state: dict<any>)
  if empty(state.items)
    return
  endif
  if state.index !=# Index(state.repo)
    throw 'Git index changed during review'
  endif
  var loaded = simplegit#grep#Buffers(state.repo, false)
  for [name, stamp] in items(state.stamps)
    var path = state.repo .. name
    if get(loaded, name, []) !=# get(state.loaded, name, []) || !CheckFile(path)
        || getfsize(path) != len(stamp) || readblob(path, 0, len(stamp) + 1) !=# stamp
      throw 'file changed during review'
    endif
  endfor
enddef
