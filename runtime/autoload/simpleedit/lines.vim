vim9script

# Closed folds count as one visible unit, both inside a range and between
# it and its destination. :move and :copy take the line to insert after.
def Destination(first: number, last: number, direction: number, distance: number): number
  var at = direction < 0 ? first - 1 : last
  var remaining = distance
  var limit = line('$')
  while remaining > 0
    if direction < 0
      if at == 0
        break
      endif
      var top = foldclosed(at)
      at = (top < 0 ? at : top) - 1
    else
      if at == limit
        break
      endif
      at = max([at + 1, foldclosedend(at + 1)])
    endif
    remaining -= 1
  endwhile
  return at
enddef

# A batch targets physical rows. Keep contiguous blocks intact and clamp
# the entire move at the nearest buffer edge so the gaps stay unchanged.
def ShiftBlocks(rows: list<number>, direction: number, duplicate: bool,
    distance: number): list<number>
  if empty(rows)
    return []
  endif
  var edge = direction < 0 ? rows[0] - 1 : line('$') - rows[-1]
  var offset = direction * min([edge, distance])
  if !duplicate && offset == 0
    return []
  endif
  var blocks: list<list<number>> = []
  for row in rows
    if empty(blocks) || row > blocks[-1][1] + 1
      add(blocks, [row, row])
    else
      blocks[-1][1] = row
    endif
  endfor
  # Compute final positions in file order. Copies of earlier blocks
  # shift all later ones, even when the copy goes above its own source.
  var moved: list<number> = []
  var added = 0
  for [top, bottom] in blocks
    if duplicate
      var size = bottom - top + 1
      offset = added + (direction > 0 ? size : 0)
      added += size
    endif
    extend(moved, range(top + offset, bottom + offset))
  endfor
  # Move towards the free edge first. Copy from below so every pending
  # command still addresses its original source rows.
  if duplicate || direction > 0
    reverse(blocks)
  endif
  var action = duplicate ? 'copy' : 'move'
  var joined = false
  for [top, bottom] in blocks
    var destination = (direction < 0 ? top - 1 : bottom) + (duplicate ? 0 : offset)
    if joined
      undojoin
    endif
    execute $'silent keepjumps :{top},{bottom}{action} {destination}'
    joined = true
  endfor
  return moved
enddef

export def Shift(direction: number, duplicate: bool, first: number = 0,
    last: number = 0, argument: string = '', multi: bool = false)
  if !&l:modifiable || &l:readonly || (direction != 1 && direction != -1)
    return
  endif
  if argument !=# '' && argument !~# '^[1-9]\d*$'
    echo '[SimpleEdit] Use a positive line count'
    return
  endif
  var distance = duplicate ? 0 : argument ==# '' ? 1 : str2nr(argument)
  if multi
    if first != 0
      echo '[SimpleEdit] Choose a range or SimpleMulti selections'
    elseif !exists('*simplemulti#EditLines')
      echo '[SimpleEdit] Update SimpleMulti to edit selected lines'
    else
      simplemulti#EditLines((rows) => ShiftBlocks(rows, direction, duplicate, distance))
    endif
    return
  endif
  var kind = mode()
  var live = first == 0 && index(['v', 'V', "\<C-v>"], kind) >= 0
  var current = getpos('.')
  var anchor = live ? getpos('v') : current
  var top = first == 0 ? min([current[1], anchor[1]]) : first
  var bottom = first == 0 ? max([current[1], anchor[1]]) : last
  if top < 1 || bottom < top || bottom > line('$')
    return
  endif
  if foldclosed(top) > 0
    top = foldclosed(top)
  endif
  bottom = max([bottom, foldclosedend(bottom)])
  var destination = Destination(top, bottom, direction, distance)
  var size = bottom - top + 1
  var offset = direction < 0 ? destination + 1 - top : destination - bottom
  if duplicate
    offset = direction < 0 ? 0 : size
  elseif offset == 0
    return
  endif
  if live
    execute "normal! \<Esc>"
  endif
  # A single native line operation preserves marks, registers, indentation
  # and the undo boundary. No delete/put or automatic reindent is involved.
  var action = duplicate ? 'copy' : 'move'
  execute $'silent keepjumps :{top},{bottom}{action} {destination}'
  current[1] = min([bottom, max([top, current[1]])]) + offset
  if live
    anchor[1] += offset
    setpos('.', anchor)
    execute 'normal! ' .. kind
  endif
  setpos('.', current)
enddef

# Prefix an ASCII number with its significant length in unary. All such
# keys start between '/' and ':' and can be compared as ordinary strings.
# No conversion to a machine integer, including for very long identifiers.
def Digits(hit: list<string>): string
  var value = trim(hit[0], '0', 1)
  return '0' .. repeat('1', strlen(value)) .. '0' .. value
enddef

# Sort only distinct keys in Vim's native sort(). Within each key preserve
# original order even when sorting downwards (e.g. v02, v2, v002).
def Plan(rows: list<string>, operation: string, insensitive: bool,
    cursor: number, keys: list<string>): list<any>
  var buckets: dict<list<number>> = {}
  var order: list<string> = []
  var selected = cursor
  for [i, row] in items(rows)
    var key = empty(keys) ? row : keys[i]
    if insensitive
      key = tolower(key)
    endif
    if operation !=# 'unique'
      key = substitute(key, '\m[0-9]\+', Digits, 'g')
    endif
    if !has_key(buckets, key)
      buckets[key] = [i]
      add(order, key)
    elseif operation !=# 'unique'
      add(buckets[key], i)
    elseif cursor == i
      selected = buckets[key][0]
    endif
  endfor
  if operation !=# 'unique'
    sort(order)
    if operation ==# 'desc'
      reverse(order)
    endif
  endif
  var indices: list<number> = []
  for key in order
    extend(indices, buckets[key])
  endfor
  var target = cursor < 0 ? cursor : cursor >= len(rows)
    ? cursor + len(indices) - len(rows) : index(indices, selected)
  return [mapnew(indices, (_, i) => rows[i]), target, indices]
enddef

# Skip indentation and comment-only lines when aligning trailing comments.
# Positions are byte offsets, while padding is measured in display cells.
def Field(text: string, delimiter: string, start: number = match(text, '\S')): number
  if start == -1
    return -1
  endif
  var at = stridx(text, delimiter, start)
  return at > start ? at : -1
enddef

const MAX_ROWS = 10000
const MAX_BYTES = 1024 * 1024

def TooLarge(top: number, bottom: number): bool
  if bottom - top + 1 > MAX_ROWS || line2byte(bottom + 1) - line2byte(top) > MAX_BYTES
    echo '[SimpleEdit] Choose at most 10000 lines and 1 MiB'
    return true
  endif
  return false
enddef

# Default to the visible run with the same exact leading whitespace. Never
# infer a range across a blank line, a closed fold, or a change of indent.
def Run(row: number, delimiter: string, bounded: bool): list<number>
  var aligning = !empty(delimiter)
  if bounded && TooLarge(row, row)
    return []
  endif
  var text = getline(row)
  var start = match(text, '\S')
  if start < 0 || foldclosed(row) >= 0 || (aligning && Field(text, delimiter, start) < 0)
    return []
  endif
  var indent = strpart(text, 0, start)
  var ends: list<number> = []
  var limit = line('$')
  for step in [-1, 1]
    var at = row + step
    while at > 0 && at <= limit && foldclosed(at) < 0
      if bounded && TooLarge(at, at)
        return []
      endif
      var next = getline(at)
      if match(next, '\S') != start || strpart(next, 0, start) !=# indent
          || (aligning && Field(next, delimiter, start) < 0)
        break
      endif
      # Check the growing run only after its edge has matched. A non-peer
      # next to a full 10000-line run must not push it over the limit.
      if bounded && (step < 0 ? TooLarge(at, row) : TooLarge(ends[0], at))
        return []
      endif
      at += step
    endwhile
    # The last peer may introduce a nested block. Do not detach that
    # header from its body when inferring a range in Normal mode.
    if !aligning && step == 1 && at <= limit
        && indent(at) > indent(row) && getline(at) !~# '^\s*$'
      at -= 1
      if at == row
        return []
      endif
    endif
    add(ends, at - step)
  endfor
  return ends
enddef

def Bounds(first: number, last: number, live: bool, current: number,
    delimiter: string = '', by_field: bool = false): list<number>
  var bounded = by_field || !empty(delimiter)
  var anchor = live ? line('v') : current
  var top = first
  var bottom = last
  if live
    top = min([anchor, current])
    bottom = max([anchor, current])
  elseif first == 0
    var run = Run(current, delimiter, bounded)
    if empty(run)
      return []
    endif
    [top, bottom] = run
  endif
  if top < 1 || bottom <= top || bottom > line('$')
    return []
  endif
  if bounded && TooLarge(top, bottom)
    return []
  endif
  if first != 0 || live
    for row in range(top, bottom)
      if foldclosed(row) >= 0
        echo '[SimpleEdit] Open the folds in this range first'
        return []
      endif
    endfor
  endif
  return [top, bottom]
enddef

# Read the same one-based field on every line. A literal separator preserves
# empty cells. The default collapses whitespace and ignores indentation.
def FieldKeys(rows: list<string>, option: string, row: number, col: number): list<string>
  var args = split(option, '\m\s\+')
  var column = 0
  if empty(args)
    if row < 0 || row >= len(rows) || match(rows[row], '\S', col) != col
      echo '[SimpleEdit] Place the cursor on a field or specify its number'
      return []
    endif
    # col is a byte offset. Include the entire word, even on its first byte.
    var prefix = strpart(rows[row], 0, matchend(rows[row], '\m\S\+', col))
    column = len(split(prefix, '\m\s\+'))
  elseif len(args) > 2 || args[0] !~# '^[1-9]\d*$'
    echo '[SimpleEdit] Use a positive field number and an optional delimiter'
    return []
  else
    column = str2nr(args[0])
  endif
  var delimiter = get(args, 1, '')
  if strlen(delimiter) > 128 || delimiter =~# '\m[[:cntrl:]]'
    echo '[SimpleEdit] Use a literal delimiter up to 128 bytes or <Tab>'
    return []
  endif
  if delimiter ==# '<Tab>'
    delimiter = "\t"
  endif
  if column > MAX_BYTES + 1
    echo '[SimpleEdit] Field number exceeds the input size'
    return []
  endif
  var keys: list<string> = []
  for text in rows
    # Locate the requested field without allocating a list of every cell
    # on long lines. A literal separator advances by its full byte length.
    if empty(delimiter)
      var word = matchstr(text, '\m\%(^\|\s\)\zs\S\+', 0, column)
      if !empty(word)
        add(keys, word)
        continue
      endif
    elseif column > 32
      # stridx() checks the full string length on every call. Split once
      # for distant literal fields to avoid quadratic scans on dense rows.
      var fields = split(text, '\C\V' .. escape(delimiter, '\'), true)
      if len(fields) >= column
        add(keys, fields[column - 1])
        continue
      endif
    else
      var start = 0
      var field = 1
      while field < column
        var at = stridx(text, delimiter, start)
        if at < 0
          break
        endif
        start = at + strlen(delimiter)
        field += 1
      endwhile
      if field == column
        var stop = stridx(text, delimiter, start)
        add(keys, stop < 0 ? strpart(text, start) : strpart(text, start, stop - start))
        continue
      endif
    endif
    echo $'[SimpleEdit] Missing field {column} on one or more lines'
    return []
  endfor
  return keys
enddef

export def Order(operation: string, first: number = 0, last: number = 0,
    option: string = ''): bool
  var by_field = operation ==# 'field' || operation ==# 'field-desc'
  if !&l:modifiable || &l:readonly || (by_field ? &undolevels < 0
      : index(['sort', 'desc', 'unique'], operation) < 0)
    return false
  endif
  if !by_field && option !=# '' && option !=# 'i'
    echo '[SimpleEdit] Use i to ignore case or omit the argument'
    return false
  endif
  var origin = [win_getid(), bufnr(), b:changedtick]
  var view = winsaveview()
  var live = first == 0 && index(['v', 'V', "\<C-v>"], mode()) >= 0
  var bounds = Bounds(first, last, live, view.lnum, '', by_field)
  if empty(bounds)
    return false
  endif
  var [top, bottom] = bounds
  var backwards = live && line('v') > view.lnum
  var before = getline(top, bottom)
  var keys = by_field ? FieldKeys(before, option, view.lnum - top, view.col) : []
  if by_field && empty(keys)
    return false
  endif
  var action = operation ==# 'field-desc' ? 'desc' : operation
  var [after, target, indices] = Plan(before, action, option ==# 'i', view.lnum - top, keys)
  if after ==# before
    return false
  endif
  if live
    execute "normal! \<Esc>"
  endif
  if origin !=# [win_getid(), bufnr(), b:changedtick] || !&l:modifiable || &l:readonly
      || (by_field && &undolevels < 0)
    return false
  endif
  # Local named marks participate in Vim undo. Keep them with the same
  # record across the permutation, including ties. Global marks do not
  # participate in undo, so leave those anchored at their prior positions.
  var marks = by_field ? getmarklist(bufnr()) : []
  var end = top + len(after) - 1
  # Leave matching edges untouched so marks and text properties on
  # those rows survive. A pure deletion needs no preceding rewrite.
  var start = 0
  while start < len(after) && before[start] ==# after[start]
    start += 1
  endwhile
  var stop = len(after)
  while stop > start && before[stop - 1 + bottom - end] ==# after[stop - 1]
    stop -= 1
  endwhile
  if start < stop && setline(top + start, after[start : stop - 1]) != 0
    return false
  endif
  if end < bottom
    if start < stop
      undojoin
    endif
    deletebufline(bufnr(), top + stop, top + stop + bottom - end - 1)
  endif
  for mark in marks
    var pos = mark.pos
    if mark.mark =~# "^'[a-z]$" && pos[1] >= top && pos[1] <= bottom
      pos[1] = top + index(indices, pos[1] - top)
      setpos(mark.mark, pos)
    endif
  endfor
  # Follow the original occurrence, or the first surviving copy. A live
  # selection still covers the entire result, with its active end intact.
  view.lnum = top + target
  if live
    cursor(backwards ? end : top, 1)
    normal! V
    view.lnum = backwards ? top : end
  endif
  winrestview(view)
  return true
enddef

export def Align(first: number = 0, last: number = 0, argument: string = ''): bool
  if !&l:modifiable || &l:readonly || &undolevels < 0
    return false
  endif
  var delimiter = argument ==# '' ? '=' : argument ==# '<Tab>' ? "\t" : argument
  if strlen(delimiter) > 128 || (delimiter !=# "\t" && delimiter =~# '\m[[:space:][:cntrl:]]')
    echo '[SimpleEdit] Use a literal delimiter up to 128 bytes or <Tab>'
    return false
  endif
  var origin = [win_getid(), bufnr(), b:changedtick]
  var view = winsaveview()
  var live = first == 0 && index(['v', 'V', "\<C-v>"], mode()) >= 0
  var bounds = Bounds(first, last, live, view.lnum, delimiter)
  if empty(bounds)
    return false
  endif
  var [top, bottom] = bounds
  var backwards = live && line('v') > view.lnum
  var fields: list<list<number>> = []
  var target = 0
  var total = 0
  for row in range(top, bottom)
    var text = getline(row)
    var at = Field(text, delimiter)
    if at >= 0
      var width = strdisplaywidth(strpart(text, 0, at))
      add(fields, [row, at, width])
      target = max([target, width])
      total += width
    endif
  endfor
  var padding = len(fields) * target - total
  if padding == 0
    return false
  endif
  if target > 4096 || padding > MAX_BYTES
    echo '[SimpleEdit] Alignment exceeds 4096 columns or 1 MiB of padding'
    return false
  endif
  if live
    execute "normal! \<Esc>"
  endif
  if origin !=# [win_getid(), bufnr(), b:changedtick]
      || !&l:modifiable || &l:readonly || &undolevels < 0
    return false
  endif
  # Only touch rows that need padding. Skipped rows keep text properties.
  var joined = false
  for [row, at, width] in fields
    var extra = target - width
    if extra == 0
      continue
    endif
    var text = getline(row)
    if joined
      undojoin
    endif
    if setline(row, strpart(text, 0, at) .. repeat(' ', extra) .. strpart(text, at)) != 0
      return false
    endif
    joined = true
    if row == view.lnum && view.col >= at
      view.col += extra
      view.curswant = min([v:maxcol, view.curswant + extra])
    endif
  endfor
  if live
    cursor(backwards ? bottom : top, 1)
    normal! V
  endif
  winrestview(view)
  return true
enddef
