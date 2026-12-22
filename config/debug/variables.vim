vim9script

# Pins are names in a particular function, never expressions to evaluate.
# For a step-over comparison include the caller chain and thread as well.
# DAP frame IDs and object references expire on resume.
def PinKey(s: dict<any>, name: string): string
  var frame = s.frames[s.frame]
  return string([frame.file, frame.name, name])
enddef

def Context(s: dict<any>): string
  if empty(s.frames) || s.frame != 0 || empty(s.frames[0].file)
    return ''
  endif
  return string([s.thread, mapnew(s.frames, (i, f) => [f.file, f.name, i > 0 ? f.line : 0])])
enddef

export def BeforeNext(s: dict<any>): dict<any>
  var context = Context(s)
  if empty(context) || (s.waiting && empty(s.trail))
    return {}
  endif
  var previous: dict<any> = {}
  for row in (empty(s.trail) ? s.variables : s.trail[0].values)
    previous[row.name] = [row.type, row.value]
  endfor
  return {context: context, values: previous}
enddef

export def Compare(s: dict<any>, entries: list<dict<any>>)
  if empty(s.before) || !empty(s.trail) || s.frame != 0
    return
  endif
  if s.reason ==# 'step' && s.before.context ==# Context(s)
    for row in entries
      var last = get(s.before.values, row.name, [])
      if empty(last)
        row.added = true
      elseif last !=# [row.type, row.value]
        row.previous = last[1]
        row.old_type = last[0]
      endif
    endfor
  endif
  s.before = {}
enddef

export def Toggle(s: dict<any>, name: string)
  if empty(s.frames) || !empty(s.trail) || empty(name)
      || indexof(s.variables, (_, row) => row.name ==# name) < 0
    throw 'JVide: 请在当前栈帧的局部变量中选择名称'
  endif
  var id = PinKey(s, name)
  if has_key(s.pins, id)
    remove(s.pins, id)
  elseif len(s.pins) >= 24
    throw 'JVide: 每次调试最多固定 24 个变量'
  else
    s.pins[id] = true
  endif
enddef

export def Rows(s: dict<any>): list<dict<any>>
  var top: list<dict<any>> = []
  var rest: list<dict<any>> = []
  for value in s.variables
    var pin = empty(s.trail) && has_key(s.pins, PinKey(s, value.name))
    var label = (pin ? '★ ' : '') .. (value.ref > 0 ? '▸ ' : '  ') .. value.name .. ' = ' .. value.value
    var previous = has_key(value, 'previous')
    var added = get(value, 'added', false)
    add(pin ? top : rest, {left: label, name: value.name, ref: value.ref, data: value, pin: pin,
      changed: added || previous, right: added ? '+ 新增' : previous ? '← ' .. value.previous : value.type})
  endfor
  return top + rest
enddef

def Append(lines: list<dict<any>>, content: string, width: number)
  var current = ''
  var used = 0
  for glyph in split(content, '\zs')
    var cells = strwidth(glyph)
    if used + cells > width
      add(lines, {left: current, right: ''})
      current = ''
      used = 0
    endif
    current ..= glyph
    used += cells
  endfor
  add(lines, {left: current, right: ''})
enddef

# Reflow the bounded adapter text in Vim. No further debug requests are sent.
export def Detail(value: dict<any>, width: number): list<dict<any>>
  var lines: list<dict<any>> = []
  Append(lines, value.name .. '  ·  ' .. value.type, width)
  Append(lines, value.value, width)
  if has_key(value, 'previous')
    Append(lines, '上一步  ·  ' .. value.old_type, width)
    Append(lines, value.previous, width)
  endif
  return lines
enddef
