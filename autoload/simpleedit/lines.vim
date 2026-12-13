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

export def Shift(direction: number, duplicate: bool, first: number = 0,
    last: number = 0, argument: string = '')
  if !&l:modifiable || &l:readonly || (direction != 1 && direction != -1)
    return
  endif
  if argument !=# '' && argument !~# '^[1-9]\d*$'
    echo '[SimpleEdit] Use a positive line count'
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
  var distance = duplicate ? 0 : argument ==# '' ? 1 : str2nr(argument)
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
