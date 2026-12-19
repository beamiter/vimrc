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
