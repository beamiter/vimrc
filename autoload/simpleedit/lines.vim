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
    cursor: number): list<any>
  var buckets: dict<list<number>> = {}
  var order: list<string> = []
  var selected = cursor
  for [i, row] in items(rows)
    var key = insensitive ? tolower(row) : row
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
  return [mapnew(indices, (_, i) => rows[i]), target]
enddef

# Default to the visible run with the same exact leading whitespace. Never
# infer a range across a blank line, a closed fold, or a change of indent.
def Run(row: number): list<number>
  var text = getline(row)
  if text =~# '^\s*$' || foldclosed(row) >= 0
    return []
  endif
  var indent = matchstr(text, '^\s*')
  var ends: list<number> = []
  var limit = line('$')
  for step in [-1, 1]
    var at = row + step
    while at > 0 && at <= limit && foldclosed(at) < 0
      var next = getline(at)
      if next =~# '^\s*$' || matchstr(next, '^\s*') !=# indent
        break
      endif
      at += step
    endwhile
    # The last peer may introduce a nested block. Do not detach that
    # header from its body when inferring a range in Normal mode.
    if step == 1 && at <= limit && indent(at) > indent(row) && getline(at) !~# '^\s*$'
      at -= 1
      if at == row
        return []
      endif
    endif
    add(ends, at - step)
  endfor
  return ends
enddef

export def Order(operation: string, first: number = 0, last: number = 0,
    option: string = ''): bool
  if !&l:modifiable || &l:readonly || index(['sort', 'desc', 'unique'], operation) < 0
    return false
  endif
  if option !=# '' && option !=# 'i'
    echo '[SimpleEdit] Use i to ignore case or omit the argument'
    return false
  endif
  var origin = [win_getid(), bufnr(), b:changedtick]
  var view = winsaveview()
  var live = first == 0 && index(['v', 'V', "\<C-v>"], mode()) >= 0
  var anchor = live ? line('v') : view.lnum
  var backwards = anchor > view.lnum
  var top = first
  var bottom = last
  if live
    top = min([anchor, view.lnum])
    bottom = max([anchor, view.lnum])
  elseif first == 0
    var run = Run(view.lnum)
    if empty(run)
      return false
    endif
    [top, bottom] = run
  endif
  if top < 1 || bottom <= top || bottom > line('$')
    return false
  endif
  if first != 0 || live
    for row in range(top, bottom)
      if foldclosed(row) >= 0
        echo '[SimpleEdit] Open the folds in this range first'
        return false
      endif
    endfor
  endif
  var before = getline(top, bottom)
  var [after, target] = Plan(before, operation, option ==# 'i', view.lnum - top)
  if after ==# before
    return false
  endif
  if live
    execute "normal! \<Esc>"
  endif
  if origin !=# [win_getid(), bufnr(), b:changedtick] || !&l:modifiable || &l:readonly
    return false
  endif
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
