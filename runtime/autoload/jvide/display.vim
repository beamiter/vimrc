vim9script

# Fit literal text before escaping it for a statusline. Measure display cells
# and keep each base character together with its combining marks.
export def Elide(text: string, width: number): string
  if width <= 0
    return ''
  endif
  var visible = strtrans(text)
  if strdisplaywidth(visible) <= width
    return visible
  endif
  var hint = strdisplaywidth('…') == 1 ? '…' : '~'
  var left = ''
  var right = ''
  var room = width - 1
  for ch in strcharpart(visible, 0, room / 2, 1)
    if strdisplaywidth(left .. ch) > room / 2
      break
    endif
    left ..= ch
  endfor
  room -= strdisplaywidth(left)
  var tail = strcharpart(visible, max([0, strchars(visible, 1) - room]), room, 1)
  for ch in reverse(split(tail, '\zs'))
    if strdisplaywidth(ch .. right) > room
      break
    endif
    right = ch .. right
  endfor
  return left .. hint .. right
enddef
