vim9script

# ============================================================================
# 共享辅助
# ============================================================================
# 跨模块复用的小型入口；只有真正的全局函数放在这里，模块内部逻辑保持
# script-local。Vim9 重新 source 时会自动重定义，无需手动清理。

# The bridge removes its startup token after authentication. Its loaded marker
# therefore owns later :source operations; an inherited address alone is not
# enough to turn an ordinary shell Vim into a native editor.
def g:VimrcNativeIde(): bool
  return !!get(g:, 'jterm_vim9_bridge_loaded', false)
        || (!empty($JTERM_VIM9_ADDR) && !empty($JTERM_VIM9_TOKEN))
enddef

# An inherited TERM_PROGRAM is a presentation hint, never proof of an
# authenticated bridge. Report only known names, not arbitrary environment data.
def g:VimrcTerminalHost(): string
  const hosts = {anvil: 'Anvil', forge: 'Forge', ember: 'Ember', frost: 'Frost', aether: 'Aether'}
  return get(hosts, substitute(tolower($TERM_PROGRAM), '-kitty$', '', ''), '')
enddef

# A terminal name can survive a nested multiplexer or an editor subprocess.
# Only a direct, interactive session should opt into host input handling.
def g:VimrcDirectTerminal(): bool
  return has('ttyin') && has('ttyout') && !has('gui_running') && !has('gui_starting')
    && !g:VimrcNativeIde() && !empty(g:VimrcTerminalHost()) && empty($TMUX) && empty($STY)
enddef

# A child shell may have inherited its parent's display capabilities.
def g:VimrcLocalTerminal(): bool
  return g:VimrcDirectTerminal() && empty($SSH_CONNECTION) && empty($SSH_CLIENT)
    && empty($SSH_TTY) && empty($VIM_TERMINAL) && empty($NVIM) && empty($ZELLIJ)
enddef

# Check scalars, not screen characters. Vim's regex engine can skip a
# variation selector or combining joiner attached to the preceding letter.
# Match the hosts' invisible-text exclusions and reject malformed UTF-8.
def g:VimrcTerminalPath(path: string): bool
  if empty(path) || path =~? '/ *\.\|\.\%(key\|pem\|p12\|pfx\|kdbx\) *$\|/ *\%(id_rsa\|id_ed25519\|credentials\) *$'
    return false
  endif
  var points = str2list(path)
  if list2str(points) !=# path
    return false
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
      return false
    endif
  endfor
  return true
enddef

# This is a snapshot from the shell's own PTY, never a colorscheme name
# or an instruction to query a terminal that may be running another app.
def g:VimrcTerminalBackground(): string
  if g:VimrcLocalTerminal() && $JTERM_JVIDE_TUI ==# 'title-v1'
      && index(['light', 'dark'], $JTERM_JVIDE_BACKGROUND) >= 0
    return $JTERM_JVIDE_BACKGROUND
  endif
  return ''
enddef

def g:VimrcWarn(message: string)
  echohl WarningMsg
  echomsg '[JVide] ' .. message
  echohl None
enddef

def g:VimrcInfo(message: string)
  echomsg '[JVide] ' .. message
enddef

# These commands act on local files. A SimpleRemote projection can have
# ordinary filenames, so checking the buffer's URI alone is insufficient.
def g:VimrcLocalSource(named: bool = true): bool
  return &buftype ==# '' && (!named || !empty(bufname())) && bufname() !~# '^\a[[:alnum:]+.-]*://'
    && empty(get(g:, 'simpleremote_workspace', {}))
    && !(exists('*g:SimpleRemoteIsVirtual') && g:SimpleRemoteIsVirtual())
enddef

# SimpleLine 在渲染时才解析段位表，因此注册顺序与插件加载顺序无关；按函数名
# 去重保证反复 source 幂等。段位函数本身必须只读缓存状态，绝不在重画时跑
# 外部命令。
def g:VimrcRegisterStatuslineSegment(segment: dict<any>)
  var segments = get(g:, 'simpleline_custom_right', [])
  if type(segments) != v:t_list
    segments = []
  endif
  g:simpleline_custom_right = filter(
    segments,
    (_, value) => type(value) != v:t_dict
      \ || get(value, 'fn', '') !=# get(segment, 'fn', '')) + [segment]
enddef

# Projections can retain a normal filename while a remote read is pending.
def g:VimrcProjectBuffer(buf: number): bool
  return !getbufvar(buf, '&binary') && !getbufvar(buf, 'vimrc_large_file', 0)
    && empty(getbufvar(buf, 'simpleremote_workspace_id', 0))
    && empty(getbufvar(buf, 'simpleremote_path', ''))
    && empty(getbufvar(buf, 'vimrc_remote', {}))
    && empty(getbufvar(buf, 'vimrc_remote_read', {}))
    && empty(getbufvar(buf, 'vimrc_remote_deferred', {}))
enddef

def g:VimrcLocalProjectSource(named: bool = true): bool
  return g:VimrcLocalSource(named) && empty(get(g:, 'vimrc_remote_workspace', {}))
    && get(g:, 'simpleremote_status', '') !~# '^connecting '
    && g:VimrcProjectBuffer(bufnr())
enddef

def g:VimrcEditablePreview(): bool
  return g:VimrcLocalSource() && &modifiable && !&readonly && !&binary
    && !get(b:, 'vimrc_large_file', 0) && empty(get(b:, 'vimrc_remote', {}))
    && empty(get(g:, 'vimrc_remote_workspace', {}))
    && &undolevels >= 0 && index(['', 'utf-8'], &fileencoding) >= 0
enddef

def g:VimrcDismissPreview(id: number)
  popup_close(id)
  # When a timer or channel closes a mapping:false popup, Vim can still be
  # waiting for a raw key inside its filter. Wake that read so the first
  # real key uses the mappings of the review split (or the source).
  if mode() ==# 'n'
    feedkeys("\<Ignore>", 'in')
  endif
enddef
