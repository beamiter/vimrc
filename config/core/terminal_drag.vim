vim9script

# Terminals report motion, but stop sending it while the button is held
# still. Let Vim own the press, hit testing, selection and release. After
# a dwell at the edge, extend that same Visual selection by display row.
var timer = -1
var drag_command = false
var bar_press: list<number> = []
const SID = str2nr(matchstr(expand('<SID>'), '\d\+'))

def Stop()
  if (timer != -1 || !empty(bar_press)) && exists('##KeyInputPre')
    autocmd! jvide_terminal_drag KeyInputPre
  endif
  if timer != -1
    timer_stop(timer)
    timer = -1
  endif
  bar_press = []
  drag_command = false
enddef

# Wait for release at the same cell. Preserve the user's mouse mappings
# and let a native drag resize a split even when it starts on a link.
def OwnsRelease(): bool
  return Enabled() && empty(maparg('<LeftMouse>', 'n'))
      && get(maparg('<LeftDrag>', 'n', false, true), 'sid', 0) == SID
      && get(maparg('<LeftRelease>', 'n', false, true), 'sid', 0) == SID
enddef

def g:VimrcFinderClicks(): bool
  return exists('##KeyInputPre') && OwnsRelease()
enddef

def BarPress(info: dict<any>, win: number, part: number, serial: number = 0): number
  Stop()
  if info.button !=# 'l' || info.nclicks != 1 || !empty(info.mods) || mode(1) !=# 'n'
      || !OwnsRelease() || !empty(popup_list()) || win_id2win(win) <= 0
    return 0
  endif
  var point = getmousepos()
  bar_press = [win, winbufnr(win), part, serial, point.screenrow, point.screencol]
  if exists('##KeyInputPre')
    autocmd jvide_terminal_drag KeyInputPre n call Keyboard()
  endif
  return 0
enddef

def g:VimrcStatusPress(info: dict<any>): number
  return get(g:, 'simpleline_clickable', true) ? BarPress(info, info.winid, info.minwid) : 0
enddef

const CLOSE_FILE = 3
const REOPEN_FILE = 4
const RESUME_SHELL = 5
const PICK_SHELL = 6
const PICK_CLOSED = 7

def g:VimrcResumePress(info: dict<any>, choose: bool = false): number
  return BarPress(info, win_getid(), choose ? PICK_SHELL : RESUME_SHELL, info.minwid)
enddef

def g:VimrcFileButtons(editor: number): bool
  if editor <= 0 || win_id2win(editor) <= 0 || !empty(win_gettype(editor))
      || getwinvar(editor, '&previewwindow') || getwinvar(editor, '&diff')
    return false
  endif
  var buf = winbufnr(editor)
  return buflisted(buf) && empty(getbufvar(buf, '&buftype'))
      && get(g:, 'simpletabline_terminal_ui', false) && get(g:, 'simpletabline_clickable', true)
      && get(g:, 'simpletabline_file_buttons', true) && OwnsRelease()
enddef

def g:VimrcFilePress(info: dict<any>, editor: number, reopen: bool, history: bool = false): number
  if !g:VimrcFileButtons(editor)
      || (!reopen && info.minwid != winbufnr(editor))
    return 0
  endif
  var part = !reopen ? CLOSE_FILE : history ? PICK_CLOSED : REOPEN_FILE
  return BarPress(info, editor, part, info.minwid)
enddef

def BarAction(win: number, buf: number, part: number, serial: number)
  if !Enabled() || mode(1) !=# 'n' || win_id2win(win) <= 0 || winbufnr(win) != buf
      || !empty(win_gettype(win)) || getwinvar(win, '&previewwindow') || getwinvar(win, '&diff')
      || !empty(popup_list())
    return
  endif
  var file_button = part == CLOSE_FILE || part == REOPEN_FILE || part == PICK_CLOSED
  if part == RESUME_SHELL || part == PICK_SHELL
    if win_getid() == win && get(g:, 'simpletabline_terminal_ui', false)
        && get(g:, 'simpletabline_clickable', true) && g:VimrcCanResumeTerminal()
      var shells = simpleterminal#HiddenLocals()
      if empty(shells) || shells[0].bufnr != serial
        return
      endif
      if part == PICK_SHELL
        simpleterminal#PickLocal()
      elseif len(shells) == 1 && shells[0].current
        simpleterminal#ResumeLocal(serial)
      endif
    endif
    return
  elseif file_button
    if !g:VimrcFileButtons(win) || (part == CLOSE_FILE && getbufvar(buf, '&modified'))
        || (part != CLOSE_FILE && get(get(g:vimrc_closed_buffers, 0, {}), 'serial', 0) != serial)
      return
    endif
  elseif !get(g:, 'simpleline_clickable', true) || !get(g:, 'simpleline_terminal_ui', false)
    return
  endif
  if win_getid() != win && (!win_gotoid(win) || win_getid() != win || bufnr() != buf)
    return
  endif
  if file_button
    try
      if part == CLOSE_FILE
        g:VimrcCloseBuffer(buf)
      elseif part == PICK_CLOSED
        execute 'VimrcClosedFiles'
      else
        g:VimrcReopenBuffer()
      endif
    catch
      g:VimrcWarn(v:exception)
    finally
      redrawtabline
    endtry
    return
  endif
  if part == 1 && exists(':SimpleRemoteTreeReveal') == 2
    var local = bufname() !~# '^remote://'
    var sidebar = local ? 'simpletree' : 'simpleremotetree'
    var nr = index(mapnew(tabpagebuflist(), (_, id) => getbufvar(id, '&filetype')), sidebar) + 1
    if local && nr == 0 && exists(':SimpleTree') == 2
      # Opening a local tree already reveals its source file.
      execute 'SimpleTree'
    else
      var tree = nr > 0 ? win_getid(nr) : 0
      execute 'SimpleRemoteTreeReveal'
      # Reveal moves the tree cursor via win_execute(), leaving focus in
      # the file. A click on its path should let us continue in the tree.
      if tree > 0 && win_getid() == win && win_id2win(tree) > 0
        win_gotoid(tree)
      endif
    endif
  elseif part == 2 && exists(':VimrcGoLine') == 2
    execute 'VimrcGoLine'
  endif
enddef

def Keyboard()
  # A typed prefix (g, f, a count) can leave Visual mode and the mouse
  # position unchanged. Ignore the mapping result and our own normal! keys.
  # Vim also marks CursorHold as typed when the button outlasts 'updatetime'.
  if get(v:event, 'typed', false) && v:char !=# "\<CursorHold>"
      && v:char !=# "\<LeftDrag>" && v:char !=# "\<LeftRelease>"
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
  if !Enabled() || winheight(0) < 3 || !empty(&buftype)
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

# In a split Vim keeps the selection in the source window even when the
# pointer has crossed a separator. Only repeat on that window's text rows.
def Edge(point: dict<number>): number
  var top = win_screenpos(0)[0]
  var bottom = top + winheight(0) - 1
  if point.screenrow > top && point.screenrow < bottom
    return 0
  endif
  if winnr('$') > 1
    if point.winid != win_getid() || point.line == 0
        || point.screenrow < top || point.screenrow > bottom
      return 0
    endif
    var pane = getwininfo(point.winid)[0]
    if pane.winbar || &rightleft || point.wincol <= pane.textoff || point.wincol > pane.width
      return 0
    endif
  endif
  return point.screenrow <= top ? -1 : 1
enddef

def Step(id: number, win: number, row: number, col: number, edge: number)
  if timer != id
    return
  endif
  if mode(1) !=# 'v' || v:count != 0 || win_getid() != win || !empty(state('moaxws')) || !Eligible()
    Stop()
    return
  endif
  var point = getmousepos()
  if point.screenrow != row || point.screencol != col || Edge(point) != edge
    Stop()
    return
  endif
  var before = getpos('.')
  # Vim keeps curswant over tabs, wide characters and short/empty lines.
  # Never change scrolloff, move the anchor or feed keys to a future mode.
  if edge > 0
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
    timer = timer_start(75, (next) => Step(next, win, row, col, edge))
  else
    Stop()
  endif
enddef

def Drag(): string
  if !empty(bar_press)
    Stop()
  endif
  var point = getmousepos()
  var edge = Edge(point)
  if edge != 0 && Eligible()
    var win = win_getid()
    if timer != -1
      timer_stop(timer)
    elseif exists('##KeyInputPre')
      # Observe keys only for the lifetime of an edge drag.
      autocmd jvide_terminal_drag KeyInputPre v call Keyboard()
    endif
    timer = timer_start(300, (id) => Step(id, win, point.screenrow, point.screencol, edge))
    drag_command = true
  else
    Stop()
  endif
  return "\<LeftDrag>"
enddef

def Release(): string
  var press = bar_press
  Stop()
  if !empty(press)
    var point = getmousepos()
    if press[4] == point.screenrow && press[5] == point.screencol
      return "\<LeftRelease>\<Cmd>call " .. expand('<SID>') .. 'BarAction('
        .. join(press[0 : 3], ', ') .. ")\<CR>"
    endif
  elseif &filetype ==# 'simpletree' && mode(1) ==# 'n'
      && get(g:, 'simpletree_terminal_ui', false) && exists('*simpletree#OnDisclosure')
    return "\<LeftRelease>\<Cmd>call simpletree#OnDisclosure()\<CR>"
  elseif get(b:, 'simplefinder_terminal_mouse', false) && mode(1) ==# 'n'
      && g:VimrcFinderClicks() && exists('*simplefinder#PanelRelease')
    return "\<LeftRelease>\<Cmd>call simplefinder#PanelRelease()\<CR>"
  endif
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
    autocmd FocusLost,WinLeave,BufLeave,WinResized,VimResized,VimSuspend,CmdlineEnter * call Stop()
    autocmd ModeChanged v:* call Stop()
  augroup END
enddef

# Defer to mappings supplied by ~/.vimrc.local and the user's plugins.
augroup jvide_terminal_drag
  autocmd!
  autocmd VimEnter * ++once call Install()
augroup END
