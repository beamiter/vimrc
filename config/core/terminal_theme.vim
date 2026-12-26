vim9script

# Only loaded for a direct shell using the bundled theme without overrides.
# Let Vim frame and consume replies. In particular, never install an Esc
# mapping or try to read a response from the user's input queue.
var applied = &background
var waiting: list<number> = []
var enabled = true
var query_overridden = false
var applying = false
const initial_background = execute('verbose set background?')

def CanQuery(): bool
  return !query_overridden && get(g:, 'jvide_terminal_theme', true) && &esckeys
    && get(g:, 'colors_name', '') ==# 'spacemacs' && !empty(g:VimrcTerminalBackground())
    && len(split(execute('verbose set t_RB?'), "\n")) == 1
enddef

def g:VimrcFollowTerminalTheme(): bool
  return enabled && CanQuery()
    && &background ==# applied && get(g:, 'vimrc_background', '') ==# applied
    && get(g:, 'spacemacs_theme_mode', '') ==# applied
enddef

def Request()
  if g:VimrcFollowTerminalTheme() && !v:dying
    waiting = reltime()
    echoraw("\e]11;?\e\\")
  endif
enddef

def Follow()
  if !CanQuery()
    g:VimrcWarn('需要本地宿主、Spacemacs 配色和已启用的背景查询')
    return
  endif
  # Rejoin the live pane after a manual toggle. Its launch hint may now
  # be stale. Keep the current palette until a new reply arrives.
  applied = &background
  g:vimrc_background = applied
  g:spacemacs_theme_mode = applied
  enabled = true
  Request()
enddef

var follow_command = ''
if exists(':JVideFollowTheme') != 2 && get(g:, 'jvide_terminal_theme', true)
  command JVideFollowTheme call Follow()
  follow_command = execute('command JVideFollowTheme')
endif

# Only advertise our own command. A personal command may have been
# installed before startup or replaced ours in ~/.vimrc.local.
def g:VimrcCanFollowTerminalTheme(): bool
  return !empty(follow_command) && CanQuery() && exists(':JVideFollowTheme') == 2
    && execute('command JVideFollowTheme') ==# follow_command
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

def CheckOverride(option: string)
  # A direct :set t_RB= has no script location. An empty default alone
  # is inconclusive, since jterm-256color starts with this field empty.
  if option ==# 't_RB'
    query_overridden = true
  endif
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
  autocmd ColorScheme * call CheckOverride('')
  autocmd OptionSet background,t_RB call CheckOverride(expand('<amatch>'))
augroup END
