vim9script

# In application mouse mode the hosts send whole SGR rows. There is no
# finger-up packet or device identity. Spread a burst over a few frames
# without adding distance to a wheel or to an already decelerating stream.
const BURST_MS = 42
const MAX_PENDING = 5
const CATCH_UP_MS = 130
const STALE_MS = 220
const SID = str2nr(matchstr(expand('<SID>'), '\d\+'))
var direction = 0
var last: list<number> = []
var target = 0
var source: list<number> = []
var frame: list<number> = []
var pending = 0
var timer = -1
var wheel_command = false

def Disarm()
  if timer >= 0
    timer_stop(timer)
    timer = -1
    if exists('##KeyInputPre')
      autocmd! jvide_terminal_scroll KeyInputPre
    endif
  endif
enddef

def Stop()
  Disarm()
  direction = 0
  pending = 0
  wheel_command = false
enddef

def Keyboard()
  # A prefix like f can still be awaiting its target when mode() says n.
  # The mapping's <Cmd> and normal! scrolling are not typed input.
  if get(v:event, 'typed', false) && v:char !=# "\<ScrollWheelDown>" && v:char !=# "\<ScrollWheelUp>"
    Stop()
  endif
enddef

def Enabled(): bool
  return get(g:, 'jvide_terminal_scroll', true) && get(g:, 'jvide_terminal_mouse', true)
      && &ttymouse ==# 'sgr' && &mouse =~# '[an]'
      && !g:VimrcNativeIde() && !empty(g:VimrcTerminalHost())
      && empty($TMUX) && empty($STY) && !has('gui_running')
enddef

def Ordinary(): bool
  return empty(win_gettype()) && empty(&buftype) && !&previewwindow && !&diff && !&scrollbind && !&cursorbind
      && get(maparg('<ScrollWheelDown>', 'n', false, true), 'sid', 0) == SID
      && get(maparg('<ScrollWheelUp>', 'n', false, true), 'sid', 0) == SID
enddef

def Editing(): bool
  return mode(1) ==# 'n' && v:count == 0 && empty(reg_recording()) && empty(reg_executing())
      && Enabled() && !pumvisible() && (!has('popupwin') || empty(popup_list())) && Ordinary()
enddef

def OtherEditor(win: number, column: number): bool
  # Only a window ID in the current tab can be used. Check mappings in
  # that buffer too, before choosing whether to return the native event.
  if !exists('*win_execute') || win_id2win(win) == 0 || !empty(win_gettype(win))
    return false
  endif
  var info = getwininfo(win)[0]
  var cell = getwinvar(win, '&rightleft') ? info.width - column + 1 : column
  if cell <= info.textoff
    return false
  endif
  var check = 'noautocmd echo ' .. expand('<SID>') .. 'Ordinary() ? 1 : 0'
  return trim(win_execute(win, check, 'silent!')) ==# '1'
enddef

def Frame(view: dict<number> = winsaveview()): list<number>
  return [win_getid(), bufnr(), b:changedtick, winwidth(0), winheight(0),
    view.topline, view.skipcol, view.leftcol, view.lnum, view.col] + win_screenpos(0)
enddef

def Elapsed(): number
  return float2nr(reltimefloat(reltime(last)) * 1000.0)
enddef

# Let Vim handle scrolloff, folds and soft-wrapped screen lines. Never
# inject keys into typeahead from a timer or overwrite user mappings.
def Step()
  var before = winsaveview()
  # Ctrl-E normally lets the last line travel all the way to the top.
  # Stop when its end is visible, including a partially wrapped last line.
  var eof = line('$')
  if (direction < 0 && before.topline == 1 && before.skipcol == 0)
      || (direction > 0 && line('w$') == eof
      && (!&wrap || screenpos(win_getid(), eof, max([1, col([eof, '$']) - 1])).row > 0))
    Stop()
    return
  endif
  execute direction > 0 ? "keepjumps normal! \<C-E>" : "keepjumps normal! \<C-Y>"
  var after = winsaveview()
  frame = Frame(after)
  if before.topline == after.topline && before.skipcol == after.skipcol
    Stop()
  endif
enddef

def Advance(id: number)
  var age = Elapsed()
  if age > STALE_MS || frame != Frame() || (!empty(source) && !Ordinary())
    Stop()
    return
  endif
  # A late timer can otherwise schedule the final rows beyond the stale
  # cutoff. Catch up in this frame, still checking each row at the edges.
  var rows = age >= CATCH_UP_MS ? pending : 1
  while rows > 0
    pending -= 1
    Step()
    if timer != id
      return
    endif
    rows -= 1
  endwhile
  if pending > 0
    timer = timer_start(min([48, 14 + Elapsed() / 2]), Tick)
  else
    Disarm()
  endif
enddef

def Tick(id: number)
  if timer != id
    return
  endif
  if wheel_command || !empty(state('moaxws')) || !Editing() || getmousepos().winid != target
    Stop()
  elseif empty(source)
    Advance(id)
  elseif source != Frame() || win_id2win(target) == 0
    Stop()
  else
    win_execute(target, 'noautocmd call ' .. expand('<SID>') .. 'Advance(' .. id .. ')')
  endif
enddef

def Impulse(delta: number)
  var age = direction == 0 ? 0 : Elapsed()
  if direction != delta || frame != Frame() || age > STALE_MS
    Stop()
    direction = delta
    Step()
  elseif age > BURST_MS || pending >= MAX_PENDING
    # Answer slower input immediately. Keep any remaining same-direction
    # frames and drain overflow now to bound post-gesture latency.
    Step()
  else
    pending += 1
    if timer < 0
      if exists('##KeyInputPre')
        autocmd jvide_terminal_scroll KeyInputPre n call Keyboard()
      endif
      timer = timer_start(20, Tick)
    endif
  endif
  last = reltime()
  wheel_command = true
enddef

# win_execute restores the keyboard window without entering the hovered
# split. Keep a second snapshot so changes in either view cancel the tail.
def Wheel(win: number, delta: number)
  var active = win == win_getid() ? [] : Frame()
  if target != win || source != active
    Stop()
    target = win
    source = active
  endif
  if empty(active)
    Impulse(delta)
  else
    win_execute(win, 'noautocmd call ' .. expand('<SID>') .. 'Impulse(' .. delta .. ')')
  endif
enddef

# A non-recursive expression mapping can give Vim the original event,
# including the pointer position over a non-editing split or a popup.
def Route(delta: number): string
  var pos = getmousepos()
  if pos.line == 0 || !Editing() || (pos.winid != win_getid() && !OtherEditor(pos.winid, pos.wincol))
    Stop()
    return delta > 0 ? "\<ScrollWheelDown>" : "\<ScrollWheelUp>"
  endif
  return "\<Cmd>call " .. expand('<SID>') .. 'Wheel(' .. pos.winid .. ', ' .. delta .. ")\<CR>"
enddef

# SafeState fires after a completed command. Timer activity uses
# SafeStateAgain, so a plain key such as Esc can stop an outstanding tail.
def Idle()
  if wheel_command
    wheel_command = false
  elseif direction != 0
    Stop()
  endif
enddef

def Attach()
  if !Enabled() || !empty(mapcheck('<ScrollWheelDown>', 'n')) || !empty(mapcheck('<ScrollWheelUp>', 'n'))
    return
  endif
  nnoremap <silent> <expr> <ScrollWheelDown> <SID>Route(1)
  nnoremap <silent> <expr> <ScrollWheelUp> <SID>Route(-1)
  augroup jvide_terminal_scroll
    autocmd SafeState * call Idle()
    autocmd ModeChanged,WinLeave,WinClosed,BufLeave,FocusLost,VimResized,VimSuspend,VimLeavePre * call Stop()
  augroup END
enddef

augroup jvide_terminal_scroll
  autocmd!
  autocmd VimEnter * ++once call Attach()
augroup END
