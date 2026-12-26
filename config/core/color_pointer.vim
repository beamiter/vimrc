vim9script

import './color_paint.vim' as Paint
import '../workbench/color_hover.vim' as Hover
import '../workbench/color_picker.vim' as Picker

# Observe Vim's own decoded events. Do not map LeftMouse or MouseMove:
# drag selection, the status line and native word selection own the press.
var active = false
var motion = false
var allowed = true
var suspended = false
var pending = -1
var target: dict<any> = {}
var pressed: dict<any> = {}

def Clear()
  if pending >= 0
    timer_stop(pending)
    pending = -1
  endif
  target = {}
  Hover.Close()
enddef

def Cancel()
  Clear()
  pressed = {}
enddef

def Enabled(): bool
  return !suspended && g:VimrcLocalTerminal() && get(g:, 'jvide_terminal_mouse', true)
    && get(g:, 'jvide_color_preview', true) && &mouse =~# '[an]' && &ttymouse ==# 'sgr'
enddef

def CanHover(): bool
  return allowed && has('balloon_eval_term') && get(g:, 'jvide_color_hover', true)
    && empty(&balloonexpr) && empty(maparg('<MouseMove>', 'n'))
enddef

# Vim pairs DECSET 1003 with its own terminal suspend, shell and exit
# handling. Leave the user's balloon options and motion mappings intact.
def Sync()
  # A drag can enter Visual before the terminal sends its last movement.
  # Don't renegotiate mouse reporting halfway through the gesture.
  var normal = mode(1) ==# 'n'
  var want = active && Enabled() && (normal || (motion && mode() ==# 'v')) && CanHover()
  if want && !&balloonevalterm
    noautocmd set balloonevalterm
    motion = true
  elseif !want && motion
    noautocmd set noballoonevalterm
    motion = false
  endif
enddef

def Configure()
  if has('balloon_eval_term')
    # The first paint can follow ~/.vimrc.local. Preserve even an
    # explicit "set noballoonevalterm", excluding our own cleanup on reload.
    var source = execute('verbose set balloonevalterm?')
    allowed = &balloonevalterm || (!get(g:, 'jvide_color_motion_opt_out', false)
      && (len(split(source, "\n")) == 1 || source =~# '/core/color_pointer\.vim\>'))
  endif
enddef

def Preference()
  motion = false
  # Interactive :set has no source location. Remember it across JVideReload.
  g:jvide_color_motion_opt_out = !&balloonevalterm
  allowed = &balloonevalterm
  Cancel()
enddef

def Hit(): dict<any>
  var mouse = getmousepos()
  var win = mouse.winid
  if win <= 0 || mouse.line <= 0 || mouse.column <= 0 || win_id2win(win) <= 0
      || !empty(win_gettype(win)) || getwinvar(win, '&diff') || getwinvar(win, '&previewwindow')
    return {}
  endif
  var hit = Paint.At(winbufnr(win), mouse.line, mouse.column)
  if empty(hit)
    return {}
  endif
  # Fold text belongs to the window and can even include the original
  # literal. A second split may still have the same source line unfolded.
  if getwinvar(win, '&foldenable')
    var fold = win == win_getid() ? foldclosed(mouse.line)
      : str2nr(trim(win_execute(win, printf('echo foldclosed(%d)', mouse.line))))
    if fold >= 0
      return {}
    endif
  endif
  # getmousepos() may clamp the gutter or space after EOL to a byte.
  # screenpos() also checks wrapping, tabs, horizontal scroll and CJK.
  var pos = screenpos(win, mouse.line, mouse.column)
  if pos.row != mouse.screenrow || pos.col != mouse.screencol
      || screenstring(pos.row, pos.col) !=# hit.token.text[mouse.column - hit.start - 1]
    return {}
  endif
  return extend(hit, {win: win, row: pos.row, col: pos.col, column: mouse.column})
enddef

def Ready(): bool
  return Enabled() && mode(1) ==# 'n' && v:count == 0 && empty(reg_recording()) && empty(reg_executing())
    && !pumvisible() && empty(popup_list())
enddef

def Reveal(timer: number)
  if pending != timer
    return
  endif
  pending = -1
  if Ready() && CanHover() && empty(state('moaxws')) && target ==# Hit()
    Hover.Show(target, Clickable())
  endif
enddef

def Move()
  if !empty(pressed)
    if pending >= 0
      return
    endif
    # A no-button report can follow a release outside the terminal.
    pressed = {}
  endif
  if !CanHover() || !Enabled()
    if !empty(target)
      Clear()
    endif
    Sync()
    return
  endif
  if Hover.Id() > 0 && getmousepos().winid == Hover.Id()
    # In a narrow split the next token may be underneath our own card.
    # Uncover it before checking its screen cell and source coordinates.
    Clear()
    redraw
  endif
  var hit = Hit()
  if !empty(hit) && !empty(target) && hit.win == target.win && hit.line == target.line
      && hit.start == target.start && hit.tick == target.tick && (pending >= 0 || Hover.Id() > 0)
    target = hit
    return
  endif
  Clear()
  if !empty(hit) && Ready()
    target = hit
    var delay = get(g:, 'jvide_color_hover_delay', 250)
    pending = timer_start(type(delay) == v:t_number ? max([60, min([1500, delay])]) : 250, Reveal)
  endif
enddef

def Clickable(): bool
  return get(g:, 'jvide_color_click', true) && empty(maparg('<LeftMouse>', 'n'))
    && (empty(maparg('<LeftRelease>', 'n')) || (exists('*g:VimrcFinderClicks') && g:VimrcFinderClicks()))
enddef

def Open(timer: number)
  if pending != timer
    return
  endif
  pending = -1
  var hit = pressed
  pressed = {}
  if !empty(hit) && Ready() && Clickable() && win_getid() == hit.win && line('.') == hit.line
      && col('.') == hit.column && hit ==# Hit()
    Picker.Open()
  endif
enddef

def Input()
  if v:char ==# "\<MouseMove>"
    Move()
    return
  elseif v:char ==# "\<CursorHold>" || v:char ==# "\<Ignore>"
    return
  endif
  if !empty(target)
    Clear()
  endif
  if v:char ==# "\<LeftMouse>" && get(v:event, 'typed', false) && getcharmod() == 0
    Cancel()
    if Ready() && Clickable()
      pressed = Hit()
    endif
  elseif !empty(pressed)
    if v:char ==# "\<LeftRelease>" && getcharmod() == 0 && pending < 0
        && (get(v:event, 'typed', false) || get(v:event, 'typedchar', '') ==# "\<LeftRelease>")
      # Leave textlock and let Vim commit its release before opening.
      pending = timer_start(0, Open)
    else
      Cancel()
    endif
  endif
enddef

def Context()
  Cancel()
  Sync()
enddef

def Focus(lost: bool)
  suspended = lost
  Context()
enddef

def g:JVideColorPointer(visible: bool)
  if visible != active
    active = visible
    autocmd! jvide_color_input
    if active
      autocmd jvide_color_input KeyInputPre n call Input()
    endif
  endif
  if !active
    Cancel()
  endif
  Sync()
enddef

augroup jvide_color_input
  autocmd!
augroup END
augroup jvide_color_pointer
  autocmd!
  if v:vim_did_enter
    Configure()
  else
    autocmd VimEnter * ++once call Configure()
  endif
  autocmd ModeChanged * call Context()
  autocmd WinEnter,BufEnter * call Clear() | call Sync()
  autocmd TextChanged,VimResized,ColorScheme,CmdlineEnter * call Cancel()
  autocmd WinScrolled * call Clear()
  autocmd FocusLost,VimSuspend,VimLeavePre * call Focus(true)
  autocmd FocusGained,VimResume * call Focus(false)
  autocmd OptionSet mouse,ttymouse,balloonexpr call Context()
  autocmd OptionSet balloonevalterm call Preference()
augroup END
