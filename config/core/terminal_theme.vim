vim9script

# Only loaded for a direct shell using the bundled theme without overrides.
# Let Vim frame and consume replies. In particular, never install an Esc
# mapping or try to read a response from the user's input queue.
var applied = &background
var waiting: list<number> = []
var enabled = true
var applying = false
const initial_background = execute('verbose set background?')

def g:VimrcFollowTerminalTheme(): bool
  return enabled && get(g:, 'jvide_terminal_theme', true) && &esckeys
    && get(g:, 'colors_name', '') ==# 'spacemacs' && !empty(g:VimrcTerminalBackground())
    && &background ==# applied && get(g:, 'vimrc_background', '') ==# applied
    && get(g:, 'spacemacs_theme_mode', '') ==# applied
    && len(split(execute('verbose set t_RB?'), "\n")) == 1
enddef

def Request()
  if g:VimrcFollowTerminalTheme() && !v:dying
    waiting = reltime()
    echoraw("\e]11;?\e\\")
  endif
enddef

def Start()
  # OptionSet is suppressed during startup. An explicit :set in
  # ~/.vimrc.local can pin the same value as the host's launch hint.
  if execute('verbose set background?') !=# initial_background
    enabled = false
  endif
  Request()
enddef

def Apply(next: string, _timer: number)
  # A user can change the theme while the reply is in flight. Never
  # reload the colorscheme during terminal input decoding.
  if !g:VimrcFollowTerminalTheme() || v:dying || next ==# applied
    return
  endif
  applied = next
  g:vimrc_background = next
  applying = true
  try
    spacemacs_theme#set(next)
  finally
    applying = false
  endtry
enddef

def Receive()
  if empty(waiting) || reltimefloat(reltime(waiting)) > 2.0
    return
  endif
  waiting = []
  var rgb = matchlist(v:termrbgresp, '^\e]11;rgb:\(\x\x\)\%(\x\x\)\?/\(\x\x\)\%(\x\x\)\?/\(\x\x\)\%(\x\x\)\?\%(\%x07\|\e\\\)$')
  if empty(rgb)
    return
  endif
  # Same luma threshold as the five hosts' ColorState.color_scheme_report.
  var luma = 2126 * str2nr(rgb[1], 16) + 7152 * str2nr(rgb[2], 16) + 722 * str2nr(rgb[3], 16)
  timer_start(0, function(Apply, [luma < 1280000 ? 'dark' : 'light']))
enddef

def CheckOverride()
  # Explicitly selecting the current mode also pins it. Ignore only our
  # own switch and the default colors installed during :JVideReload.
  if !applying && !get(g:vimrc_context, 'setting_colors', false)
    enabled = false
    waiting = []
  endif
enddef

augroup jvide_terminal_theme
  autocmd!
  autocmd VimEnter * call Start()
  autocmd FocusGained,VimResume * call Request()
  autocmd TermResponseAll background call Receive()
  autocmd ColorScheme * call CheckOverride()
  autocmd OptionSet background,t_RB call CheckOverride()
augroup END
