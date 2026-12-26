vim9script

import '../core/color_text.vim' as Color
import '../workbench/color_value.vim' as Value

export def Enabled(menu: dict<any>): bool
  return exists('*g:JVidePreviewColorsEnabled') && g:JVidePreviewColorsEnabled(menu.buf)
enddef

# Scan only the line under the marker and, on an explicit c/C, the lines
# leading to the next color. Never build a full-file list for a preview.
def Tokens(menu: dict<any>, row: number): list<dict<any>>
  var text = menu.lines[row - 1]
  var order = Color.Order()
  var cached = menu.color_line
  if !empty(cached) && cached.text ==# text && cached.order ==# order
    return cached.tokens
  endif
  if strlen(text) > 8192 || !Color.MayContain(text)
    return []
  endif
  var tokens = Color.Scan(text, order)
  menu.color_line = {text: text, order: order, tokens: tokens}
  return tokens
enddef

# Return an exact one-based file position, including for repeated values on
# one line. The first pass skips the current token. Wrap at most once.
# Yield between rows on sparse files or many malformed CSS functions.
# The immutable preview owns one line of cached tokens, including misses.
export def Next(menu: dict<any>, job: dict<any>): list<number>
  var start = reltime()
  var count = len(menu.lines)
  var direction = job.direction
  while job.step <= count
    var tokens = Tokens(menu, job.row)
    for i in range(len(tokens))
      var token = tokens[direction > 0 ? i : -1 - i]
      if job.step > 0 || (direction > 0 ? token.start >= menu.column : token.end < menu.column)
        return [job.row, token.start + 1]
      endif
    endfor
    job.row = (job.row - 1 + direction + count) % count + 1
    job.step += 1
    if reltimefloat(reltime(start)) >= 0.016
      break
    endif
  endwhile
  return []
enddef

export def Current(menu: dict<any>): dict<any>
  if !Enabled(menu) || has_key(menu, 'saved')
      || (menu.find.total == 0 && !empty(get(menu.find, 'query', '')))
    return {}
  endif
  var mark = menu.chip
  if !empty(mark) && mark.row == menu.lnum && mark.column == menu.column && mark.order ==# Color.Order()
    return mark
  endif
  for token in Tokens(menu, menu.lnum)
    if token.start < menu.column && token.end >= menu.column
      return {row: menu.lnum, column: menu.column, token: token,
        order: Color.Order(), format: index(Value.FORMATS, token.kind), value: token.text, copied: false}
    endif
  endfor
  return {}
enddef

export def Inspect(menu: dict<any>, action: string): bool
  var mark = Current(menu)
  if empty(mark)
    return false
  endif
  if action ==# 'y'
    Value.Copy(mark.value)
    mark.copied = true
  else
    mark.format = (mark.format + (action ==# 'f' ? 1 : 3)) % 4
    mark.value = Value.Output(mark.token, mark.token.rgba, mark.format, mark.order)
    mark.copied = false
  endif
  menu.chip = mark
  return true
enddef

export def Matches(menu: dict<any>): bool
  var mark = menu.chip
  var token = mark.token
  return exists(':JVideColor') == 2 && Color.Order() ==# mark.order
    && g:JVidePreviewColorsEnabled(bufnr()) && getline('.') ==# menu.lines[menu.lnum - 1]
    && strpart(getline('.'), token.start, token.end - token.start) ==# token.text
enddef
