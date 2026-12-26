vim9script

if !has('textprop')
  finish
endif

import './color_paint.vim' as Paint
import '../workbench/color_picker.vim' as Picker

def g:JVideStopColors()
  Picker.Close()
  Paint.Stop()
enddef

command! JVideColor Picker.Open()
command! JVideColorToggle Paint.Toggle()
command! JVideColorRefresh Paint.Refresh()
if v:vim_did_enter
  Paint.Refresh()
endif
