vim9script

# Terminals report motion, but stop sending it while the button is held
# still. Let Vim own the press, hit testing, selection and release. After
# a dwell at the edge, extend that same Visual selection by display row.
var timer = -1
var drag_command = false
const SID = str2nr(matchstr(expand('<SID>'), '\d\+'))

def Stop()
  if timer != -1
    timer_stop(timer)
    timer = -1
    if exists('##KeyInputPre')
      autocmd! jvide_terminal_drag KeyInputPre
    endif
  endif
  drag_command = false
enddef

def Keyboard()
  # A typed prefix (g, f, a count) can leave Visual mode and the mouse
  # position unchanged. Ignore the mapping result and our own normal! keys.
  if get(v:event, 'typed', false) && v:char !=# "\<LeftDrag>" && v:char !=# "\<LeftRelease>"
    Stop()
  endif
enddef

def Enabled(): bool
  return get(g:, 'jvide_terminal_drag', true) && get(g:, 'jvide_terminal_mouse', true)
      && &ttymouse ==# 'sgr' && (&mouse =~# 'a' || (&mouse =~# 'n' && &mouse =~# 'v'))
      && !g:VimrcNativeIde() && !empty(g:VimrcTerminalHost())
      && empty($TMUX) && empty($STY) && !has('gui_running')
enddef

def Eligible(): bool
  if !Enabled() || winnr('$') != 1 || winheight(0) < 3 || !empty(&buftype)
      || &previewwindow || &diff || &scrollbind || &cursorbind
      || !empty(reg_recording()) || !empty(reg_executing())
      || pumvisible() || (has('popupwin') && !empty(popup_list()))
    return false
  endif
  # A later plugin or filetype may have taken over part of the gesture.
  for m in ['n', 'x']
    if !empty(maparg('<LeftMouse>', m))
        || get(maparg('<LeftDrag>', m, false, true), 'sid', 0) != SID
        || get(maparg('<LeftRelease>', m, false, true), 'sid', 0) != SID
      return false
    endif
  endfor
  return true
enddef

def Step(id: number, win: number, row: number, col: number, down: bool)
  if timer != id
    return
  endif
  if mode(1) !=# 'v' || v:count != 0 || win_getid() != win || !empty(state('moaxws')) || !Eligible()
    Stop()
    return
  endif
  var point = getmousepos()
  if point.screenrow != row || point.screencol != col
    Stop()
    return
  endif
  var before = getpos('.')
  # Vim keeps curswant over tabs, wide characters and short/empty lines.
  # Never change scrolloff, move the anchor or feed keys to a future mode.
  if down
    silent keepjumps normal! gj
    # A partially visible wrapped line can keep its old topline until
    # the next real key. Bring a clipped continuation back into view.
    if &wrap && winline() > winheight(0)
      silent keepjumps normal! zb
    endif
  else
    silent keepjumps normal! gk
  endif
  if timer != id
    return
  elseif before != getpos('.')
    timer = timer_start(75, (next) => Step(next, win, row, col, down))
  else
    Stop()
  endif
enddef

def Drag(): string
  var point = getmousepos()
  var top = win_screenpos(0)[0]
  var down = point.screenrow >= top + winheight(0) - 1
  if (down || point.screenrow <= top) && Eligible()
    var win = win_getid()
    if timer != -1
      timer_stop(timer)
    elseif exists('##KeyInputPre')
      # Observe keys only for the lifetime of an edge drag.
      autocmd jvide_terminal_drag KeyInputPre v call Keyboard()
    endif
    timer = timer_start(300, (id) => Step(id, win, point.screenrow, point.screencol, down))
    drag_command = true
  else
    Stop()
  endif
  return "\<LeftDrag>"
enddef

def Release(): string
  Stop()
  return "\<LeftRelease>"
enddef

# Another command can keep Visual mode active (for example a cursor key).
# Timer callbacks use SafeStateAgain, leaving this for real input.
def Idle()
  if drag_command
    drag_command = false
  elseif timer != -1
    Stop()
  endif
enddef

def Install()
  if !Enabled()
    return
  endif
  for key in ['<LeftMouse>', '<LeftDrag>', '<LeftRelease>']
    if !empty(mapcheck(key, 'n')) || !empty(mapcheck(key, 'x'))
      return
    endif
  endfor
  nnoremap <silent> <expr> <LeftDrag> <SID>Drag()
  xnoremap <silent> <expr> <LeftDrag> <SID>Drag()
  nnoremap <silent> <expr> <LeftRelease> <SID>Release()
  xnoremap <silent> <expr> <LeftRelease> <SID>Release()
  augroup jvide_terminal_drag
    autocmd SafeState * call Idle()
    autocmd FocusLost,WinLeave,BufLeave,VimResized,VimSuspend,CmdlineEnter * call Stop()
    autocmd ModeChanged v:* call Stop()
  augroup END
enddef

# Defer to mappings supplied by ~/.vimrc.local and the user's plugins.
augroup jvide_terminal_drag
  autocmd!
  autocmd VimEnter * ++once call Install()
augroup END
