vim9script

if !has('textprop')
  finish
endif

import './color_paint.vim' as Paint
import './color_swatches.vim' as Swatches
import '../workbench/color_picker.vim' as Picker

if g:VimrcLocalTerminal() && has('popupwin') && has('mouse_sgr') && exists('##KeyInputPre')
  execute 'source ' .. fnameescape(g:jvide_root .. '/config/core/color_pointer.vim')
endif

def g:JVidePreviewColorsEnabled(buf: number = 0): bool
  return Swatches.Enabled(buf)
enddef

def g:JVidePreviewSwatches(id: number, rows: list<dict<any>>, layer: string, buf: number = 0): bool
  return Swatches.Render(id, rows, layer, buf)
enddef

def g:JVideStopColors()
  Picker.Close()
  Paint.Stop()
  if exists('*g:JVideColorPointer')
    g:JVideColorPointer(false)
  endif
enddef

command! JVideColor Picker.Open()
command! JVideColorToggle Paint.Toggle()
command! JVideColorRefresh Paint.Refresh()
if v:vim_did_enter
  Paint.Refresh()
endif
