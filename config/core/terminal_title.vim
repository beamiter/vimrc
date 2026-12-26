vim9script

# A local shell advertises the host's title stack. Never use this capability
# in a nested terminal, or take over a user's title (including :set notitle).
def UserSet(option: string): bool
  # Explicit options have a second line identifying the source, even
  # when set to an empty value. Do not match localized message text.
  return len(split(execute('verbose set ' .. option .. '?'), "\n")) > 1
enddef

def PersonalTitle(): bool
  return &title || &icon || !empty(&titlestring) || !empty(&iconstring)
      || UserSet('title') || UserSet('titleold')
enddef

if !g:VimrcLocalTerminal() || &encoding !=# 'utf-8' || !empty(&termencoding) || PersonalTitle()
  finish
endif
for code in ['t_ST', 't_RT', 't_Si', 't_Ri', 't_ts', 't_fs']
  if UserSet(code)
    finish
  endif
endfor

# xterm terminfo saves both labels on alternate screen entry. Vim also
# pushes the window title then the icon and pops them in that same order.
# On hosts with one stack these cross. Use matching window-only pairs:
# the outer holds the original shell title, the inner covers :! and suspend.
# Aether's jterm-256color lacks both pairs. Leave custom termcodes alone.
const save = "\e[22;2t"
const restore = "\e[23;2t"
const enter = substitute(&t_ti, '\e\[22;0;0t', '', '')
const leave = substitute(&t_te, '\e\[23;0;0t', '', '')
if stridx(enter, "\e[?1049h") < 0 || stridx(leave, "\e[?1049l") < 0
    || (enter .. leave) =~# '\e\[2[23][;0-9]*t\|\e\]'
    || index(['', save], &t_ST) < 0 || index(['', restore], &t_RT) < 0
    || index(['', "\e[22;1t"], &t_Si) < 0 || index(['', "\e[23;1t"], &t_Ri) < 0
    || index(['', "\e]2;"], &t_ts) < 0 || index(['', "\x07", "\e\\"], &t_fs) < 0
  finish
endif
&t_ST = save
&t_RT = restore
&t_Si = ''
&t_Ri = ''
&t_ti = enter .. save
&t_te = restore .. leave

# Check scalars, not screen characters. Vim's regex engine can skip a
# variation selector or combining joiner attached to the preceding letter.
# Match the hosts' invisible-text exclusions and reject malformed UTF-8.
def FileLabel(path: string): string
  if empty(path) || path =~? '/\.\|\.\%(key\|pem\|p12\|pfx\|kdbx\)$\|/\%(id_rsa\|id_ed25519\|credentials\)$'
    return ''
  endif
  var name = fnamemodify(path, ':t')
  var points = str2list(name)
  if list2str(points) !=# name
    return ''
  endif
  for c in points
    if c < 32 || (c >= 127 && c <= 160) || c == 0xad || c == 0x34f || c == 0x61c
        || c == 0x115f || c == 0x1160 || c == 0x1680 || c == 0x17b4 || c == 0x17b5
        || (c >= 0x180b && c <= 0x180f) || (c >= 0x2000 && c <= 0x200f)
        || (c >= 0x2028 && c <= 0x202f) || (c >= 0x205f && c <= 0x206f)
        || c == 0x3000 || c == 0x3164 || (c >= 0xd800 && c <= 0xdfff)
        || (c >= 0xfe00 && c <= 0xfe0f) || c == 0xfeff || c == 0xffa0
        || (c >= 0xfff0 && c <= 0xffff) || (c >= 0x1bca0 && c <= 0x1bca3)
        || (c >= 0x1d173 && c <= 0x1d17a) || c >= 0xe0000
      return ''
    endif
  endfor
  return len(points) > 48 ? '…' .. list2str(points[-47 :]) : name
enddef

var active = true
var previous = ''
var source = ''
var label = ''
var watched = 0
var listener = 0
var pending = -1

def g:VimrcTerminalTitle(): bool
  return active && !&title && empty(&titlestring) && get(g:, 'jvide_terminal_title', true)
enddef

# An asynchronous edit can redraw a buffer after Vim has already entered
# SafeState. Listen only to the visible clean file, and leave textlock
# before refreshing. Recheck the active buffer and privacy at that point.
def Later(buf: number, _timer: number)
  pending = -1
  if active && !v:dying && bufnr() == buf && mode() ==# 'n'
    Refresh()
  endif
enddef

def Schedule(buf: number, ..._changes: list<any>)
  if active && pending < 0 && buf == bufnr() && !v:dying
    pending = timer_start(0, function(Later, [buf]))
  endif
enddef

def Watch(buf: number)
  if watched == buf || !exists('*listener_add') || !has('timers')
    return
  endif
  if listener > 0
    listener_remove(listener)
  endif
  watched = buf
  listener = buf > 0 ? listener_add(Schedule, buf) : 0
enddef

def Refresh()
  if !g:VimrcTerminalTitle()
    Watch(0)
    if !empty(previous) && !&title
      echoraw(restore .. save)
    endif
    previous = ''
    return
  endif
  var path = g:VimrcLocalProjectSource() && !(exists('+key') && !empty(&key)) ? expand('%:p') : ''
  if path !=# source
    source = path
    label = FileLabel(path)
  endif
  Watch(!empty(label) && !&modified ? bufnr() : 0)
  var text = 'JVide'
  if !empty(label)
    text ..= (&modified ? ' [+] · ' : ' · ') .. label
  endif
  if text !=# previous
    echoraw("\e]2;" .. text .. "\x07")
    previous = text
  endif
enddef

def YieldTitle()
  active = false
  Refresh()
enddef

def Resume()
  previous = ''
  Refresh()
enddef

def Start()
  # Plugins and ~/.vimrc.local have now had their say, too.
  active = !PersonalTitle()
  if active
    # Only Vim startup pushes t_ST. On subsequent entries (:!, resume)
    # the child may have replaced the visible title. Retrieve the outer
    # save before recreating both levels, so even a second :! sees the
    # original shell title and no child label flashes on exit.
    if &t_ti ==# enter .. save && &t_te ==# restore .. leave
      &t_ti = enter .. restore .. save .. save
    endif
    augroup jvide_terminal_title
      autocmd!
      autocmd SafeState * call Refresh()
      if has('timers')
        autocmd BufWritePost * call Schedule(str2nr(expand('<abuf>')))
      endif
      autocmd ShellCmdPost,VimResume * call Resume()
      autocmd OptionSet title,titlestring call YieldTitle()
    augroup END
    Refresh()
  endif
enddef

autocmd VimEnter * ++once call Start()
