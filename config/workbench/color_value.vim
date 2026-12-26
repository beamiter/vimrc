vim9script

import '../core/color_text.vim' as Color

export const FORMATS = ['#', '0x', 'rgb', 'hsl']

# Use the same spelling in the read-only preview and the editor picker.
# Returning to an unchanged token preserves short hex, case and CSS syntax.
export def Output(token: dict<any>, rgba: list<number>, index: number, order: string): string
  var same = FORMATS[index] ==# token.kind
  if same && rgba == token.rgba
    return token.text
  endif
  return Color.Format(rgba, FORMATS[index], same ? token.text : '', order)
enddef

export def Copy(value: string)
  # CopyText also sets the unnamed register without a desktop clipboard.
  if exists('*simpleclipboard#CopyText') || exists(':SimpleCopyYank') == 2
    simpleclipboard#CopyText(value)
  else
    setreg('"', value, 'v')
  endif
enddef
