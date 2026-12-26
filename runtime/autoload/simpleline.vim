vim9script

# =============================================================
# Simpleline — lightweight statusline & tabline (Vim9 + Rust)
# =============================================================

# ----------- State -----------
# Protocol 1 is the original git_info event; protocol 2 adds the optional
# per-path `files` map, `files_truncated` and `repo_root`, all additive.  Both
# are accepted, because the daemon binary is rebuilt by :JVideBuild while the
# Vim files arrive with the plugin manager — a user who updates one and not the
# other must keep a working Git segment, not lose it.
const SUPPORTED_PROTOCOLS: list<number> = [1, 2]

var s_enabled: bool = false
var s_next_id: number = 0
var s_git_timer: number = 0
var s_last_error: string = ''
var s_daemon_version: string = ''
var s_daemon_protocol: number = 0
var s_daemon_ready: bool = false
var s_daemon_incompatible: bool = false
var s_daemon_waiting_dirs: dict<bool> = {}

# Git info cache (per-directory)
var s_git_cache: dict<dict<any>> = {}
# Correlate asynchronous replies and keep at most one request per directory.
var s_git_pending: dict<string> = {}
var s_git_inflight: dict<number> = {}
var s_git_refresh_again: dict<bool> = {}
# Directories a 'watch'-capable daemon has agreed to report changes for, and
# which are therefore not polled.  A refusal is recorded and never retried for
# the life of this daemon process: the daemon refuses because it is at capacity
# or the tree is too large to watch, and re-asking on every poll would turn the
# one thing watching was meant to remove — a request per tick — back on.
var s_git_watched: dict<bool> = {}
var s_git_watch_pending: dict<bool> = {}
var s_git_watch_refused: dict<bool> = {}
# The ids of the 'unwatch' requests this client sent, so that the withdrawal
# they produce is not read as the daemon refusing the directory.  Both arrive
# as the same `watch` event with watching false; only the id tells "I asked to
# stop" from "you cannot have this one" — and the second must be recorded as a
# refusal while the first must not, or a directory given back once could never
# be watched again for the life of the daemon.
var s_git_unwatch_pending: dict<bool> = {}
# The want_files each watch was last asked for.  A push answers no request, so
# the flag travels with the watch and then stays frozen in the daemon; this is
# what lets MaybeWatch() notice that the options have moved away from what the
# daemon was told and re-send the watch to say so.
var s_git_watch_files: dict<bool> = {}

# UI state owned by the user, restored exactly when Simpleline is disabled.
var s_saved_global_statusline: string = ''
var s_saved_global_tabline: string = ''
var s_saved_showtabline: number = 1
var s_saved_laststatus: number = 1
var s_saved_window_statuslines: dict<string> = {}
var s_capturing_existing_windows: bool = false
var s_owns_statusline: bool = false
var s_owns_tabline: bool = false
var s_tabline_visibility = 2
var s_tabline_timer = -1
var s_changed_laststatus: bool = false

# ----------- Nerd Font icon map -----------
var s_ft_icons: dict<string> = {
  vim: '', lua: '', python: '', ruby: '',
  go: '', rust: '', javascript: '', typescript: '',
  javascriptreact: '', typescriptreact: '',
  c: '', cpp: '', java: '', kotlin: '',
  sh: '', bash: '', zsh: '',
  html: '', css: '', scss: '',
  json: '', yaml: '', toml: '',
  markdown: '', text: '',
  haskell: '', julia: '',
  dart: '', swift: '', r: '󰟔',
  sql: '', docker: '', dockerfile: '',
  gitcommit: '', gitrebase: '',
  help: '󰋖', man: '󰋖',
  fugitive: '',
}

# ----------- Separator glyphs -----------
var s_sep_l: string = ''
var s_sep_r: string = ''
var s_subsep_l: string = ''
var s_subsep_r: string = ''

def SetupSeparators()
  var style = SeparatorStyle()
  if !ConfBool('simpleline_nerdfont', true) || style ==# 'plain'
    s_sep_l = ''
    s_sep_r = ''
    s_subsep_l = '|'
    s_subsep_r = '|'
  elseif style ==# 'round'
    s_sep_l = ''
    s_sep_r = ''
    s_subsep_l = ''
    s_subsep_r = ''
  else
    # arrow (powerline)
    s_sep_l = ''
    s_sep_r = ''
    s_subsep_l = ''
    s_subsep_r = ''
  endif
enddef

def ConfBool(name: string, default_val: bool): bool
  var value = get(g:, name, default_val)
  if type(value) == v:t_bool
    return value
  endif
  if type(value) == v:t_number
    return value != 0
  endif
  return default_val
enddef

def ConfNumber(name: string, default_val: number): number
  var value = get(g:, name, default_val)
  return type(value) == v:t_number ? value : default_val
enddef

def SeparatorStyle(): string
  var value = get(g:, 'simpleline_separator', 'arrow')
  if type(value) != v:t_string || index(['arrow', 'round', 'plain'], value) < 0
    return 'arrow'
  endif
  return value
enddef

# Text inserted into a statusline/tabline format must never be interpreted as
# another format item. strtrans() makes control bytes visible and doubling '%'
# is Vim's literal-percent escape.
def VisibleText(text: any): string
  var value = type(text) == v:t_string ? text : string(text)
  return strtrans(value)
enddef

def RenderEscape(text: any): string
  return substitute(VisibleText(text), '%', '%%', 'g')
enddef

def DebugLog(message: string)
  s_last_error = message
  if ConfBool('simpleline_debug', false)
    echomsg '[SimpleLine] ' .. message
  endif
enddef

def StatusWidth(): number
  # 'laststatus' = 3 draws one statusline across the whole screen, so the width
  # of whichever window happens to be current says nothing about the space this
  # line has.  Measuring the window there hid metadata, Git counts and
  # ahead/behind on a 160-column global statusline as soon as it was split.
  if &laststatus == 3
    return &columns
  endif
  # A %! expression runs in the current window even when Vim redraws
  # another split. Only Vim's target ID gives the available cell count.
  var target = get(g:, 'statusline_winid', 0)
  var width = type(target) == v:t_number ? winwidth(target) : -1
  return width < 0 ? winwidth(0) : width
enddef

def IsCompact(): bool
  var threshold = ConfNumber('simpleline_compact_width', 80)
  return threshold > 0 && StatusWidth() < threshold
enddef

# ----------- Mode display -----------
def ModeKind(): string
  var m = mode(1)
  if m =~# '^i'
    return 'insert'
  elseif m =~# '^R'
    return 'replace'
  elseif m ==# 'v' || m ==# 'V' || m ==# "\<C-V>"
    return 'visual'
  elseif m ==# 's' || m ==# 'S' || m ==# "\<C-S>"
    return 'select'
  elseif m =~# '^c' || m =~# '^r' || m ==# '!'
    return 'command'
  elseif m =~# '^t'
    return 'terminal'
  endif
  return 'normal'
enddef

# kind -> [label, body highlight, separator highlight]
var s_mode_specs: dict<list<string>> = {
  normal:   ['NORMAL',   'SimpleLineNormal',   'SimpleLineNormalSep'],
  insert:   ['INSERT',   'SimpleLineInsert',   'SimpleLineInsertSep'],
  replace:  ['REPLACE',  'SimpleLineReplace',  'SimpleLineReplaceSep'],
  visual:   ['VISUAL',   'SimpleLineVisual',   'SimpleLineVisualSep'],
  select:   ['SELECT',   'SimpleLineVisual',   'SimpleLineVisualSep'],
  command:  ['COMMAND',  'SimpleLineCommand',  'SimpleLineCommandSep'],
  terminal: ['TERMINAL', 'SimpleLineTerminal', 'SimpleLineTerminalSep'],
}

def ModeSpec(): list<string>
  return get(s_mode_specs, ModeKind(), s_mode_specs.normal)
enddef

# ----------- Filetype icon -----------
def FtIcon(): string
  if !ConfBool('simpleline_nerdfont', true)
    return ''
  endif
  var ft = &filetype
  var custom = get(g:, 'simpleline_filetype_icons', {})
  if type(custom) == v:t_dict && has_key(custom, ft) && type(custom[ft]) == v:t_string
    return custom[ft] ==# '' ? '' : custom[ft] .. ' '
  endif
  if has_key(s_ft_icons, ft)
    return s_ft_icons[ft] .. ' '
  endif
  return ''
enddef

def BufFtIcon(bn: number): string
  if !ConfBool('simpleline_nerdfont', true)
    return ''
  endif
  var ft = getbufvar(bn, '&filetype')
  if type(ft) != v:t_string || ft ==# ''
    return ''
  endif
  var custom = get(g:, 'simpleline_filetype_icons', {})
  if type(custom) == v:t_dict && has_key(custom, ft) && type(custom[ft]) == v:t_string
    return custom[ft] ==# '' ? '' : custom[ft] .. ' '
  endif
  if has_key(s_ft_icons, ft)
    return s_ft_icons[ft] .. ' '
  endif
  return ''
enddef

# ----------- SimpleRemote workspaces -----------
# simpleremote's virtual mode opens a remote file as a buffer named
# remote:///abs/path with 'buftype' acwrite and b:vimrc_remote =
# {path, uri, generation}; the projected modes (sshfs, docker-bind, local-map)
# open ordinary local files under g:simpleremote_workspace.local_root.  The
# snapshot g:simpleremote_workspace {kind, target, root, tree_root, local_root,
# mode, ...} exists only while a connection is ready and g:simpleremote_status
# is 'disconnected', 'connecting kind:target' or 'kind:target'.  Everything
# below is feature-detected: without simpleremote every helper answers "not
# remote" and the plugin behaves exactly as before.
def RemoteWorkspace(): dict<any>
  var ws = get(g:, 'simpleremote_workspace', {})
  return type(ws) == v:t_dict ? ws : {}
enddef

# The remote directory display names are shortened against: the tree's view
# root when the remote tree is detached from the workspace, the workspace root
# otherwise — the same choice SimpleTree's root makes for local files.
def RemoteRoot(): string
  var ws = RemoteWorkspace()
  var root = get(ws, 'tree_root', '')
  if type(root) != v:t_string || root ==# ''
    root = get(ws, 'root', '')
  endif
  return type(root) == v:t_string ? root : ''
enddef

# The absolute remote path behind a virtual buffer, '' for anything else.
# b:vimrc_remote is the contract; the name is the fallback for a buffer whose
# asynchronous fill has not completed yet (BufReadCmd sets the variable after
# the read returns) and for one re-edited from a session before reconnecting.
def RemoteBufferPath(bn: number): string
  var info: any = getbufvar(bn, 'vimrc_remote', {})
  if type(info) == v:t_dict && !empty(info)
    var path = get(info, 'path', '')
    if type(path) == v:t_string && path !=# ''
      return path
    endif
  endif
  var name = bufname(bn)
  return name =~# '^remote://' ? strpart(name, 9) : ''
enddef

# A filled virtual buffer: acwrite *and* b:vimrc_remote.  Deliberately narrower
# than RemoteBufferPath(): this is what lets a buffer with a 'buftype' into the
# tabline, and no other acwrite buffer must ride along.
def IsRemoteVirtualBuffer(bn: number): bool
  var bt = getbufvar(bn, '&buftype')
  if type(bt) != v:t_string || bt !=# 'acwrite'
    return false
  endif
  var info: any = getbufvar(bn, 'vimrc_remote', {})
  return type(info) == v:t_dict && !empty(info)
enddef

# Whether a local directory lives on an sshfs projection of the workspace.  A
# FUSE mount never delivers inotify events for remote-side edits, so a watch
# there would silence the poll for good; and every `git status` over it is a
# network round trip per file, so the poll runs at a fraction of its usual
# rate (see GitTimerCb()).  Only ever consulted from the request path, never
# from a redraw.
def IsSshfsProjection(dir: string): bool
  if dir ==# ''
    return false
  endif
  var ws = RemoteWorkspace()
  # Type-checked like every other read of the global: g:simpleremote_workspace
  # belongs to another plugin (or to whatever set it by hand), and comparing a
  # number against a string with ==# aborts the caller with E1030 — which for
  # this helper means :SimpleLineHealth truncated mid-report and every Git
  # request path throwing.
  var mode = get(ws, 'mode', '')
  if type(mode) != v:t_string || mode !=# 'sshfs'
    return false
  endif
  var local_root = get(ws, 'local_root', '')
  if type(local_root) != v:t_string || local_root ==# ''
    return false
  endif
  if RelToRoot(dir, local_root) !=# ''
    return true
  endif
  # The mountpoint is published resolved; a buffer opened through a symlink to
  # it is still on the mount.
  return RelToRoot(resolve(dir), local_root) !=# ''
enddef

# ----------- Git info -----------
# '' for a simpleremote virtual buffer: its name is a remote:// URI, not a
# directory anything local can run `git status` in.  Every caller treats '' as
# "nothing to ask and nothing cached" — RequestGitDir() returns before it
# spawns the daemon, GitStr() renders nothing — so the branch for such a
# buffer comes from simplegit's b:simplegit_status_dict (SimpleGitStatus())
# alone, and no `git -C remote:///...` is ever spawned on every poll.
def CurrentGitDir(): string
  var bn = bufnr('%')
  if RemoteBufferPath(bn) !=# ''
    return ''
  endif
  var dir = expand('%:p:h')
  if dir ==# ''
    dir = getcwd()
  endif
  var normalized = simplify(fnamemodify(dir, ':p'))
  if normalized !=# '/' && normalized !~? '^[A-Za-z]:[\\/]$'
    normalized = substitute(normalized, '[\\/]\+$', '', '')
  endif
  return normalized
enddef

# ----------- simplegit hand-off -----------
# simplegit publishes a per-buffer {head, ahead, behind, added, changed,
# removed} dictionary — b:simplegit_status_dict, plus simplegit#StatusDict()
# for the same data — kept fresh by its own daemon from the hunks that drive
# its sign column.  Where it is installed there is no reason for two daemons to
# run `git status` over the same worktree, so the repository facts come from it
# and Simpleline's own query stays as the fallback for everyone else.
#
# Only the repository-level facts are taken.  simplegit's added/changed/removed
# are *line* counts for one buffer against the index; Simpleline's [+n ~n -n]
# are *file* counts for the whole worktree.  Rendering one as the other would
# silently change what the segment means, so the file counts keep coming from
# the daemon and the line counts get their own opt-in segment.
def GitProvider(): string
  var value = get(g:, 'simpleline_git_provider', 'auto')
  if type(value) != v:t_string || index(['auto', 'daemon', 'simplegit'], value) < 0
    return 'auto'
  endif
  return value
enddef

def NonNegative(entry: dict<any>, name: string): number
  var value = get(entry, name, 0)
  return type(value) == v:t_number && value > 0 ? value : 0
enddef

# {} when simplegit is absent, silent, or has nothing to say about this buffer.
def SimpleGitStatus(): dict<any>
  if GitProvider() ==# 'daemon'
    return {}
  endif
  # The buffer variable is simplegit's documented consumer contract and costs
  # one lookup; the accessor is the fallback for a buffer it has not published
  # yet.  Neither dispatches nor blocks, so both are safe inside a redraw.
  # exists() does not source an autoload script, so the accessor becomes
  # visible only once simplegit has run — which is also the only time it has
  # anything to report, and until then the buffer variable is absent too.
  var dict: any = getbufvar(bufnr('%'), 'simplegit_status_dict', {})
  if type(dict) != v:t_dict || empty(dict)
    if !exists('*simplegit#StatusDict')
      return {}
    endif
    try
      dict = simplegit#StatusDict()
    catch
      DebugLog('simplegit#StatusDict() threw: ' .. v:exception)
      return {}
    endtry
    if type(dict) != v:t_dict
      return {}
    endif
  endif
  var head = get(dict, 'head', '')
  if type(head) != v:t_string || head ==# ''
    # simplegit reports '' both for "no repository" and for "not resolved
    # yet", so an empty head is no evidence at all: fall back to the daemon.
    return {}
  endif
  return {
    branch: head,
    ahead: NonNegative(dict, 'ahead'),
    behind: NonNegative(dict, 'behind'),
    added: NonNegative(dict, 'added'),
    changed: NonNegative(dict, 'changed'),
    removed: NonNegative(dict, 'removed'),
  }
enddef

# `+12 ~3 -1` for the current file: added/changed/removed *lines* against the
# index, which is the one thing simplegit knows and the daemon does not.
def HunkStr(): string
  if !ConfBool('simpleline_show_hunks', false) || IsCompact()
    return ''
  endif
  var sg = SimpleGitStatus()
  if empty(sg)
    return ''
  endif
  var parts: list<string> = []
  for [key, marker] in [['added', '+'], ['changed', '~'], ['removed', '-']]
    if sg[key] > 0
      parts->add(marker .. sg[key])
    endif
  endfor
  return join(parts, ' ')
enddef

def GitStr(): string
  if !ConfBool('simpleline_git_enabled', true)
    return ''
  endif
  var dir = CurrentGitDir()
  var info = get(s_git_cache, dir, {})
  var has_daemon_info = !empty(info) && get(info, 'is_git', false)
  if GitProvider() ==# 'simplegit'
    info = {}
    has_daemon_info = false
  endif
  var sg = SimpleGitStatus()
  # Branch and ahead/behind describe the repository, so whichever source knows
  # the branch answers for both.  Everything after them still comes from the
  # daemon: it is the only side that counts files, conflicts and stashes.
  var branch = empty(sg)
        \ ? (has_daemon_info ? get(info, 'branch', '') : '')
        \ : sg.branch
  if branch ==# ''
    return ''
  endif
  var parts: list<string> = []
  var icon = ConfBool('simpleline_nerdfont', true) ? ' ' : ''
  parts->add(icon .. RenderEscape(branch))
  var operation = get(info, 'operation', '')
  if ConfBool('simpleline_git_show_operation', true)
        \ && type(operation) == v:t_string && operation !=# ''
    # Keep repository operations visible in compact windows: losing sight of
    # an in-progress rebase or merge is much costlier than one short segment.
    parts->add(RenderEscape(operation))
  endif
  var counter = empty(sg) ? info : sg
  var ahead = IsCompact() ? 0 : get(counter, 'ahead', 0)
  var behind = IsCompact() ? 0 : get(counter, 'behind', 0)
  if ahead > 0
    parts->add('+' .. ahead)
  endif
  if behind > 0
    parts->add('-' .. behind)
  endif
  var show_status = !IsCompact() && ConfBool('simpleline_git_show_status', true)
  var added = show_status ? get(info, 'added', 0) : 0
  var modified = show_status ? get(info, 'modified', 0) : 0
  var deleted = show_status ? get(info, 'deleted', 0) : 0
  var stats: list<string> = []
  if added > 0
    stats->add('+' .. added)
  endif
  if modified > 0
    stats->add('~' .. modified)
  endif
  if deleted > 0
    stats->add('-' .. deleted)
  endif
  if len(stats) > 0
    parts->add('[' .. join(stats, ' ') .. ']')
  endif
  # Conflicts are always worth attention; stash count follows the detailed
  # metadata and disappears in compact windows.
  var conflicts = get(info, 'conflicts', 0)
  if conflicts > 0
    parts->add('!' .. conflicts)
  endif
  var stash = IsCompact() ? 0 : get(info, 'stash', 0)
  if stash > 0
    parts->add('$' .. stash)
  endif
  return join(parts, ' ')
enddef

# ----------- User segments -----------
# g:simpleline_custom_left / g:simpleline_custom_right =
#   [{fn: 'MyStatus', hl: 'SimpleLineRight', compact: true}]
# `fn` is a function name or Funcref taking no argument and returning a
# string; an empty return hides the segment.  The text is escaped like every
# other dynamic segment, so a provider can never inject format items, and a
# provider that throws is skipped instead of breaking the statusline.
def DictBool(entry: dict<any>, name: string, default_val: bool): bool
  var value = get(entry, name, default_val)
  if type(value) == v:t_bool
    return value
  endif
  if type(value) == v:t_number
    return value != 0
  endif
  return default_val
enddef

# Evaluate one user-provided {fn, hl, compact} entry.  The shape is shared by
# g:simpleline_custom_left/_right, an inline entry in g:simpleline_sections and
# anything handed to simpleline#RegisterSegment(), so it lives in one place; an
# empty dict means "render nothing", whether because the provider is absent,
# returned nothing, or threw.  Padding is deliberately left to the caller: the
# two configurations that emit these disagree about it (see RenderSection()).
def CustomSegment(entry: dict<any>, default_hl: string, compact: bool): dict<string>
  if compact && !DictBool(entry, 'compact', true)
    return {}
  endif

  var fn = get(entry, 'fn', '')
  var Target: any = fn
  if type(fn) == v:t_string
    # A bare name resolves script-locally inside this Vim9 script, while
    # user providers live in the global namespace.
    if fn !=# '' && !exists('*' .. fn) && exists('*g:' .. fn)
      Target = 'g:' .. fn
    elseif fn ==# '' || !exists('*' .. fn)
      # A provider whose plugin is not loaded is silently absent, not an
      # error.
      return {}
    endif
  elseif type(fn) == v:t_func
    # function('Name') stores only the bare name, which has the same
    # script-local resolution problem once it is called from here.
    var fn_name = get(fn, 'name', '')
    if fn_name =~# '^\a\w*$'
          \ && !exists('*' .. fn_name)
          \ && exists('*g:' .. fn_name)
      var fn_args = get(fn, 'args', [])
      var fn_dict = get(fn, 'dict', {})
      Target = empty(fn_dict)
            \ ? function('g:' .. fn_name, fn_args)
            \ : function('g:' .. fn_name, fn_args, fn_dict)
    endif
  else
    DebugLog('custom segment fn must be a function name or Funcref')
    return {}
  endif

  var text: any
  try
    text = call(Target, [])
  catch
    DebugLog('custom segment failed: ' .. v:exception)
    return {}
  endtry
  if type(text) != v:t_string || text ==# ''
    return {}
  endif

  var hl = get(entry, 'hl', default_hl)
  if type(hl) != v:t_string || hl !~# '^\w\+$'
    hl = default_hl
  endif
  return {hl: hl, text: RenderEscape(text)}
enddef

def CustomSegments(config_name: string, default_hl: string): list<dict<string>>
  var entries = get(g:, config_name, [])
  if type(entries) != v:t_list
    DebugLog(config_name .. ' must be a list')
    return []
  endif

  var compact = IsCompact()
  var rendered: list<dict<string>> = []
  for entry in entries
    if type(entry) != v:t_dict
      DebugLog('custom segment must be a dict')
      continue
    endif
    var one = CustomSegment(entry, default_hl, compact)
    if !empty(one)
      rendered->add(one)
    endif
  endfor
  return rendered
enddef

# Resolve the window whose statusline Vim is evaluating. A top-level `%!`
# expression runs in the current window, even when it is building an inactive
# window's line; Vim exposes that real target through g:statusline_winid.
def StatusTarget(): dict<any>
  var configured = get(g:, 'statusline_winid', win_getid())
  var winid = type(configured) == v:t_number ? configured : win_getid()
  var tabwin = win_id2tabwin(winid)
  if len(tabwin) < 2 || tabwin[0] == 0 || tabwin[1] == 0
    winid = win_getid()
    tabwin = win_id2tabwin(winid)
  endif

  var windows = getwininfo(winid)
  var bn = empty(windows) ? bufnr() : get(windows[0], 'bufnr', bufnr())
  var buffers = getbufinfo(bn)
  var name = empty(buffers) ? bufname(bn) : get(buffers[0], 'name', '')
  var cwd = getcwd()
  try
    cwd = getcwd(tabwin[1], tabwin[0])
  catch
    # A window can disappear between statusline invalidation and redraw. The
    # current cwd is a safe last-resort display root for that single frame.
  endtry
  return {bufnr: bn, name: name, cwd: cwd}
enddef

# Return the statusline filename item. `native` deliberately stays as Vim's
# own %f item for full backward compatibility. Explicit path modes are literal
# text and therefore pass through RenderEscape(); unnamed and special buffers
# keep Vim's useful built-in labels instead of becoming filesystem paths.
def StatusFilename(): string
  var configured = get(g:, 'simpleline_filename_mode', 'native')
  var mode = type(configured) == v:t_string ? configured : 'native'
  if index(['native', 'tail', 'rel', 'abbr', 'abs'], mode) < 0
    mode = 'native'
  endif
  # A simpleremote virtual buffer is named by its remote:// URI, which is what
  # %f would print in full; every mode, 'native' included, renders it relative
  # to the remote workspace root instead.  The check is two cheap lookups, so
  # the native path still costs nothing for a local buffer.
  var remote_path = RemoteBufferPath(TargetBufnr())
  if remote_path !=# ''
    return RemoteStatusFilename(remote_path, mode)
  endif
  if mode ==# 'native'
    return '%f'
  endif
  var target = StatusTarget()
  if getbufvar(target.bufnr, '&buftype') !=# ''
    return '%f'
  endif
  var name = target.name
  if name ==# ''
    return '[No Name]'
  endif
  if mode ==# 'tail'
    return RenderEscape(fnamemodify(name, ':t'))
  endif
  # getbufinfo().name is already absolute for named file buffers. Keeping that
  # value avoids resolving a relative name against the active window's cwd.
  var absolute = name
  if mode ==# 'abs'
    return RenderEscape(absolute)
  endif

  # GetRoot() is a pure accessor over SimpleTree's already-known state; this
  # path never queries Git or evaluates a user status provider. Without an
  # open tree, the target window's cwd intentionally observes its local :lcd.
  var root = TreeRoot()
  if root ==# ''
    root = target.cwd
  endif
  var relative = root ==# '' ? '' : RelToRoot(absolute, root)
  if relative ==# ''
    return RenderEscape(fnamemodify(name, ':t'))
  endif
  return RenderEscape(mode ==# 'rel' ? relative : AbbrevRelPath(relative))
enddef

# The buffer whose statusline is being drawn, without StatusTarget()'s cwd
# lookup: enough to decide whether the buffer is remote.
def TargetBufnr(): number
  var configured = get(g:, 'statusline_winid', 0)
  var bn = type(configured) == v:t_number ? winbufnr(configured) : -1
  return bn > 0 ? bn : bufnr('%')
enddef

# The remote path is literal text — never a %f — and is shortened against the
# remote workspace root, or shown whole when it lies outside it or no workspace
# is connected (a session's remote buffers before the reconnect); the bare
# tail would hide which of two same-named files this is.
def RemoteStatusFilename(remote_path: string, mode: string): string
  if mode ==# 'tail'
    return RenderEscape(fnamemodify(remote_path, ':t'))
  endif
  if mode ==# 'abs'
    return RenderEscape(remote_path)
  endif
  var root = RemoteRoot()
  var relative = root ==# '' ? '' : RelToRoot(remote_path, root)
  if relative ==# ''
    return RenderEscape(remote_path)
  endif
  return RenderEscape(mode ==# 'abbr' ? AbbrevRelPath(relative) : relative)
enddef

# ----------- Extra statusline segments -----------
def RecordingStr(): string
  if !ConfBool('simpleline_show_recording', true) || !exists('*reg_recording')
    return ''
  endif
  var reg = reg_recording()
  return reg ==# '' ? '' : 'REC @' .. reg
enddef

# ----------- Search count -----------
# 'statusline' is a %! expression, so this runs on every redraw — that is, on
# every cursor movement.  searchcount() re-walks the buffer, and its timeout
# was being spent per keystroke even when nothing it reads had moved.  The memo
# is keyed on the complete input set, and rebuilt from scratch on every call:
# a stale count is worse than a slow one, so a forgotten input must show up as
# a wrong key, never as a silently reused value.
var s_search_key: string = ''
var s_search_value: string = ''
var s_search_hits: number = 0
var s_search_misses: number = 0
# A pattern that blows the timeout once will blow it again on the next frame,
# which is how one pathological search makes the whole editor feel broken.
# Remember the (buffer, pattern) pairs that timed out and stop asking; a new
# pattern or a new buffer gets a fresh chance.
var s_search_slow: dict<bool> = {}

def SearchStr(): string
  if !ConfBool('simpleline_show_search', true) || !v:hlsearch
        \ || !exists('*searchcount')
    return ''
  endif
  var bufnum = bufnr('%')
  var pattern = @/
  var maxcount = ConfNumber('simpleline_search_maxcount', 99)
  var timeout = ConfNumber('simpleline_search_timeout', 20)
  var key = join([
    string(bufnum),
    pattern,
    string(line('.')),
    string(col('.')),
    string(getbufvar(bufnum, 'changedtick', 0)),
    string(v:hlsearch),
    string(&ignorecase),
    string(&smartcase),
    string(maxcount),
    string(timeout),
  ], "\x01")
  if key ==# s_search_key
    s_search_hits += 1
    return s_search_value
  endif
  s_search_misses += 1
  s_search_key = key
  s_search_value = ''

  var slow_key = bufnum .. "\x01" .. pattern
  if has_key(s_search_slow, slow_key)
    return ''
  endif

  var result: dict<any>
  try
    result = searchcount({maxcount: maxcount, timeout: timeout})
  catch
    return ''
  endtry
  var incomplete = get(result, 'incomplete', 0)
  if incomplete == 1
    # Timed out: the count is unusable anyway, so stop paying for it.
    if len(s_search_slow) >= 64
      s_search_slow = {}
    endif
    s_search_slow[slow_key] = true
    DebugLog('searchcount() timed out after ' .. timeout
          \ .. 'ms; the count is disabled for this pattern')
    return ''
  endif
  var total = get(result, 'total', 0)
  if type(total) != v:t_number || total <= 0
    return ''
  endif
  var current = get(result, 'current', 0)
  # An exceeded maxcount reports total as maxcount + 1; say so rather than
  # pretending the inflated number is a count.
  var total_txt = incomplete == 2 && maxcount > 0
        \ ? maxcount .. '+' : string(total)
  s_search_value = current .. '/' .. total_txt
  return s_search_value
enddef

# ----------- Diagnostics -----------
def PositiveCount(value: any): number
  return type(value) == v:t_number && value > 0 ? value : 0
enddef

# Keep a detached numeric snapshot. Provider dictionaries can contain
# diagnostics, messages and other data that must never be serialized on redraw.
def SeverityCounts(counts: dict<any>): dict<number>
  return {
    error: PositiveCount(get(counts, 'error', 0)),
    warning: PositiveCount(get(counts, 'warning', 0)),
    info: PositiveCount(get(counts, 'info', get(counts, 'information', 0))),
    hint: PositiveCount(get(counts, 'hint', 0)),
  }
enddef

def PublishedDiagnostics(buf: number): dict<any>
  # Keep coc.nvim's precedence when both clients publish for this buffer.
  for [provider, key] in [['coc', 'coc_diagnostic_info'], ['simplecc', 'simplecc_diag_counts']]
    var counts: any = getbufvar(buf, key, {})
    if type(counts) == v:t_dict && !empty(counts)
      return {provider: provider, counts: SeverityCounts(counts)}
    endif
  endfor
  return {}
enddef

def DiagnosticProbe(buf: number, published: dict<any>): dict<any>
  if !empty(published)
    return published
  endif
  if exists('*ale#statusline#Count')
    try
      var counts = ale#statusline#Count(buf)
      var totals = SeverityCounts(counts)
      totals.error += PositiveCount(get(counts, 'style_error', 0))
      totals.warning += PositiveCount(get(counts, 'style_warning', 0))
      return {provider: 'ale', counts: totals}
    catch
    endtry
  endif
  if buf == bufnr() && exists('*lsp#get_buffer_diagnostics_counts')
    try
      var counts = lsp#get_buffer_diagnostics_counts()
      return {provider: 'vim-lsp', counts: SeverityCounts(counts)}
    catch
    endtry
  endif
  return {provider: 'none', counts: SeverityCounts({})}
enddef

# The probe above ran on every redraw: an exists() sweep plus a provider call
# per cursor movement.  Its result only changes when the buffer changes or when
# the provider says so, so memoize on exactly that.
var s_diag_provider: string = 'none'
var s_diag_tick: number = 0
var s_diag_key: list<any> = []
var s_diag_value = SeverityCounts({})
var s_diag_hits: number = 0
var s_diag_misses: number = 0

def DiagnosticCounts(): dict<number>
  var bufnum = TargetBufnr()
  var published = PublishedDiagnostics(bufnum)
  # vim-lsp only serves the current buffer. Provider changes are visible even
  # when nested autocommands suppress an event or a dict is updated in place.
  var key = [bufnum, getbufvar(bufnum, 'changedtick', 0), s_diag_tick,
    bufnum == bufnr(), published]
  if key ==# s_diag_key
    s_diag_hits += 1
    return s_diag_value
  endif
  s_diag_misses += 1
  s_diag_key = key
  var probe = DiagnosticProbe(bufnum, published)
  s_diag_provider = probe.provider
  s_diag_value = probe.counts
  return s_diag_value
enddef

def DiagProviderName(): string
  var buf = TargetBufnr()
  return DiagnosticProbe(buf, PublishedDiagnostics(buf)).provider
enddef

# Providers publish results asynchronously, without touching b:changedtick, so
# nothing else in the memo key moves when new diagnostics arrive.  Their
# documented notifications are wired to this in the SimpleLineAutoUpdate group.
export def RefreshDiagnostics()
  s_diag_tick += 1
  # Providers call this from their own autocommands, which can fire in states
  # where a redraw is refused; the invalidation above is the part that matters.
  try
    redrawstatus
  catch
  endtry
enddef

def ResetRenderCaches()
  s_search_key = ''
  s_search_value = ''
  s_search_slow = {}
  s_search_hits = 0
  s_search_misses = 0
  s_diag_key = []
  s_diag_value = SeverityCounts({})
  s_diag_provider = 'none'
  s_diag_hits = 0
  s_diag_misses = 0
  # Unknown segment names are reported once each, so a user who reloads after
  # fixing a layout typo hears about it again if the second spelling is wrong
  # too — and :SimpleLineHealth stops naming a name that is no longer in use.
  s_unknown_segments = {}
enddef

# Redraw memo counters and the number of live window options we own.
export def CacheStats(): dict<number>
  return {
    saved_windows: len(s_saved_window_statuslines),
    search_hits: s_search_hits,
    search_misses: s_search_misses,
    diag_hits: s_diag_hits,
    diag_misses: s_diag_misses,
  }
enddef

# ----------- Highlight groups -----------
def SetupHighlights()
  # Mode colors
  highlight default SimpleLineNormal    guibg=#61afef guifg=#282c34 gui=bold ctermfg=235 ctermbg=75 cterm=bold
  highlight default SimpleLineInsert    guibg=#98c379 guifg=#282c34 gui=bold ctermfg=235 ctermbg=114 cterm=bold
  highlight default SimpleLineVisual    guibg=#c678dd guifg=#282c34 gui=bold ctermfg=235 ctermbg=176 cterm=bold
  highlight default SimpleLineReplace   guibg=#e06c75 guifg=#282c34 gui=bold ctermfg=235 ctermbg=168 cterm=bold
  highlight default SimpleLineCommand   guibg=#e5c07b guifg=#282c34 gui=bold ctermfg=235 ctermbg=180 cterm=bold
  highlight default SimpleLineTerminal  guibg=#56b6c2 guifg=#282c34 gui=bold ctermfg=235 ctermbg=73 cterm=bold

  # Separator (mode -> mid): fg = mode bg, bg = mid bg
  highlight default SimpleLineNormalSep   guifg=#61afef guibg=#3e4452 ctermfg=75 ctermbg=238
  highlight default SimpleLineInsertSep   guifg=#98c379 guibg=#3e4452 ctermfg=114 ctermbg=238
  highlight default SimpleLineVisualSep   guifg=#c678dd guibg=#3e4452 ctermfg=176 ctermbg=238
  highlight default SimpleLineReplaceSep  guifg=#e06c75 guibg=#3e4452 ctermfg=168 ctermbg=238
  highlight default SimpleLineCommandSep  guifg=#e5c07b guibg=#3e4452 ctermfg=180 ctermbg=238
  highlight default SimpleLineTerminalSep guifg=#56b6c2 guibg=#3e4452 ctermfg=73 ctermbg=238

  # Middle section
  highlight default SimpleLineMid       guibg=#3e4452 guifg=#abb2bf ctermfg=145 ctermbg=238
  highlight default SimpleLineMidSep    guifg=#3e4452 guibg=#282c34 ctermfg=238 ctermbg=235

  # Right section (file info)
  highlight default SimpleLineRight     guibg=#3e4452 guifg=#abb2bf ctermfg=145 ctermbg=238
  highlight default SimpleLineRightSep  guifg=#3e4452 guibg=#282c34 ctermfg=238 ctermbg=235

  # Position section
  highlight default SimpleLinePos       guibg=#61afef guifg=#282c34 gui=bold ctermfg=235 ctermbg=75 cterm=bold
  highlight default SimpleLinePosSep    guifg=#61afef guibg=#3e4452 ctermfg=75 ctermbg=238

  # Git
  highlight default SimpleLineGit       guibg=#3e4452 guifg=#e5c07b ctermfg=180 ctermbg=238

  # Per-file hunk counts from simplegit (added/changed/removed lines)
  highlight default SimpleLineHunks     guibg=#3e4452 guifg=#98c379 ctermfg=114 ctermbg=238

  # LSP (simplecc)
  highlight default SimpleLineLSP       guibg=#3e4452 guifg=#56b6c2 ctermfg=73 ctermbg=238

  # Remote workspace (simpleremote)
  highlight default SimpleLineRemote    guibg=#3e4452 guifg=#c678dd ctermfg=176 ctermbg=238

  # Macro recording indicator
  highlight default SimpleLineRec       guibg=#e06c75 guifg=#282c34 gui=bold ctermfg=235 ctermbg=168 cterm=bold
  highlight default link SimpleLineSelections SimpleLineLSP
  highlight default link SimpleLineView SimpleLineLSP
  highlight default link SimpleLineZoom SimpleLineGit
  highlight default link SimpleLineResults SimpleLineSearch
  highlight default link SimpleLineBreadcrumb SimpleLineLSP

  # Diagnostics
  highlight default SimpleLineDiagError guibg=#3e4452 guifg=#e06c75 ctermfg=168 ctermbg=238
  highlight default SimpleLineDiagWarn  guibg=#3e4452 guifg=#e5c07b ctermfg=180 ctermbg=238
  highlight default link SimpleLineDiagInfo SimpleLineLSP
  highlight default link SimpleLineDiagHint SimpleLineMid

  # Search count
  highlight default SimpleLineSearch    guibg=#3e4452 guifg=#98c379 ctermfg=114 ctermbg=238

  # Inactive
  highlight default SimpleLineInactive  guibg=#282c34 guifg=#5c6370 ctermfg=241 ctermbg=235

  # Tabline (uses default links, actual colors set by SimpleTablineApplyHL)
enddef

# =============================================================
# Statusline builder
# =============================================================
# ----------- Built-in segments -----------
#
# Each built-in returns its whole rendered chunk — highlight group, text and the
# separator glyph that follows it — because the separator belongs to the segment
# that emits it: a powerline wedge is drawn in one section's colour on the next
# section's background, so a segment that returned bare text would leave the
# walk below guessing which two groups meet.  That is also why the golden
# strings in tests/vim/sections.vim pin the separators rather than only the
# order.
#
# Built-ins are `raw`: they legitimately emit Vim format items (%f, %l:%c,
# %{...}) and must not be escaped.  They are a closed set for exactly that
# reason — a user-supplied segment always goes through RenderEscape(), and
# letting a registration take a built-in name would hand a user's return value
# the raw treatment, turning a layout option into a format-injection hole.

def SegMode(): string
  var spec = ModeSpec()
  return '%#' .. spec[1] .. '# ' .. spec[0] .. ' %#' .. spec[2] .. '#' .. s_sep_l
enddef

# VimrcZoom can only restore a snapshot of the same screen and split tree.
# Avoid walking the tree on ordinary redraws, including unzoomed splits.
def HasZoom(tab: number): bool
  var zoom = gettabvar(tab, 'vimrc_zoom', {})
  if type(zoom) != v:t_dict || empty(zoom)
    return false
  endif
  var screen = get(zoom, 'screen', [])
  var layout = get(zoom, 'layout', [])
  return type(screen) == v:t_list && screen ==# [&columns, &lines]
        \ && type(layout) == v:t_list && layout ==# winlayout(tab)
enddef

def SegView(): string
  if !ConfBool('simpleline_show_view', false)
    return ''
  endif
  var tabs = tabpagenr('$')
  if tabs == 1 && winnr('$') == 1
    return ''
  endif
  var width = StatusWidth()
  if width < 32
    return ''
  endif
  var target = get(g:, 'statusline_winid', win_getid())
  if type(target) != v:t_number
    return ''
  endif
  var [tab, win] = win_id2tabwin(target)
  if tab == 0 || win == 0
    return ''
  endif
  var splits = tabpagewinnr(tab, '$') > 1
  var out = ''
  if width >= 56
    var label = tabs > 1 ? ' T' .. tab : ''
    if splits
      label ..= ' W' .. win
    endif
    out = '%#SimpleLineView#' .. label .. ' '
  endif
  if splits && HasZoom(tab)
    out ..= '%#SimpleLineZoom# ZOOM '
  endif
  return out
enddef

def SegRecording(): string
  var recording = RecordingStr()
  return recording ==# '' ? '' : '%#SimpleLineRec# ' .. RenderEscape(recording) .. ' '
enddef

def SegSelections(): string
  if !ConfBool('simpleline_show_selections', true) || !exists('*simplemulti#Summary')
    return ''
  endif
  try
    var summary: any = simplemulti#Summary(TargetBufnr())
    if type(summary) == v:t_dict
      var count = PositiveCount(get(summary, 'count', 0))
      var primary = PositiveCount(get(summary, 'primary', 0))
      if primary > 0 && primary <= count
        return printf('%%#SimpleLineSelections# SEL %d/%d ', primary, count)
      endif
    endif
  catch
    # An optional external provider must not break the statusline.
  endtry
  return ''
enddef

def SegGit(): string
  var git = GitStr()
  return git ==# '' ? '' : '%#SimpleLineGit# ' .. git .. ' '
enddef

# Per-file hunk counts, when simplegit is there to provide them.  They sit in
# their own group next to the repository segment precisely because they count
# something else: lines in this file, not files in the worktree.
def SegHunks(): string
  var hunks = HunkStr()
  return hunks ==# '' ? '' : '%#SimpleLineHunks# ' .. hunks .. ' '
enddef

# Diagnostics (coc.nvim / SimpleCC / ALE / vim-lsp)
def SegDiagnostics(): string
  if !ConfBool('simpleline_show_diagnostics', true)
    return ''
  endif
  var diag = DiagnosticCounts()
  var out = ''
  if diag.error > 0
    out ..= '%#SimpleLineDiagError# E:' .. diag.error .. ' '
  endif
  if diag.warning > 0
    out ..= '%#SimpleLineDiagWarn# W:' .. diag.warning .. ' '
  endif
  if ConfBool('simpleline_show_diagnostic_details', false)
    if diag.info > 0
      out ..= '%#SimpleLineDiagInfo# I:' .. diag.info .. ' '
    endif
    if diag.hint > 0
      out ..= '%#SimpleLineDiagHint# H:' .. diag.hint .. ' '
    endif
  endif
  return out
enddef

# The two legacy segment lists.  They keep their own ' text ' padding, which the
# section walk does not apply to its own entries: this rendering predates
# sections and users' lines are built around it.
def RenderCustomList(config_name: string, default_hl: string): string
  var out = ''
  for segment in CustomSegments(config_name, default_hl)
    out ..= '%#' .. segment.hl .. '# ' .. segment.text .. ' '
  endfor
  return out
enddef

# User-provided left segments sit beside Git/diagnostics, before the filename
# truncation point.  This makes project/task state visible without competing
# with file metadata and position on the right.
def SegCustomLeft(): string
  return RenderCustomList('simpleline_custom_left', 'SimpleLineMid')
enddef

def SegCustomRight(): string
  return RenderCustomList('simpleline_custom_right', 'SimpleLineRight')
enddef

# JVide's compact layout keeps running tests, paused debugging and large-file
# warnings visible. Bound the combined text so a long task name cannot consume
# the filename and position. Explicit custom_right/search layouts keep their
# full rendering, and the smallest splits retain only editing essentials.
def SegCompactStatus(): string
  return CompactStatus(StatusWidth())
enddef

def CompactStatus(available: number): string
  var width = StatusWidth()
  if width < 55 || available < 4
    return ''
  endif
  var budget = min([30, width - 35, available])
  var search = width >= 70 ? SearchStr() : ''
  if strdisplaywidth(search) > min([10, budget - 2])
    search = ''
  endif
  var remaining = budget - (empty(search) ? 0 : strdisplaywidth(search) + 2)
  var out = ''
  for segment in CustomSegments('simpleline_custom_right', 'SimpleLineRight')
    # CustomSegments already escapes literal percent signs for a statusline.
    # Measure and shorten the visible text before restoring that escaping.
    var text = substitute(segment.text, '%%', '%', 'g')
    # The full debugger hint remains available in the ordinary layout.
    text = substitute(text, ' · Space dv$', '', '')
    var cells = strdisplaywidth(text)
    if remaining < 4
      break
    endif
    if cells + 2 > remaining
      var clipped = ''
      var hint = strdisplaywidth('…') == 1 ? '…' : '~'
      for ch in text
        if strdisplaywidth(clipped .. ch .. hint) > remaining - 2
          break
        endif
        clipped ..= ch
      endfor
      text = clipped .. hint
    endif
    out ..= '%#' .. segment.hl .. '# ' .. RenderEscape(text) .. ' '
    remaining -= strdisplaywidth(text) + 2
  endfor
  if !empty(search)
    out ..= '%#SimpleLineSearch# ' .. search .. ' '
  endif
  return out
enddef

# Middle: filename.  %< marks the truncation point so a long path is shortened
# here instead of Vim eating the mode/git segments from the left.
def SegFilename(): string
  return '%#SimpleLineMid# ' .. RenderEscape(FtIcon()) .. '%<' .. StatusFilename()
        \ .. '%( %m%r%)' .. '%#SimpleLineMidSep#' .. s_sep_l
enddef

# Prefer complete names, innermost first. Cap each read before strtrans():
# a single Markdown heading can be as large as the rest of the document.
def BreadcrumbText(parts: list<any>, width: number): string
  var separator = get(g:, 'simpletreesitter_breadcrumb_separator', ' > ')
  var sep = type(separator) == v:t_string ? strtrans(strcharpart(separator, 0, width, 1)) : ' > '
  var result = ''
  var remaining = width
  var i = len(parts) - 1
  while i >= 0 && remaining > 0
    var value = parts[i]
    if type(value) != v:t_string || value ==# ''
      return ''
    endif
    var name = strtrans(strcharpart(value, 0, remaining + 1, 1))
    var cells = strdisplaywidth(name)
    if cells > remaining
      if result !=# ''
        break
      endif
      var hint = strdisplaywidth('…') == 1 ? '…' : '~'
      for ch in name
        remaining -= strdisplaywidth(ch)
        if remaining < 1
          break
        endif
        result ..= ch
      endfor
      return result .. hint
    endif
    result = name .. (result ==# '' ? '' : sep .. result)
    remaining -= cells + strdisplaywidth(sep)
    i -= 1
  endwhile
  return result
enddef

def SegBreadcrumb(): string
  if !ConfBool('simpleline_show_breadcrumb', true) || !exists('*simpletreesitter#BreadcrumbParts')
    return ''
  endif
  var width = StatusWidth()
  var budget = min([ConfNumber('simpleline_breadcrumb_width', 36), width / 4])
  if width < ConfNumber('simpleline_compact_width', 80) || budget < 2
    return ''
  endif
  var winid = get(g:, 'statusline_winid', win_getid())
  try
    # Only the already-loaded cache accessor. Never request symbols, enable
    # a parser, switch windows or read source text during a statusline redraw.
    var parts: any = call('simpletreesitter#BreadcrumbParts', [winid])
    if type(parts) == v:t_list && !empty(parts)
      var text = BreadcrumbText(parts, budget)
      return text ==# '' ? '' : '%#SimpleLineBreadcrumb# ' .. RenderEscape(text) .. ' '
    endif
  catch
    # A missing or incompatible optional provider leaves the segment blank.
  endtry
  return ''
enddef

# Search count while highlighting is active
def SegSearch(): string
  var search = SearchStr()
  return search ==# '' ? '' : '%#SimpleLineSearch# ' .. search .. ' '
enddef

# Read only numeric list metadata. Collecting list entries
# on every cursor move would copy entire compiler logs into the redraw path.
def SegResults(): string
  if !ConfBool('simpleline_show_results', true)
    return ''
  endif
  var winid = get(g:, 'statusline_winid', win_getid())
  if type(winid) != v:t_number || win_id2win(winid) == 0
    return ''
  endif
  var kind = getbufvar(winbufnr(winid), '&buftype')
  if kind !=# '' && kind !=# 'acwrite' && kind !=# 'quickfix'
    return ''
  endif
  var history = ConfBool('simpleline_show_result_history', false)
  var hidden = kind !=# 'quickfix' && ConfBool('simpleline_show_hidden_results', false)
  var fields = {idx: 0, size: 0, winid: 0}
  if history
    fields.nr = 0
  endif
  var parts: list<string> = []
  for [label, info] in [['QF', getqflist(fields)], ['LL', getloclist(winid, fields)]]
    if get(info, 'size', 0) <= 0 || (!hidden && info.winid <= 0)
        || (kind ==# 'quickfix' && info.winid != winid)
      continue
    endif
    var stack = ''
    if history
      var last = label ==# 'QF' ? getqflist({nr: '$'}) : getloclist(winid, {nr: '$'})
      if get(last, 'nr', 0) > 1
        stack = printf('[%d/%d]', info.nr, last.nr)
      endif
    endif
    add(parts, printf('%s%s %d/%d', label, stack, info.idx, info.size))
  endfor
  return empty(parts) ? '' : '%#SimpleLineResults# ' .. join(parts, ' ') .. ' '
enddef

# LSP status (simplecc compatibility provider)
def SegLsp(): string
  var lsp = get(g:, 'simplecc_status', '')
  if !ConfBool('simpleline_show_lsp', true) || type(lsp) != v:t_string || lsp ==# ''
    return ''
  endif
  return '%#SimpleLineLSP# ' .. RenderEscape(lsp) .. ' '
enddef

# The simpleremote workspace: 'ssh:host:project@12ms' from
# g:SimpleRemoteStatusline() while a connection is up, 'connecting ...' while
# the handshake runs, nothing at all when simpleremote is absent or
# disconnected — which is what keeps the default layout byte-identical for
# everyone else.  It reads two globals and one printf-cheap accessor; nothing
# here may talk to a daemon, this runs on every redraw.
def RemoteStr(): string
  if !ConfBool('simpleline_show_remote', true)
    return ''
  endif
  var status = get(g:, 'simpleremote_status', '')
  if type(status) != v:t_string || status ==# '' || status ==# 'disconnected'
    return ''
  endif
  var text = ''
  if exists('*g:SimpleRemoteStatusline')
    try
      var value = g:SimpleRemoteStatusline()
      text = type(value) == v:t_string ? value : ''
    catch
      DebugLog('g:SimpleRemoteStatusline() threw: ' .. v:exception)
    endtry
  endif
  if text ==# ''
    text = status
  endif
  # The accessor names the workspace as soon as a connection is attempted, so
  # "connecting" is the status' word, not its.
  if status =~# '^connecting' && text !~# '^connecting'
    text = 'connecting ' .. text
  endif
  if IsCompact()
    # The latency suffix goes the way of ahead/behind in a narrow window.
    text = substitute(text, '@\d\+ms$', '', '')
  endif
  return text
enddef

def SegRemote(): string
  var remote = RemoteStr()
  return remote ==# '' ? '' : '%#SimpleLineRemote# ' .. RenderEscape(remote) .. ' '
enddef

# Right metadata progressively disappears in compact windows.
def SegMetadata(): string
  return Metadata(false)
enddef

def Metadata(literal: bool): string
  var compact = IsCompact()
  var metadata: list<string> = []
  if !compact && ConfBool('simpleline_show_filetype', true)
    metadata->add(literal ? RenderEscape(empty(&filetype) ? '-' : &filetype)
        : '%{&filetype ==# "" ? "-" : &filetype}')
  endif
  if !compact && ConfBool('simpleline_show_encoding', true)
    metadata->add(literal ? RenderEscape(empty(&fileencoding) ? &encoding : &fileencoding)
        : '%{&fileencoding !=# "" ? &fileencoding : &encoding}')
  endif
  if !compact && ConfBool('simpleline_show_fileformat', true)
    metadata->add(literal ? RenderEscape(&fileformat) : '%{&fileformat}')
  endif
  if empty(metadata)
    return ''
  endif
  return '%#SimpleLineRightSep#' .. s_sep_r
        \ .. '%#SimpleLineRight# ' .. join(metadata, ' ' .. s_subsep_r .. ' ') .. ' '
enddef

def SegPosition(): string
  if !ConfBool('simpleline_show_position', true)
    return ''
  endif
  return '%#SimpleLinePosSep#' .. s_sep_r .. '%#SimpleLinePos# %l:%c %p%% '
enddef

# The built-in table, built on first use.  Vim9 type-checks a script-level
# assignment while the script is being sourced, and checking a
# `dict<func(): string>` literal compiles every function in it — SegFilename()
# reaches StatusFilename(), which reaches TreeRoot() several hundred lines
# further down, so a literal here fails to source with E117.  Deferring the
# table to the first redraw compiles it against the finished script instead.
var s_segments: dict<func(): string> = {}

def Segments(): dict<func(): string>
  if empty(s_segments)
    s_segments = {
      mode: SegMode,
      view: SegView,
      remote: SegRemote,
      recording: SegRecording,
      selections: SegSelections,
      git: SegGit,
      hunks: SegHunks,
      diagnostics: SegDiagnostics,
      custom_left: SegCustomLeft,
      filename: SegFilename,
      breadcrumb: SegBreadcrumb,
      search: SegSearch,
      results: SegResults,
      lsp: SegLsp,
      custom_right: SegCustomRight,
      compact_status: SegCompactStatus,
      metadata: SegMetadata,
      position: SegPosition,
    }
  endif
  return s_segments
enddef

# Segments contributed by the user or a sibling plugin, in the same
# {fn, hl, compact} shape as g:simpleline_custom_left.  Kept in a separate
# dictionary from the built-ins so that a registration can never shadow one and
# inherit the raw, unescaped rendering that goes with it.
var s_user_segments: dict<dict<any>> = {}
# Names in a layout that resolved to nothing, so :SimpleLineHealth can answer
# "why is that segment missing" — a typo would otherwise render as silence.
var s_unknown_segments: dict<bool> = {}

# The default layout, and the one thing this whole mechanism must not change:
# walking it produces the statusline byte for byte as the hardcoded builder did.
# tests/vim/sections.vim pins that against a golden string.
const DEFAULT_SECTIONS: dict<list<any>> = {
  left: ['mode', 'view', 'remote', 'recording', 'selections', 'git', 'hunks', 'diagnostics', 'custom_left', 'filename', 'breadcrumb'],
  right: ['search', 'results', 'lsp', 'custom_right', 'metadata', 'position'],
}

export def RegisterSegment(name: string, spec: dict<any>)
  if name !~# '^\w\+$'
    DebugLog('segment name must be a word, got ' .. VisibleText(name))
    return
  endif
  if has_key(Segments(), name)
    DebugLog('refusing to redefine the built-in segment ' .. name)
    return
  endif
  if !has_key(spec, 'fn')
    DebugLog('segment ' .. name .. ' needs an fn')
    return
  endif
  # A copy: a caller that later mutates the dict it passed in would otherwise be
  # changing what every redraw evaluates.
  s_user_segments[name] = copy(spec)
enddef

export def SegmentNames(): list<string>
  return sort(keys(Segments()) + keys(s_user_segments))
enddef

# One label per entry, for the health report: an inline dict has no name of its
# own, and printing the dict would put a user function name in a diagnostic that
# is routinely pasted into a bug report.
def SectionNames(entries: list<any>): list<string>
  return mapnew(entries, (_, v) => type(v) == v:t_string ? v : '<inline>')
enddef

# Keep only the sides that are actually lists.  Anything else — a typo, a string,
# a half-written dict — is dropped here rather than in the redraw, where the
# error would repeat on every screen update.
def ValidSections(value: any): dict<list<any>>
  if type(value) != v:t_dict
    return {}
  endif
  var out: dict<list<any>> = {}
  for side in ['left', 'right']
    var entries = get(value, side, null)
    if type(entries) == v:t_list
      out[side] = entries
    endif
  endfor
  return out
enddef

# A per-filetype layout wins over compact, then global, then the default.
# Each is merged over the one below it side by side, so overriding only `right`
# leaves the left side at its default instead of blanking it; `left: []` is an
# explicit empty layout and does blank it.
def ResolveSections(compact: bool = IsCompact()): dict<list<any>>
  var sections = copy(DEFAULT_SECTIONS)
  sections->extend(ValidSections(get(g:, 'simpleline_sections', {})))
  if compact
    sections->extend(ValidSections(get(g:, 'simpleline_sections_compact', {})))
  endif
  var by_kind = get(g:, 'simpleline_sections_filetype', {})
  if type(by_kind) != v:t_dict || empty(by_kind)
    return sections
  endif
  # 'buftype' is the fallback key so that every scratch, quickfix or terminal
  # buffer can share one layout without naming each filetype that lands in one.
  var target = TargetBufnr()
  for key in [getbufvar(target, '&filetype'), getbufvar(target, '&buftype')]
    if type(key) == v:t_string && key !=# '' && has_key(by_kind, key)
      sections->extend(ValidSections(by_kind[key]))
      break
    endif
  endfor
  return sections
enddef

def RenderSection(entries: list<any>, default_hl: string, compact: bool): string
  var out = ''
  for entry in entries
    if type(entry) == v:t_dict
      # An inline segment: the same shape g:simpleline_custom_left takes, so a
      # one-off needs no registration.  It carries its own leading pad and no
      # trailing one — every segment in a layout opens with a group and a
      # space, so a trailing pad would double up between neighbours.
      var inline = CustomSegment(entry, default_hl, compact)
      if !empty(inline)
        out ..= '%#' .. inline.hl .. '# ' .. inline.text
      endif
      continue
    endif
    if type(entry) != v:t_string
      DebugLog('section entry must be a segment name or a dict')
      continue
    endif
    if has_key(Segments(), entry)
      var Builtin: func(): string = Segments()[entry]
      out ..= Builtin()
      continue
    endif
    if has_key(s_user_segments, entry)
      var registered = CustomSegment(s_user_segments[entry], default_hl, compact)
      if !empty(registered)
        out ..= '%#' .. registered.hl .. '# ' .. registered.text
      endif
      continue
    endif
    if !has_key(s_unknown_segments, entry)
      s_unknown_segments[entry] = true
      DebugLog('unknown statusline segment ' .. VisibleText(entry)
            \ .. '; known: ' .. join(SegmentNames(), ', '))
    endif
  endfor
  return out
enddef

# Only the two layouts shipped with JVide opt in. A filetype override, an
# inline provider or an explicit Nerd Font theme keeps the regular builder.
def TerminalLayout(sections: dict<list<any>>): bool
  return ConfBool('simpleline_terminal_ui', false) && !ConfBool('simpleline_nerdfont', true)
      && (sections ==# DEFAULT_SECTIONS || sections ==# {
        left: ['mode', 'view', 'remote', 'recording', 'selections', 'diagnostics', 'filename'],
        right: ['compact_status', 'position'],
      })
enddef

# charcol() and virtcol() scan up to the endpoint on each redraw. Beyond
# this byte column, keep the row count even for a one-line minified file.
const MAX_SELECTION_COLUMN = 20000

def VisualSize(): string
  var kind = mode()
  var rows = abs(line('.') - line('v')) + 1
  var measure = max([col('.'), col('v')]) <= MAX_SELECTION_COLUMN
  if measure && (kind ==# "\<C-V>" || kind ==# "\<C-S>")
    # The $ motion selects through each line end, not a fixed-width block.
    if getcurpos()[4] == v:maxcol
      return rows .. 'xEOL'
    endif
    var a = virtcol('v', true)
    var b = virtcol('.', true)
    var cols = max([a[1], b[1]]) - min([a[0], b[0]]) + 1
    if &selection ==# 'exclusive'
      # Vim's getvcols() orders endpoints by document position. Only
      # exclude the later cell if it starts beyond the earlier cell.
      if line('v') > line('.') || (rows == 1 && a[0] > b[0])
        [a, b] = [b, a]
      endif
      if b[0] > a[1]
        cols = b[0] - a[0]
      endif
    endif
    return rows .. 'x' .. cols
  endif
  if kind ==# 'v' || kind ==# 's'
    if rows == 1 && measure
      var count = abs(charcol('.') - charcol('v'))
      if &selection !=# 'exclusive' || count == 0
        count += 1
      endif
      return count .. (count == 1 ? ' char' : ' chars')
    endif
    if rows > 1 && &selection ==# 'exclusive' && col(line('.') > line('v') ? '.' : 'v') == 1
      rows -= 1
    endif
  endif
  return rows .. (rows == 1 ? ' line' : ' lines')
enddef

# Only JVide's direct SGR sessions install the release handler. Keep the
# middle of the status line free for resizing and make no global mouse maps.
def StatusLink(id: number, text: string): string
  if !has('statusline_click') || !exists('*g:VimrcStatusPress') || !ConfBool('simpleline_clickable', true)
    return text
  endif
  var buf = TargetBufnr()
  if (id == 1 && (empty(bufname(buf)) || !exists(':SimpleRemoteTreeReveal')))
      || (id == 2 && !exists(':VimrcGoLine'))
      || (!empty(getbufvar(buf, '&buftype')) && bufname(buf) !~# '^remote://')
    return text
  endif
  return '%' .. id .. '[VimrcStatusPress]' .. text .. '%[]'
enddef

def TerminalStatusline(compact: bool): string
  var width = StatusWidth()
  var spec = ModeSpec()
  var tiny = width < 30
  var label = tiny ? spec[0][0] : get({'V': 'V-LINE', "\<C-V>": 'V-BLOCK'}, mode(), spec[0])
  if spec[1] ==# 'SimpleLineVisual' && width >= 44 && ConfBool('simpleline_show_selections', true)
    label ..= '  ' .. VisualSize()
  endif
  var mode = '%#' .. spec[1] .. '# ' .. label .. ' '
  var position = ''
  # Reserve the tail of the path and its flags before optional providers.
  # Vim's %< handles the actual truncation, including wide characters.
  var room = width - len(label) - 4 - min([16, width / 4])
  if ConfBool('simpleline_show_position', true)
    position = '%#SimpleLinePos#' .. StatusLink(2, ' %l:%c' .. (width >= 44 ? ' %p%% ' : ' '))
    room -= len(line('.') .. ':' .. col('.')) + (width >= 44 ? 7 : 2)
  endif
  var filename = '%#SimpleLineMid#' .. (tiny ? '' : ' ') .. StatusLink(1, '%<' .. StatusFilename())
  if tiny
    var flags = (&modified ? '+' : '') .. (&readonly || !&modifiable ? 'RO' : '')
    filename ..= '%#SimpleLineDiagWarn#' .. flags
    room -= len(flags)
  else
    filename ..= '%#SimpleLineDiagWarn#%( %m%r%) '
    room -= (&modified || !&modifiable ? 4 : 0) + (&readonly ? 5 : 0)
  endif
  # These chunks contain only highlight switches and escaped literal text.
  # Remove %% first: a filename or branch may itself contain a literal %#.
  def Fit(chunk: string): string
    if empty(chunk) || room <= 0
      return ''
    endif
    var plain = substitute(substitute(chunk, '%%', '*', 'g'), '%#\w\+#', '', 'g')
    var cells = strdisplaywidth(plain)
    if cells > room
      return ''
    endif
    room -= cells
    return chunk
  enddef

  var remote = RemoteStr()
  if !empty(remote) && room >= 5
    var name = BreadcrumbText([remote], min([room - 2, width / 3]))
    mode ..= Fit('%#SimpleLineRemote# ' .. RenderEscape(name) .. ' ')
  endif
  var rec = Fit(SegRecording())
  var multi = Fit(SegSelections())
  var diag = room > 0 ? Fit(SegDiagnostics()) : ''
  var view = Fit(SegView())
  var left = mode .. view .. rec .. multi
  var right = ''
  var trail = ''
  if compact
    right = CompactStatus(room)
  else
    var results = Fit(SegResults())
    var tasks = Fit(SegCustomRight())
    var search = Fit(SegSearch())
    left ..= Fit(SegGit()) .. Fit(SegHunks()) .. Fit(SegCustomLeft())
    trail = Fit(SegBreadcrumb())
    right = search .. results .. Fit(SegLsp()) .. tasks .. Fit(Metadata(true))
  endif
  return left .. diag .. filename .. trail .. '%#SimpleLineMid#%=' .. right .. position
enddef

export def ActiveStatusline(): string
  var compact = IsCompact()
  var sections = ResolveSections(compact)
  if TerminalLayout(sections)
    # :noautocmd sidebar changes can bypass WinLeave. Trust the window
    # Vim is actually drawing so that only one split shows a mode badge.
    return get(g:, 'statusline_winid', win_getid()) == win_getid()
        ? TerminalStatusline(compact) : InactiveStatusline()
  endif
  # '%=' is the only thing the walk itself contributes: everything before it is
  # packed to the left, everything after it pushed to the right end.
  return RenderSection(sections.left, 'SimpleLineMid', compact)
        \ .. '%='
        \ .. RenderSection(sections.right, 'SimpleLineRight', compact)
enddef

export def InactiveStatusline(): string
  var value = '%#SimpleLineInactive#'
  var terminal = ConfBool('simpleline_terminal_ui', false) && TerminalLayout(ResolveSections())
  if terminal
    # Keep the tab/window coordinates in the inactive palette, with no
    # mode badge or active-window colour leaking across the split.
    value ..= substitute(SegView(), '%#\w\+#', '', 'g')
  endif
  var name = '%<' .. StatusFilename()
  value ..= ' ' .. (terminal ? StatusLink(1, name) : name) .. '%( %m%r%) %='
  if ConfBool('simpleline_show_position', true)
    value ..= terminal ? StatusLink(2, ' %l:%c ') : ' %l:%c '
  endif
  return value
enddef

# =============================================================
# Tabline (merged from simpletabline)
# =============================================================

# ----------- Tabline state -----------
var s_pick_mode: bool = false
var s_pick_chars: list<string> = []
var s_char_to_bufnr: dict<number> = {}
# Page anchors are buffer numbers, never positions in a list that can change
# while getcharstr() is waiting. Only selecting a hint changes the editor.
var s_pick_anchor = 0
var s_pick_direction = 0
var s_pick_prev = 0
var s_pick_next = 0
var s_pick_range = ''
var s_idx_to_buf: dict<number> = {}
var s_buf_to_idx: dict<number> = {}
var s_tab_render_root: string = ''
# The remote workspace root simpleremote virtual buffers are shortened
# against; kept beside the local root so both feed the same invalidation.
var s_tab_remote_root: string = ''
var s_tab_name_mode: string = ''
var s_tab_name_cache: dict<string> = {}

# ----------- Per-file Git status -----------
# The daemon reports which paths in the worktree are changed; this turns that
# into "which of the open buffers is one of them".  Resolving a buffer path
# against the repository root costs a path normalization, so the answer is
# cached and thrown away only when the Git payload actually moves — the
# tabline is rebuilt on every redraw, and this feeds its memo key.
var s_git_tick: number = 0
var s_git_mark_tick: number = -1
var s_git_mark_cache: dict<string> = {}
var s_git_mark_groups: dict<string> = {
  M: 'SimpleTablineGitModified',
  A: 'SimpleTablineGitAdded',
  D: 'SimpleTablineGitDeleted',
  U: 'SimpleTablineGitConflict',
}

# ----------- Tabline helpers -----------
def TabConfBool(name: string, default_val: bool): bool
  return ConfBool(name, default_val)
enddef

def TabConfString(name: string, default_val: string): string
  var value = get(g:, name, default_val)
  return type(value) == v:t_string ? value : default_val
enddef

def SupDigit(s: string): string
  if s ==# ''
    return ''
  endif
  var m: dict<string> = {
    '0': '𝟎', '1': '𝟏', '2': '𝟐', '3': '𝟑', '4': '𝟒',
    '5': '𝟓', '6': '𝟔', '7': '𝟕', '8': '𝟖', '9': '𝟗'
  }
  var out = ''
  for ch in split(s, '\zs')
    out ..= get(m, ch, ch)
  endfor
  return out
enddef

def TreeRoot(): string
  var r = ''
  if exists('*simpletree#GetRoot')
    try
      r = simpletree#GetRoot()
    catch
    endtry
  endif
  return type(r) == v:t_string ? r : ''
enddef

def RefreshTabRenderRoot()
  var root = TreeRoot()
  if root ==# '' && ConfBool('simpletabline_fallback_cwd_root', true)
    root = getcwd()
  endif
  # Only drop the cached display names when something they were computed from
  # actually moved.  Clearing unconditionally made the cache dead weight —
  # 'tabline' is re-evaluated on every redraw, so every entry was thrown away
  # and recomputed before it could ever be reused.  The path mode belongs here
  # too: the cache is keyed on buffer and file name only, so without this a
  # mode change kept returning labels shortened under the previous mode.
  var mode = TabConfString('simpletabline_path_mode', 'abbr')
  # The remote root is an input of the same cache: a workspace switch or a
  # remote tree re-root moves it without touching the local root or the mode.
  var remote_root = RemoteRoot()
  if root !=# s_tab_render_root || mode !=# s_tab_name_mode
        \ || remote_root !=# s_tab_remote_root
    s_tab_render_root = root
    s_tab_remote_root = remote_root
    s_tab_name_mode = mode
    s_tab_name_cache = {}
  endif
enddef

def IsWin(): bool
  return has('win32') || has('win64') || has('win95') || has('win32unix')
enddef

def NormPath(p: string): string
  var ap = fnamemodify(p, ':p')
  ap = simplify(substitute(ap, '\\', '/', 'g'))
  var q = substitute(ap, '/\+$', '', '')
  if q ==# ''
    return '/'
  endif
  if q =~? '^[A-Za-z]:$'
    return q .. '/'
  endif
  return q
enddef

def RelToRoot(abs: string, root: string): string
  if abs ==# '' || root ==# ''
    return ''
  endif
  var A = NormPath(abs)
  var R = NormPath(root)
  var aCmp = IsWin() ? tolower(A) : A
  var rCmp = IsWin() ? tolower(R) : R
  if aCmp ==# rCmp
    return fnamemodify(A, ':t')
  endif
  var rprefix = (R ==# '/' || R =~? '^[A-Za-z]:/$') ? R : (R .. '/')
  var rprefixCmp = IsWin() ? tolower(rprefix) : rprefix
  if stridx(aCmp, rprefixCmp) == 0
    return strpart(A, strlen(rprefix))
  endif
  return ''
enddef

def AbbrevRelPath(rel: string): string
  if rel ==# ''
    return rel
  endif
  if exists('*pathshorten')
    try
      return pathshorten(rel)
    catch
    endtry
  endif
  var parts = split(rel, '/')
  if len(parts) <= 1
    return rel
  endif
  var out: list<string> = []
  var i = 0
  while i < len(parts) - 1
    var seg = parts[i]
    if seg ==# '' || seg ==# '.'
      out->add(seg)
    else
      out->add(strcharpart(seg, 0, 1))
    endif
    i += 1
  endwhile
  out->add(parts[-1])
  return join(out, '/')
enddef

def ResolveGitMark(name: string, root: string, files: dict<any>): string
  var rel = RelToRoot(name, root)
  if rel ==# ''
    # The daemon canonicalizes the worktree root, so a buffer opened through a
    # symlinked path only lines up after resolve().  That is a syscall, so it
    # is the fallback rather than the rule.
    rel = RelToRoot(resolve(fnamemodify(name, ':p')), root)
  endif
  if rel ==# ''
    return ''
  endif
  var mark = get(files, rel, '')
  return type(mark) == v:t_string && has_key(s_git_mark_groups, mark) ? mark : ''
enddef

# bufnr (as a string) -> 'M' / 'A' / 'D' / 'U', for the repository the current
# buffer belongs to.  Buffers in another repository simply carry no mark.
def TablineGitMarks(all: list<dict<any>>): dict<string>
  if !TabConfBool('simpletabline_git_status', true) || empty(s_git_cache)
    # Nothing has ever answered, so skip the path work entirely — this runs on
    # every redraw, including for everyone who keeps Git turned off.
    return {}
  endif
  var info = get(s_git_cache, CurrentGitDir(), {})
  var files = get(info, 'files', {})
  var root = get(info, 'repo_root', '')
  if type(files) != v:t_dict || empty(files) || root ==# ''
    return {}
  endif
  if s_git_mark_tick != s_git_tick
    s_git_mark_cache = {}
    s_git_mark_tick = s_git_tick
  endif
  var marks: dict<string> = {}
  for b in all
    var name = get(b, 'name', '')
    if name ==# ''
      continue
    endif
    # The root is part of the key, not just the tick: moving to a buffer in
    # another repository changes which cache entry answers without changing
    # any payload, and a mark resolved against the previous root would
    # otherwise survive the move.
    var key = root .. "\x01" .. b.bufnr .. "\x01" .. name
    var mark: string
    if has_key(s_git_mark_cache, key)
      mark = s_git_mark_cache[key]
    else
      mark = ResolveGitMark(name, root, files)
      if len(s_git_mark_cache) > 512
        s_git_mark_cache = {}
      endif
      s_git_mark_cache[key] = mark
    endif
    if mark !=# ''
      marks[string(b.bufnr)] = mark
    endif
  endfor
  return marks
enddef

# Rendered form of the glyph, escaped and spaced exactly as TabLabelText()
# measures it — the two must agree or the width budget drifts.
def GitIconPart(bufnum: number, marks: dict<string>): string
  var icon = GitMarkIcon(get(marks, string(bufnum), ''))
  return icon ==# '' ? '' : ' ' .. RenderEscape(icon)
enddef

def GitMarkIcon(mark: string): string
  if mark ==# ''
    return ''
  endif
  var icons = get(g:, 'simpletabline_git_status_icons', {})
  if type(icons) != v:t_dict
    return ''
  endif
  var icon = get(icons, mark, '')
  return type(icon) == v:t_string ? icon : ''
enddef

# The current buffer keeps its own highlight: which buffer you are in matters
# more than its Git state, and that state is still shown by the icon.
def TabItemGroup(bufnum: number, is_cur: bool, marks: dict<string>): string
  if is_cur
    return 'SimpleTablineActive'
  endif
  var group = get(s_git_mark_groups, get(marks, string(bufnum), ''), '')
  return group ==# '' ? 'SimpleTablineInactive' : group
enddef

# ----------- Powerline separator transitions -----------
# A powerline separator is a wedge cut from the left item's background and laid
# over the right item's, so the *pair* of neighbouring groups decides its two
# colours.  The fixed SimpleTab*To* groups that g:SimpleTablineApplyHL() derives
# cover the three-way Fill/Active/Inactive world that existed before per-file
# Git marks — an inactive buffer can now be painted with DiffChange's
# background, and a wedge still cut from TabLine's leaves a visible notch on
# both sides of every marked buffer.  Pairs involving a Git group are therefore
# synthesized here; every pre-Git pair keeps its own named group, which a user
# may have overridden by hand.
var s_sep_groups: dict<bool> = {}

def GroupBg(name: string): list<string>
  var id = synIDtrans(hlID(name))
  var gui = synIDattr(id, 'bg#', 'gui')
  var ctm = synIDattr(id, 'bg', 'cterm')
  # The same guards the tabline's own derivation uses: an unset attribute comes
  # back empty, and a cterm colour can come back as the pseudo-value 'fg'/'bg',
  # which :highlight will not accept.
  if gui ==# ''
    gui = 'NONE'
  endif
  if ctm ==# '' || ctm =~# '^\D'
    ctm = 'NONE'
  endif
  return [gui, ctm]
enddef

def IsGitGroup(name: string): bool
  return name =~# '^SimpleTablineGit'
enddef

# Named deterministically from the pair: the rendered tabline is memoized, and
# a group name that changed between two renders of the same state would leave
# the cached string pointing at colours nobody has defined.
def DerivedSepGroup(left: string, right: string): string
  var name = 'SimpleTabX' .. substitute(left, '^SimpleTabline', '', '')
        \ .. 'To' .. substitute(right, '^SimpleTabline', '', '')
  if has_key(s_sep_groups, name)
    return name
  endif
  var lbg = GroupBg(left)
  var rbg = GroupBg(right)
  execute 'highlight ' .. name
        \ .. ' guifg=' .. lbg[0] .. ' guibg=' .. rbg[0]
        \ .. ' ctermfg=' .. lbg[1] .. ' ctermbg=' .. rbg[1]
  s_sep_groups[name] = true
  return name
enddef

# [highlight group, glyph] for the separator between two items; the fill group
# stands in for "no item" at either edge of the bar.
def TabSepPart(left: string, right: string): list<string>
  var derived = IsGitGroup(left) || IsGitGroup(right)
  if left ==# right
    # A run of items sharing one background gets the thin sub-separator: a
    # hairline in the fill colour, since a wedge would be invisible.
    return [derived ? DerivedSepGroup('SimpleTablineFill', right)
      \ : 'SimpleTabInactSep', s_subsep_l]
  endif
  if derived
    return [DerivedSepGroup(left, right), s_sep_l]
  endif
  if left ==# 'SimpleTablineFill'
    return [right ==# 'SimpleTablineActive'
      \ ? 'SimpleTabFillToAct' : 'SimpleTabFillToInact', s_sep_l]
  endif
  if right ==# 'SimpleTablineFill'
    return [left ==# 'SimpleTablineActive'
      \ ? 'SimpleTabActToFill' : 'SimpleTabInactToFill', s_sep_l]
  endif
  return [left ==# 'SimpleTablineActive'
    \ ? 'SimpleTabActToInact' : 'SimpleTabInactToAct', s_sep_l]
enddef

# A normal buffer, or a simpleremote virtual one: remote:// buffers carry
# 'buftype' acwrite because their reads and writes go through a channel, but
# they are files being edited, and in virtual mode they are the only files —
# a tabline that dropped them would be empty for the whole session.
def IsEligibleBuffer(bn: number): bool
  if bn <= 0 || bufexists(bn) == 0
    return false
  endif
  var bt = getbufvar(bn, '&buftype')
  if type(bt) != v:t_string || (bt !=# '' && !IsRemoteVirtualBuffer(bn))
    return false
  endif
  var use_listed = TabConfBool('simpletabline_listed_only', true)
  var bl = getbufvar(bn, '&buflisted')
  var is_listed = (type(bl) == v:t_bool) ? bl : (bl != 0)
  return use_listed ? is_listed : true
enddef

# A tree is a navigator, never a file tab. Resolve its editor in this tab
# page only, even when another tab page is displaying the same tree buffer.
def TabEditor(): number
  if &filetype !=# 'simpletree' && &filetype !=# 'simpleremotetree'
    return win_getid()
  endif
  var previous = winnr('#')
  if previous > 0 && IsEligibleBuffer(winbufnr(previous))
    return win_getid(previous)
  endif
  var remembered = get(t:, 'simpletree_target_winid', 0)
  if type(remembered) == v:t_number && remembered > 0
      && win_id2win(remembered) > 0 && IsEligibleBuffer(winbufnr(remembered))
    return remembered
  endif
  for nr in range(1, winnr('$'))
    if IsEligibleBuffer(winbufnr(nr))
      return win_getid(nr)
    endif
  endfor
  return 0
enddef

def OpenTabBuffer(target: number)
  var editor = TabEditor()
  if TabConfBool('simpletabline_terminal_ui', false)
    # A file already open beside us has its own cursor and scroll position.
    # Prefer the current view if the same file occupies several splits.
    if editor > 0 && winbufnr(editor) == target
      if editor != win_getid()
        win_gotoid(editor)
      endif
      return
    endif
    for id in win_findbuf(target)
      if win_id2win(id) > 0 && empty(win_gettype(id)) && !getwinvar(id, '&previewwindow')
          && !getwinvar(id, '&diff')
        win_gotoid(id)
        return
      endif
    endfor
  endif
  if editor == 0
    execute 'botright vertical sbuffer ' .. target
  elseif editor == win_getid() || win_gotoid(editor)
    execute 'buffer ' .. target
    if TabConfBool('simpletabline_terminal_ui', false) && win_getid() == editor
        && bufnr() == target && exists('*g:VimrcRestoreBufferView')
      g:VimrcRestoreBufferView()
    endif
  endif
enddef

def ListedNormalBuffers(): list<dict<any>>
  var use_listed = TabConfBool('simpletabline_listed_only', true)
  var bis = use_listed ? getbufinfo({'buflisted': 1}) : getbufinfo({'bufloaded': 1})
  var res: list<dict<any>> = []
  # getbufinfo() usually returns buffers in number order. Check while
  # filtering so redraws only pay for a sort when numbers are out of order.
  var ordered = true
  var previous = 0
  for b in bis
    var bn = b.bufnr
    var bt = getbufvar(bn, '&buftype')
    if type(bt) == v:t_string && (bt ==# '' || IsRemoteVirtualBuffer(bn))
      ordered = ordered && bn > previous
      previous = bn
      res->add(b)
    endif
  endfor
  if !ordered
    sort(res, (a, b) => a.bufnr - b.bufnr)
  endif
  if TabConfString('simpletabline_newbuf_side', 'right') ==# 'left'
    reverse(res)
  endif
  return res
enddef

# In a native pane the workspace already names the file. Let Vim show a
# single tab page only when there are multiple buffers to switch between.
# A user-set showtabline=0 or a replacement renderer always takes priority.
export def SyncTablineVisibility()
  if !s_enabled || !s_owns_tabline || &g:tabline !=# '%!simpleline#Tabline()'
      || &showtabline != s_tabline_visibility
    return
  endif
  var compact = get(g:, 'jterm_vim9_connected', false)
    && get(g:, 'vimrc_native_compact_tabs', true) && !s_pick_mode
    && len(ListedNormalBuffers()) <= 1
  var wanted = compact ? 1 : 2
  if &showtabline != wanted
    s_tabline_visibility = wanted
    &showtabline = wanted
  endif
enddef

# BufDelete runs before the buffer leaves the list. Coalesce events from
# :edit, :bdelete and transient plugin windows before counting files.
export def ScheduleTablineVisibility()
  if s_tabline_timer == -1 && s_owns_tabline
      && (get(g:, 'jterm_vim9_connected', false) || TabConfBool('simpletabline_terminal_ui', false))
    s_tabline_timer = timer_start(0, (_) => {
      s_tabline_timer = -1
      if get(g:, 'jterm_vim9_connected', false)
        SyncTablineVisibility()
      elseif s_owns_tabline && &g:tabline ==# '%!simpleline#Tabline()'
        # :badd and deletion of a hidden file leave the editor unchanged.
        # Recompute the visible file labels and close controls nonetheless.
        redrawtabline
      endif
    })
  endif
enddef

def RawBufDisplayName(b: dict<any>): string
  var n = bufname(b.bufnr)
  if n ==# ''
    return '[No Name]'
  endif
  var bmode = TabConfString('simpletabline_path_mode', 'abbr')
  # A remote:// buffer is named by its remote path against the remote root:
  # fnamemodify(':p') leaves the URI as it is, and the local root would never
  # match it, so without this every remote buffer fell to its bare tail.
  var remote = RemoteBufferPath(b.bufnr)
  if bmode ==# 'tail'
    return fnamemodify(remote !=# '' ? remote : n, ':t')
  endif
  var abs = remote !=# '' ? remote : fnamemodify(n, ':p')
  if bmode ==# 'abs'
    return abs
  endif
  var root = remote !=# '' ? s_tab_remote_root : s_tab_render_root
  var rel = (root !=# '') ? RelToRoot(abs, root) : ''
  if rel ==# ''
    return fnamemodify(abs, ':t')
  endif
  if bmode ==# 'rel'
    return rel
  elseif bmode ==# 'abbr'
    return AbbrevRelPath(rel)
  else
    return AbbrevRelPath(rel)
  endif
enddef

def BufDisplayName(b: dict<any>): string
  if has_key(b, 'tab_label')
    return b.tab_label
  endif
  # Keyed on the file name as well as the buffer number: now that entries
  # survive across redraws, a buffer renamed with :file or :saveas has to miss
  # rather than keep showing its old label.
  var key = b.bufnr .. "\x01" .. get(b, 'name', '')
  if has_key(s_tab_name_cache, key)
    return s_tab_name_cache[key]
  endif
  var name = RawBufDisplayName(b)
  if len(s_tab_name_cache) > 4096
    # Entries for wiped buffers are never removed individually; bound the
    # dictionary instead of letting a long session grow it without limit.
    s_tab_name_cache = {}
  endif
  s_tab_name_cache[key] = name
  return name
enddef

# Assign labels on the temporary getbufinfo() records, only on a cache miss.
# A name depends on all open buffers, including those outside the visible run.
# Expand only colliding suffixes, so src/models/config.py and src/metrics/config.py
# get meaningful parent names even though pathshorten() gives both the same text.
def UniqueTabNames(all: list<dict<any>>)
  var groups: dict<list<dict<any>>> = {}
  for b in all
    var path = RemoteBufferPath(b.bufnr)
    if empty(path)
      path = b.name
    endif
    var parts = split(IsWin() ? substitute(path, '\\', '/', 'g') : path, '/')
    b.tab_label = empty(parts) ? '[No Name]' : remove(parts, -1)
    b.tab_dirs = parts
    if !has_key(groups, b.tab_label)
      groups[b.tab_label] = []
    endif
    groups[b.tab_label]->add(b)
  endfor
  var pending = values(groups)
  while !empty(pending)
    var group = remove(pending, -1)
    if len(group) < 2
      continue
    endif
    var parents: dict<list<dict<any>>> = {}
    for b in group
      if empty(b.tab_dirs)
        b.tab_label = '#' .. b.bufnr .. ' ' .. b.tab_label
        continue
      endif
      var parent = remove(b.tab_dirs, -1)
      b.tab_label = parent .. '/' .. b.tab_label
      if !has_key(parents, parent)
        parents[parent] = []
      endif
      parents[parent]->add(b)
    endfor
    pending->extend(values(parents))
  endwhile
enddef

def PlainTabPadding(): string
  return TabConfBool('simpletabline_padding', false) ? ' ' : ''
enddef

def PlainTabLabel(b: dict<any>, current: bool, marks: dict<string>, key: string, pick: bool): string
  var item = '%#' .. TabItemGroup(b.bufnr, current, marks) .. '#'
  var pad = PlainTabPadding()
  var label = item .. pad
  if key !=# ''
    if pick
      label ..= '%#SimpleTablinePickHint#' .. RenderEscape(key) .. item .. pad
    else
      var digit = TabConfBool('simpletabline_superscript_index', true) ? SupDigit(key) : key
      label ..= (current ? '%#SimpleTablineIndexActive#' : '%#SimpleTablineIndex#')
        .. digit .. RenderEscape(TabConfString('simpletabline_key_sep', '')) .. item
    endif
  endif
  label ..= RenderEscape(BufDisplayName(b))
  if TabConfBool('simpletabline_show_modified', true) && get(b, 'changed', 0) == 1
    label ..= ' +'
  endif
  return label .. GitIconPart(b.bufnr, marks) .. pad
enddef

def TabLabelText(
    b: dict<any>,
    key: string,
    pick_mode: bool = false,
    marks: dict<string> = {}
): string
  var name = VisibleText(BufDisplayName(b))
  var powerline = SeparatorStyle() !=# 'plain'
        \ && ConfBool('simpleline_nerdfont', true)
  var sep_key = powerline ? ' '
        \ : (pick_mode ? PlainTabPadding() : VisibleText(TabConfString('simpletabline_key_sep', '')))
  var show_mod = TabConfBool('simpletabline_show_modified', true)
  var mod_mark = (show_mod && get(b, 'changed', 0) == 1) ? ' +' : ''
  var key_txt = key
  if key_txt !=# '' && !pick_mode && TabConfBool('simpletabline_superscript_index', true)
    key_txt = SupDigit(key_txt)
  endif
  var icon = powerline ? VisibleText(BufFtIcon(b.bufnr)) : ''
  var padding = powerline ? '  ' : repeat(PlainTabPadding(), 2)
  # The Git glyph is part of the label, so the width budget accounts for it.
  var git_icon = VisibleText(GitMarkIcon(get(marks, string(b.bufnr), '')))
  var base = padding .. (key_txt !=# '' ? key_txt .. sep_key : '')
        \ .. icon .. name .. mod_mark .. (git_icon ==# '' ? '' : ' ' .. git_icon)
  return base
enddef

def AssignDigitsForVisible(visible: list<number>)
  s_idx_to_buf = {}
  s_buf_to_idx = {}
  var digits: list<number> = []
  for d in range(1, 9)
    digits->add(d)
  endfor
  digits->add(0)
  var i = 0
  var j = 0
  while i < len(visible) && j < len(digits)
    var bn = visible[i]
    if IsEligibleBuffer(bn)
      var dg = digits[j]
      s_idx_to_buf[dg] = bn
      s_buf_to_idx[bn] = dg
      j += 1
    endif
    i += 1
  endwhile
enddef

def CountHidden(): bool
  return TabConfBool('simpletabline_terminal_ui', false)
      && TabConfString('simpletabline_ellipsis', ' … ') ==# ' … '
enddef

# Comparing lexical neighbours suffices to find each longest shared prefix.
# Sort a scratch list on cache misses, leaving buffer and click order intact.
def SharedStarts(names: list<string>): dict<number>
  var starts: dict<number> = {}
  var prev = ''
  var chars: list<string> = []
  for name in sort(names)
    var next = split(name, '\zs')
    var i = 0
    while i < len(chars) && i < len(next) && chars[i] ==# next[i]
      i += 1
    endwhile
    if i > 0
      starts[prev] = max([i, get(starts, prev, 0)])
      starts[name] = i
    endif
    chars = next
    prev = name
  endfor
  return starts
enddef

def FitTabName(name: string, limit: number, common: number): string
  if common > 0 && limit >= 6
    # A centre ellipsis can discard the *only* difference, e.g. the draft
    # or final in report_..._draft_integration.py. Skip shared leading text
    # only when the difference would fall inside that ellipsis.
    var rest = strpart(name, byteidx(name, common))
    if strwidth(rest) > limit / 2 && strwidth(name) - strwidth(rest) >= (limit - 1) / 2
      var hint = strwidth('…') == 1 ? '…' : '~'
      return hint .. jvide#display#Elide(rest, limit - 1)
    endif
  endif
  return jvide#display#Elide(name, limit)
enddef

def ComputeVisible(
    all: list<dict<any>>,
    curbn: number,
    buf_keys: dict<string>,
    pick_mode: bool = false,
    index_capacity: number = 0,
    marks: dict<string> = {}
): dict<any>
  var cols = max([&columns, 1])
  var powerline = SeparatorStyle() !=# 'plain'
        \ && ConfBool('simpleline_nerdfont', true)
  # Measure the whole tab row, ignoring wrap padding in the active split.
  var sep_w = powerline
        \ ? max([1, strwidth(s_sep_l), strwidth(s_subsep_l)])
        \ : strwidth(VisibleText(TabConfString('simpletabline_item_sep', ' | ')))
  # The two counts may have different digit widths. Account for both before
  # fitting filenames, and spend only leftover space on action shortcuts.
  var counted = !pick_mode && CountHidden()
  var ellipsis = strwidth(VisibleText(TabConfString('simpletabline_ellipsis', ' … ')))
  def HiddenWidth(count: number, left: bool): number
    if count <= 0
      return 0
    endif
    return counted ? strwidth(left ? '‹ ' : ' ›') + len(string(count)) : ellipsis
  enddef

  if s_tab_name_mode ==# 'unique'
    UniqueTabNames(all)
  endif

  var cur_idx = -1
  for i in range(len(all))
    if all[i].bufnr == curbn
      cur_idx = i
      break
    endif
  endfor
  if cur_idx < 0
    cur_idx = 0
  endif

  var widths: list<number> = []
  var indexed_widths: list<number> = []
  var i = 0
  while i < len(all)
    var key = get(buf_keys, string(all[i].bufnr), '')
    var txt = TabLabelText(all[i], key, pick_mode, marks)
    var w = strwidth(txt)
    widths->add(w)
    indexed_widths->add(strwidth(TabLabelText(all[i], '8', false, marks)))
    i += 1
  endwhile

  def DisplayWidth(indices: list<number>): number
    if pick_mode && len(indices) > len(s_pick_chars)
      return cols + 1
    endif
    var used = powerline ? strwidth(s_sep_l) * 2 : 0
    var k = 0
    while k < len(indices)
      used += index_capacity > k ? indexed_widths[indices[k]] : widths[indices[k]]
      if k > 0
        used += sep_w
      endif
      k += 1
    endwhile
    if !empty(indices)
      used += HiddenWidth(indices[0], true) + HiddenWidth(len(all) - 1 - indices[-1], false)
    endif
    return used
  enddef

  var all_idx = range(len(all))
  if s_tab_name_mode ==# 'unique' && DisplayWidth(all_idx) > cols
    # Preserve the index, file extension and modified flag. Ordinary names
    # stay whole; leave space for neighbours when one label dominates.
    var terminal = TabConfBool('simpletabline_terminal_ui', false)
    var clipped: list<string> = []
    var edges = powerline ? 2 * strwidth(s_sep_l) : 0
    # Two half-screen filenames plus their keys and spacing never fit.
    # Budget the complete pair, including possible overflow indicators.
    var others = len(all) - 2
    var pair = (cols - sep_w - edges - HiddenWidth(others, true) - HiddenWidth(others - 1, false)) / 2
    for idx in all_idx
      var b = all[idx]
      var cells = strwidth(VisibleText(b.tab_label))
      var padding = (index_capacity > 0 ? indexed_widths[idx] : widths[idx]) - cells
      var reserved = padding + edges + HiddenWidth(idx, true) + HiddenWidth(len(all) - 1 - idx, false)
      var limit = min([max([24, cols / 2]), max([1, cols - reserved])])
      if terminal && len(all) > 1 && pair - padding >= 16
        limit = min([limit, pair - padding])
      endif
      b.tab_limit = limit
      b.tab_cells = cells
      if terminal && cells > limit
        clipped->add(b.tab_label)
      endif
    endfor
    var starts = len(clipped) > 1 ? SharedStarts(clipped) : {}
    var seen: dict<bool> = {}
    for idx in all_idx
      var b = all[idx]
      var name = b.tab_label
      var limit = b.tab_limit
      var label = FitTabName(name, limit, get(starts, name, 0))
      if has_key(seen, label)
        # Two distinct paths can differ only in the omitted middle.
        label = jvide#display#Elide('#' .. b.bufnr .. ' ' .. name, limit)
      endif
      seen[label] = true
      b.tab_label = label
      var saved = b.tab_cells - strwidth(label)
      widths[idx] -= saved
      indexed_widths[idx] -= saved
    endfor
  endif
  var total = DisplayWidth(all_idx)
  if total <= cols
    return {ids: mapnew(all_idx, (_, idx) => all[idx].bufnr), width: total, start: 0}
  endif

  # Initially expand around the current buffer. After paging, start with
  # the first hidden neighbour and fit items in the requested direction.
  var visible_idx: list<number> = [cur_idx]
  var left = pick_mode && s_pick_direction > 0 ? -1 : cur_idx - 1
  var right = pick_mode && s_pick_direction < 0 ? len(all) : cur_idx + 1

  while true
    var added = false
    if right < len(all)
      var with_right = copy(visible_idx)->add(right)
      if DisplayWidth(with_right) <= cols
        visible_idx = with_right
        right += 1
        added = true
      endif
    endif
    if left >= 0
      var with_left = copy(visible_idx)->insert(left, 0)
      if DisplayWidth(with_left) <= cols
        visible_idx = with_left
        left -= 1
        added = true
      endif
    endif
    if !added
      break
    endif
  endwhile

  var visible: list<number> = []
  for j in range(len(visible_idx))
    visible->add(all[visible_idx[j]].bufnr)
  endfor
  return {ids: visible, width: DisplayWidth(visible_idx), start: visible_idx[0]}
enddef

# ----------- Pick mode tabline -----------
def TablinePickMode(): string
  s_char_to_bufnr = {}
  s_pick_prev = 0
  s_pick_next = 0
  s_pick_range = ''
  RefreshTabRenderRoot()
  var all = ListedNormalBuffers()
  if len(all) == 0
    return ''
  endif

  var pick_keys: dict<string> = {}
  var widest_pick = ''
  var widest_pick_width = 0
  for ch in s_pick_chars
    var width = strdisplaywidth(VisibleText(ch))
    if width > widest_pick_width
      widest_pick = ch
      widest_pick_width = width
    endif
  endfor
  for binfo in all
    # Budget every candidate with the widest possible hint. This is monotonic
    # and prevents late-list buffers or mixed-width keys from overflowing.
    pick_keys[string(binfo.bufnr)] = widest_pick
  endfor
  var marks = TablineGitMarks(all)
  var curbn = winbufnr(TabEditor())
  var ids = mapnew(all, (_, b) => b.bufnr)
  if index(ids, s_pick_anchor) < 0
    s_pick_anchor = curbn
    s_pick_direction = 0
  endif
  var visible = ComputeVisible(all, s_pick_anchor, pick_keys, true, 0, marks).ids

  var bynr: dict<dict<any>> = {}
  for binfo in all
    bynr[string(binfo.bufnr)] = binfo
  endfor

  var sep = RenderEscape(TabConfString('simpletabline_item_sep', ' | '))
  var ellipsis = RenderEscape(TabConfString('simpletabline_ellipsis', ' … '))
  var left_omitted = (len(visible) > 0 && visible[0] != all[0].bufnr)
  var right_omitted = (len(visible) > 0 && visible[-1] != all[-1].bufnr)
  if left_omitted || right_omitted
    var first_idx = index(ids, visible[0])
    var end_idx = first_idx + len(visible)
    s_pick_prev = left_omitted ? ids[first_idx - 1] : ids[-1]
    s_pick_next = right_omitted ? ids[end_idx] : ids[0]
    s_pick_range = printf(' %d-%d/%d', first_idx + 1, end_idx, len(ids))
  endif

  var s = ''

  var style = SeparatorStyle()
  var use_powerline = (style !=# 'plain') && ConfBool('simpleline_nerdfont', true)

  var char_idx = 0

  if use_powerline
    # Powerline-style pick mode
    if left_omitted
      s ..= '%#SimpleTablineFill#' .. ellipsis
    endif

    var is_first = true
    var prev_group = 'SimpleTablineFill'

    for vbn in visible
      var k = string(vbn)
      if !has_key(bynr, k)
        continue
      endif
      var b = bynr[k]
      var is_cur = (b.bufnr == curbn)
      var group = TabItemGroup(b.bufnr, is_cur, marks)

      # Powerline separator: its colours come from the two items it sits
      # between, whatever groups those turn out to be.
      var sep_part = TabSepPart(prev_group, group)
      s ..= '%#' .. sep_part[0] .. '#' .. sep_part[1]

      var hint_char = ''
      if char_idx < len(s_pick_chars)
        hint_char = s_pick_chars[char_idx]
        s_char_to_bufnr[hint_char] = b.bufnr
        char_idx += 1
      endif

      var icon = RenderEscape(BufFtIcon(b.bufnr))
      var name = RenderEscape(BufDisplayName(b))
      var show_mod = TabConfBool('simpletabline_show_modified', true)
      var mod_mark = (show_mod && get(b, 'changed', 0) == 1) ? ' +' : ''
      var git_icon = GitIconPart(b.bufnr, marks)
      var grp_item = '%#' .. group .. '#'

      if hint_char !=# '' && len(name) > 0
        s ..= grp_item .. ' %#SimpleTablinePickHint#' .. RenderEscape(hint_char) .. grp_item .. ' ' .. icon .. name .. mod_mark .. git_icon .. ' '
      else
        s ..= grp_item .. ' ' .. icon .. name .. mod_mark .. git_icon .. ' '
      endif

      is_first = false
      prev_group = group
    endfor

    # Right separator
    if !is_first
      var tail_part = TabSepPart(prev_group, 'SimpleTablineFill')
      s ..= '%#' .. tail_part[0] .. '#' .. tail_part[1]
    endif

    if right_omitted
      s ..= '%#SimpleTablineFill#' .. ellipsis
    endif
  else
    # Plain-style pick mode (fallback)
    var pad = PlainTabPadding()
    var first = true
    var prev_is_cur = false

    if left_omitted
      s ..= '%#SimpleTablineInactive#' .. ellipsis
    endif

    for vbn in visible
      var k = string(vbn)
      if !has_key(bynr, k)
        continue
      endif
      var b = bynr[k]
      var is_cur = (b.bufnr == curbn)

      if !first
        var use_cur_sep = empty(pad) && (prev_is_cur || is_cur)
        if use_cur_sep
          s ..= '%#SimpleTablineSepCurrent#' .. sep .. '%#None#'
        else
          s ..= '%#SimpleTablineSep#' .. sep .. '%#None#'
        endif
      endif

      var hint_char = ''
      if char_idx < len(s_pick_chars)
        hint_char = s_pick_chars[char_idx]
        s_char_to_bufnr[hint_char] = b.bufnr
        char_idx += 1
      endif

      s ..= PlainTabLabel(b, is_cur, marks, hint_char, true)
      first = false
      prev_is_cur = is_cur
    endfor

    if right_omitted
      s ..= '%#SimpleTablineInactive#' .. ellipsis .. '%#None#'
    endif
  endif

  s ..= '%#SimpleTablineFill#%='
  return s
enddef

# ----------- Mouse support -----------
# Vim marks a clickable region as %{minwid}[Func] ... %[] and hands the callback
# one dictionary.  The %{minwid}@Func@ ... %X spelling this used to emit is
# Neovim's: to Vim `%@` is a line break and `%X` a tab-close label, so nothing
# was ever clickable and the function name itself was printed into the tabline,
# in the colours of the separator before it.  Builds older than the feature get
# plain labels rather than text they would print.
def ClickSupported(): bool
  return has('statusline_click') == 1
enddef

def ClickRegion(id: number, label: string, handler: string = 'TablineClick'): string
  return '%' .. id .. '[simpleline#' .. handler .. ']' .. label .. '%[]'
enddef

const TAB_TOOLS = [['导航', 'fj', 'VimrcGo'], ['动作', 'vA', 'VimrcActions'],
  ['终端', 'vT', 'JVideTerminals']]

def TreeWindow(): number
  for [i, buf] in items(tabpagebuflist())
    if index(['simpletree', 'simpleremotetree'], getbufvar(buf, '&filetype')) >= 0
      return win_getid(i + 1)
    endif
  endfor
  return 0
enddef

def TreeKey(): string
  var leader = get(g:, 'mapleader', ' ')
  if type(leader) != v:t_string || empty(leader)
    return ''
  endif
  var mapping = maparg(leader .. 'e', 'n', false, true)
  if empty(mapping) || mapping.expr || mapping.rhs !=# '<Plug>(simpleremote-tree-toggle)'
      || maparg('<Plug>(simpleremote-tree-toggle)', 'n') !=# '<Cmd>SimpleRemoteTree<CR>'
    return ''
  endif
  return (leader ==# ' ' ? 'Space ' : keytrans(leader)) .. 'e'
enddef

export def TreeAction(info: dict<any>): number
  if !TabConfBool('simpletabline_terminal_ui', false) || !TabConfBool('simpletabline_clickable', true)
      || get(info, 'button', '') !=# 'l' || get(info, 'nclicks', 1) != 1
      || !empty(get(info, 'mods', '')) || mode(1) !=# 'n' || s_pick_mode
      || !exists(':SimpleRemoteTree')
    return 0
  endif
  var action = get(info, 'minwid', 0)
  if action == 2 || action == 3
    var tree = TreeWindow()
    if tree == 0 || getwinvar(tree, '&filetype') !=# 'simpletree'
        || !exists(':SimpleTreeReveal') || !exists(':SimpleTreeRefresh') || !win_gotoid(tree)
      return 0
    endif
    execute action == 2 ? 'SimpleTreeReveal' : 'SimpleTreeRefresh'
    return 1
  elseif action != 1
    return 0
  endif
  var editor = TabEditor()
  var from_tree = editor > 0 && editor != win_getid()
  execute 'SimpleRemoteTree'
  if from_tree && win_id2win(editor) > 0 && TreeWindow() == 0
    win_gotoid(editor)
  endif
  return 1
enddef

# The folder switch lives next to the left sidebar. Never evict a visible
# file for it. In narrow terminals the text alone remains a click target.
def TreeTool(key: string, opened: bool, sidebar: number, space: number, clickable: bool): list<any>
  var label = ' 目录 '
  var hint = opened && clickable ? '收起' : key
  var width = strwidth(label) + 1
  if !empty(hint) && width + strwidth(hint) + 1 <= space
    width += strwidth(hint) + 1
    label ..= (opened ? '' : '%#SimpleTablineInactive#') .. RenderEscape(hint) .. ' '
  elseif !clickable || width > space
    return ['', 0]
  endif
  var value = (opened ? '%#SimpleTablineActive#' : '%#SimpleTablineAction#') .. label
  value = clickable ? ClickRegion(1, value, 'TreeAction') : value
  # Keep the first file over the editor when the left sidebar fits. Reserve
  # enough room on the right for both menu buttons and the alignment gap.
  var extra = sidebar + 1 - width
  if clickable && extra >= 0 && sidebar + 1 + strwidth('  导航  动作  ') <= space
    var actions = ''
    for [id, name] in [[2, ' 定位 '], [3, ' 刷新 ']]
      if extra < strwidth(name) + 1
        break
      endif
      actions ..= ClickRegion(id, '%#SimpleTablineAction#' .. name, 'TreeAction')
      extra -= strwidth(name)
    endfor
    value ..= '%#SimpleTablineInactive#' .. repeat(' ', extra) .. actions
    width = sidebar + 1
  endif
  return [value .. '%#SimpleTablineFill# ', width]
enddef

# Check the active buffer's mappings before advertising shortcuts. User
# overrides, including a different leader, must survive a config reload.
def ToolKey(tool: list<string>): string
  if tool[2] ==# 'JVideTerminals' && (!exists('*g:VimrcCanPickTerminal') || !g:VimrcCanPickTerminal())
    return ''
  endif
  var leader = get(g:, 'mapleader', ' ')
  if type(leader) != v:t_string || empty(leader) || !exists(':' .. tool[2])
    return ''
  endif
  var mapping = maparg(leader .. tool[1], 'n', false, true)
  if empty(mapping) || mapping.expr || mapping.rhs !=# '<Cmd>' .. tool[2] .. '<CR>'
    return ''
  endif
  return (leader ==# ' ' ? 'Space ' : keytrans(leader)) .. tool[1]
enddef

# F8 toggles the current session, which may also be a workspace job.
# Only suggest it for one current local shell. Otherwise offer a picker.
def ResumeTarget(): list<number>
  if exists('*simpleterminal#HiddenLocals') && exists('*g:VimrcCanResumeTerminal') && g:VimrcCanResumeTerminal()
    var shells = simpleterminal#HiddenLocals()
    if !empty(shells)
      return [shells[0].bufnr, len(shells) == 1 && shells[0].current ? 0 : len(shells)]
    endif
  endif
  return [0, 0]
enddef

def ShellPress(info: dict<any>, choose: bool): number
  var buf = get(info, 'minwid', 0)
  var [target, count] = ResumeTarget()
  if !TabConfBool('simpletabline_terminal_ui', false) || !TabConfBool('simpletabline_clickable', true)
      || get(info, 'button', '') !=# 'l' || get(info, 'nclicks', 1) != 1
      || !empty(get(info, 'mods', '')) || mode(1) !=# 'n' || s_pick_mode
      || type(buf) != v:t_number || buf <= 0 || buf != target || choose != (count > 0)
    return 0
  endif
  return exists('*g:VimrcResumePress') ? g:VimrcResumePress(info, choose) : 0
enddef

export def TablineResume(info: dict<any>): number
  return ShellPress(info, false)
enddef

export def TablineSessions(info: dict<any>): number
  return ShellPress(info, true)
enddef

def TabTools(keys: list<string>, space: number, clickable: bool, resume: number, count: number, hint: bool, can_resume: bool): string
  var room = space - 2
  var tools = ''
  if count > 0
    var label = printf(' 会话 %d ', count)
    if room >= strwidth(label)
      var button = '%#SimpleTablineActive#' .. label
      tools = can_resume ? ClickRegion(resume, button, 'TablineSessions') : button
      room -= strwidth(label)
    endif
  elseif resume > 0
    var caption = hint && room >= strwidth(' 继续 F8 ') ? ' 继续 F8 ' : can_resume ? ' 继续 ' : ' F8 '
    if room >= strwidth(caption) && (can_resume || hint)
      var button = '%#SimpleTablineActive#' .. caption
      tools = can_resume ? ClickRegion(resume, button, 'TablineResume') : button
      room -= strwidth(caption)
    endif
  endif
  for [i, key] in items(keys)
    if empty(key)
      continue
    endif
    var name = ' ' .. TAB_TOOLS[i][0] .. ' '
    var width = strwidth(name .. key .. ' ')
    var label = '%#SimpleTablineAction#' .. name
    # A narrow row can still fit both buttons without their key hints.
    var reserve = clickable && i == 0 && !empty(keys[1]) ? strwidth(' ' .. TAB_TOOLS[1][0] .. ' ') : 0
    if room >= width + reserve
      label ..= '%#SimpleTablineInactive#' .. RenderEscape(key) .. ' '
    elseif clickable && room >= strwidth(name)
      width = strwidth(name)
    else
      break
    endif
    tools ..= clickable ? ClickRegion(i + 1, label, 'TablineAction') : label
    room -= width
  endfor
  return tools
enddef

export def TablineAction(info: dict<any>): number
  var id = get(info, 'minwid', 0)
  if !TabConfBool('simpletabline_terminal_ui', false) || !TabConfBool('simpletabline_clickable', true)
      || get(info, 'button', '') !=# 'l' || get(info, 'nclicks', 1) != 1
      || !empty(get(info, 'mods', '')) || mode(1) !=# 'n' || s_pick_mode
      || type(id) != v:t_number || id < 1 || id > len(TAB_TOOLS) || empty(ToolKey(TAB_TOOLS[id - 1]))
    return 0
  endif
  # Quick Open must read the file, never the tree's generated rows.
  var editor = TabEditor()
  if editor == 0 || (editor != win_getid() && !win_gotoid(editor))
    return 0
  endif
  execute TAB_TOOLS[id - 1][2]
  return 1
enddef

def Overflow(all: list<dict<any>>, count: number, left: bool, clickable: bool, powerline: bool): string
  if count <= 0
    return ''
  endif
  var label = CountHidden() ? (left ? $'‹{count} ' : $' {count}›') : TabConfString('simpletabline_ellipsis', ' … ')
  if empty(label)
    return ''
  endif
  if TabConfBool('simpletabline_terminal_ui', false)
    var target = all[left ? count - 1 : len(all) - count].bufnr
    var text = '%#SimpleTablineAction#' .. RenderEscape(label)
    return clickable ? ClickRegion(target, text, 'TablineOverflow') : text
  endif
  return (powerline ? '%#SimpleTablineFill#' : '%#SimpleTablineInactive#') .. RenderEscape(label)
enddef

# Count labels navigate to the nearest omitted file. Never delete an unseen
# buffer on middle click or resolve a stale index against a changed list.
export def TablineOverflow(info: dict<any>): number
  if get(info, 'button', '') !=# 'l' || !TabConfBool('simpletabline_terminal_ui', false)
    return 0
  endif
  return TablineClick(info)
enddef

# Called by Vim with the buffer number as minwid.  Left click switches, middle
# click deletes.  A non-zero result asks for the redraw the buffer list change
# needs.
export def TablineClick(info: dict<any>): number
  var target: any = get(info, 'minwid', 0)
  var button: any = get(info, 'button', '')
  if type(target) != v:t_number || type(button) != v:t_string
      || !IsEligibleBuffer(target) || !TabConfBool('simpletabline_clickable', true)
    return 0
  endif
  if button ==# 'm'
    var modified = getbufvar(target, '&modified')
    if type(modified) != v:t_string && modified
      echo '[SimpleLine] buffer ' .. target .. ' has unsaved changes'
      return 0
    endif
    try
      if TabConfBool('simpletabline_terminal_ui', false) && exists('*g:VimrcCloseBuffer')
        call('g:VimrcCloseBuffer', [target])
      else
        execute 'bdelete ' .. target
      endif
    catch
      DebugLog('failed to delete buffer ' .. target .. ': ' .. v:exception)
      if TabConfBool('simpletabline_terminal_ui', false)
        echo '[SimpleLine] ' .. v:exception
      endif
      return 0
    endtry
    return 1
  elseif button ==# 'l'
    try
      OpenTabBuffer(target)
    catch
      DebugLog('failed to switch to buffer ' .. target .. ': ' .. v:exception)
    endtry
    return 1
  endif
  return 0
enddef

# A close button belongs to the selected, saved file. Pass the actual
# buffer number and the history serial, never a renumbered tab index.
def FileButtons(editor: number, curbn: number, count: number): list<number>
  var top = get(get(g:, 'vimrc_closed_buffers', []), 0, {})
  if (count < 2 && empty(top)) || !ClickSupported()
      || !exists('*g:VimrcFileButtons') || !g:VimrcFileButtons(editor)
      || !exists('*g:VimrcCloseBuffer') || !exists('*g:VimrcReopenBuffer')
    return [0, 0, 0]
  endif
  var close = count > 1 && curbn > 0 && !empty(bufname(curbn))
      && empty(getbufvar(curbn, '&buftype')) && !getbufvar(curbn, '&modified')
      && get(getbufvar(curbn, 'vimrc_remote_write_state', {}), 'status', '') !=# 'pending'
  var history = exists(':VimrcClosedFiles') == 2 ? len(get(g:, 'vimrc_closed_buffers', [])) : 0
  return [close ? curbn : 0, get(top, 'serial', 0), history]
enddef

export def TablineClose(info: dict<any>): number
  return g:VimrcFilePress(info, TabEditor(), false)
enddef

export def TablineHistory(info: dict<any>): number
  return g:VimrcFilePress(info, TabEditor(), true, true)
enddef

export def TablineReopen(info: dict<any>): number
  return g:VimrcFilePress(info, TabEditor(), true)
enddef

# ----------- Main tabline -----------
# Rendered-tabline memo.  Vim re-evaluates 'tabline' on every redraw, so this
# function runs on every cursor move, but its output only changes when the
# buffer list, the current buffer, a modified flag, a buffer name, the window
# width or the render root changes.  Recomputing unconditionally meant
# measuring every buffer's label twice per redraw (ComputeVisible), which
# reached ~2ms with 120 buffers open — visible lag while scrolling.
var s_tabline_cache: string = ''
var s_tabline_key: string = ''

def TablineMemoKey(all: list<dict<any>>, curbn: number, marks: dict<string>, tools: list<string>, tree: list<any>, buttons: list<number>): string
  # Everything the rendered string depends on.  Buffer filetype is deliberately
  # absent: it drives the icon but reading it costs a getbufvar() per buffer on
  # every redraw, so a FileType autocommand invalidates instead.  Every other
  # rendering input has to be listed here — an omission does not merely make a
  # change late, it makes the option unusable at runtime, which is exactly what
  # happened to simpletabline_path_mode and simpleline_filetype_icons.
  var parts: list<string> = [
    string(&columns),
    &ambiwidth,
    exists('*getcellwidths') ? string(getcellwidths()) : '',
    string(curbn),
    string(tools),
    string(tree),
    string(buttons),
    s_tab_render_root,
    s_tab_remote_root,
    TabConfString('simpletabline_item_sep', ' | '),
    TabConfString('simpletabline_ellipsis', ' … '),
    TabConfString('simpletabline_key_sep', ''),
    PlainTabPadding(),
    TabConfString('simpletabline_path_mode', 'abbr'),
    string(get(g:, 'simpleline_filetype_icons', {})),
    SeparatorStyle(),
    string(ConfBool('simpleline_nerdfont', true)),
    string(ConfBool('simpletabline_show_indexes', true)),
    string(TabConfBool('simpletabline_show_modified', true)),
    string(TabConfBool('simpletabline_superscript_index', true)),
    string(TabConfBool('simpletabline_clickable', true)),
    string(get(g:, 'simpletabline_git_status_icons', {})),
  ]
  for b in all
    parts->add(printf('%d:%d:%s:%s', b.bufnr, get(b, 'changed', 0),
      \ get(marks, string(b.bufnr), ''), get(b, 'name', '')))
  endfor
  return join(parts, "\x01")
enddef

# Force the next Tabline() to rebuild.  Anything that changes rendering
# without changing the memo key (a highlight or option change, say) goes
# through here.
export def InvalidateTabline()
  s_tabline_key = ''
  s_tab_render_root = ''
  s_tab_remote_root = ''
  s_tab_name_cache = {}
enddef

# simpleremote's connection and workspace events.  The remote segment reads
# g:simpleremote_status on every redraw, but Emit() never redraws, so without
# this a Connected/Disconnected transition would only show on the next cursor
# move; and the tabline labels of remote buffers are shortened against a root
# that has just moved.  Fired from a job callback, where a redraw can be
# refused — the invalidation is the part that must not be lost.
export def RefreshRemote()
  InvalidateTabline()
  try
    redrawstatus
    redrawtabline
  catch
  endtry
enddef

export def Tabline(): string
  if s_pick_mode
    return TablinePickMode()
  endif

  RefreshTabRenderRoot()
  var all = ListedNormalBuffers()
  if len(all) == 0
    s_tabline_key = ''
    AssignDigitsForVisible([])
    return ''
  endif

  var editor = TabEditor()
  var curbn = winbufnr(editor)
  var marks = TablineGitMarks(all)
  var tools: list<string> = []
  var tree: list<any> = []
  var buttons = [0, 0, 0]
  var clickable = TabConfBool('simpletabline_clickable', true) && ClickSupported()
  var can_resume = false
  var resume = 0
  var count = 0
  var hint = false
  if TabConfBool('simpletabline_terminal_ui', false)
    tools = mapnew(TAB_TOOLS, (_, tool) => ToolKey(tool))
    buttons = FileButtons(editor, curbn, len(all))
    [resume, count] = ResumeTarget()
    can_resume = resume > 0 && clickable && exists('*g:VimrcResumePress')
      && exists('*g:VimrcFinderClicks') && g:VimrcFinderClicks()
    hint = resume > 0 && maparg('<F8>', 'n') ==# '<Cmd>SimpleTerminalToggle<CR>'
    if exists(':SimpleRemoteTree') == 2
      var sidebar = TreeWindow()
      var align = sidebar > 0 && getwinvar(sidebar, '&filetype') ==# 'simpletree'
        && win_screenpos(sidebar)[1] == 1 && exists(':SimpleTreeReveal') == 2 && exists(':SimpleTreeRefresh') == 2
      tree = [TreeKey(), sidebar > 0, align ? winwidth(sidebar) : 0]
    endif
  endif
  var memo_key = TablineMemoKey(all, curbn, marks, tools, tree, buttons + [resume, count, hint ? 1 : 0, can_resume ? 1 : 0])
  if memo_key ==# s_tabline_key
    return s_tabline_cache
  endif

  var sep = RenderEscape(TabConfString('simpletabline_item_sep', ' | '))
  var show_keys = ConfBool('simpletabline_show_indexes', true)

  var empty_keys: dict<string> = {}
  for binfo in all
    empty_keys[string(binfo.bufnr)] = ''
  endfor
  var layout = ComputeVisible(all, curbn, empty_keys, false, show_keys ? 10 : 0, marks)
  var visible: list<number> = layout.ids
  AssignDigitsForVisible(visible)

  var buf_keys: dict<string> = {}
  for binfo in all
    var dg = get(s_buf_to_idx, binfo.bufnr, -1)
    buf_keys[string(binfo.bufnr)] = !show_keys || dg < 0
          \ ? '' : (dg == 0 ? '0' : string(dg))
  endfor
  var bynr: dict<dict<any>> = {}
  for binfo in all
    bynr[string(binfo.bufnr)] = binfo
  endfor

  var style = SeparatorStyle()
  var use_powerline = (style !=# 'plain') && ConfBool('simpleline_nerdfont', true)
  var spare = &columns - layout.width
  var s = ''
  if !empty(tree)
    var tool = TreeTool(tree[0], tree[1], tree[2], spare, clickable)
    s = tool[0]
    spare -= tool[1]
  endif
  # Only spend spare cells. Never remove another filename to make a
  # button fit. Reserve compact navigation and action labels first.
  # The optional host picker must not displace close or reopen.
  var reserve = 2
  for [i, key] in items(tools[: 1])
    if !empty(key)
      reserve += strwidth(' ' .. TAB_TOOLS[i][0] .. ' ')
    endif
  endfor
  var close = '× '
  var reopen = ' 重开 '
  var show_close = !use_powerline && buttons[0] > 0 && spare >= reserve + strwidth(close)
  if show_close
    spare -= strwidth(close)
  endif
  s ..= Overflow(all, layout.start, true, clickable, use_powerline)

  if use_powerline
    # Powerline-style tabline
    var is_first = true
    var prev_group = 'SimpleTablineFill'

    for vbn in visible
      var k = string(vbn)
      if !has_key(bynr, k)
        continue
      endif
      var b = bynr[k]
      var is_cur = (b.bufnr == curbn)
      var group = TabItemGroup(b.bufnr, is_cur, marks)

      # Powerline separator before this item: its colours come from the two
      # items it sits between, whatever groups those turn out to be.
      var sep_part = TabSepPart(prev_group, group)
      s ..= '%#' .. sep_part[0] .. '#' .. sep_part[1]

      # Buffer content with padding
      var icon = RenderEscape(BufFtIcon(b.bufnr))
      var key_raw = get(buf_keys, string(b.bufnr), '')
      var key_txt = key_raw
      if key_txt !=# '' && TabConfBool('simpletabline_superscript_index', true)
        key_txt = SupDigit(key_txt)
      endif
      var key_part = ''
      if show_keys && key_txt !=# ''
        var key_grp = is_cur ? '%#SimpleTablineIndexActive#' : '%#SimpleTablineIndex#'
        key_part = key_grp .. key_txt .. ' '
      endif

      var grp_item = '%#' .. group .. '#'
      var name = RenderEscape(BufDisplayName(b))
      var show_mod = TabConfBool('simpletabline_show_modified', true)
      var mod_mark = (show_mod && get(b, 'changed', 0) == 1) ? ' +' : ''

      var label = grp_item .. ' ' .. key_part .. icon .. name .. mod_mark
            \ .. GitIconPart(b.bufnr, marks) .. ' '
      s ..= clickable ? ClickRegion(b.bufnr, label) : label

      is_first = false
      prev_group = group
    endfor

    # Powerline separator after last item
    if !is_first
      var tail_part = TabSepPart(prev_group, 'SimpleTablineFill')
      s ..= '%#' .. tail_part[0] .. '#' .. tail_part[1]
    endif

  else
    # Plain-style tabline (fallback)
    var pad = PlainTabPadding()
    var first = true
    var prev_is_cur = false

    for vbn in visible
      var k = string(vbn)
      if !has_key(bynr, k)
        continue
      endif
      var b = bynr[k]
      var is_cur = (b.bufnr == curbn)

      if !first
        var use_cur_sep = empty(pad) && (prev_is_cur || is_cur)
        if use_cur_sep
          s ..= '%#SimpleTablineSepCurrent#' .. sep .. '%#None#'
        else
          s ..= '%#SimpleTablineSep#' .. sep .. '%#None#'
        endif
      endif

      var label = PlainTabLabel(b, is_cur, marks, get(buf_keys, k, ''), false)
      s ..= clickable ? ClickRegion(b.bufnr, label) : label
      if show_close && b.bufnr == buttons[0]
        s ..= ClickRegion(b.bufnr, '%#SimpleTablineIndexActive#' .. close, 'TablineClose')
      endif

      first = false
      prev_is_cur = is_cur
    endfor

  endif

  s ..= Overflow(all, len(all) - layout.start - len(visible), false, clickable, use_powerline)
  if buttons[1] > 0 && spare >= reserve + strwidth(' ' .. reopen)
    s ..= '%#SimpleTablineFill# ' .. ClickRegion(buttons[1], '%#SimpleTablineAction#' .. reopen, 'TablineReopen')
    spare -= strwidth(' ' .. reopen)
    if buttons[2] > 1
      var history = printf(' 历史 %d ', buttons[2])
      if spare >= reserve + strwidth(history)
        s ..= ClickRegion(buttons[1], '%#SimpleTablineIndexActive#' .. history, 'TablineHistory')
        spare -= strwidth(history)
      endif
    endif
  endif
  s ..= '%#SimpleTablineFill#%=' .. TabTools(tools, spare, clickable, resume, count, hint, can_resume)
  s_tabline_key = memo_key
  s_tabline_cache = s
  return s
enddef

# ----------- Pick mode -----------
def InitPickChars()
  var chars_str = get(g:, 'simpletabline_pick_chars', 'asdfjkl;ghqweruiopzxcvbnm')
  if type(chars_str) != v:t_string
    chars_str = 'asdfjkl;ghqweruiopzxcvbnm'
  endif
  s_pick_chars = []
  var seen: dict<bool> = {}
  for ch in split(chars_str, '\zs')
    if ch !=# '' && ch !=# "\<Esc>" && !has_key(seen, ch)
      seen[ch] = true
      s_pick_chars->add(ch)
    endif
  endfor
enddef

def ForceRedrawTabline()
  try
    redrawtabline
  catch
  endtry
  try
    redraw
  catch
  endtry
enddef

export def BufferPick()
  if s_pick_mode
    call CancelPick()
    return
  endif
  SetupSeparators()
  InitPickChars()
  s_pick_mode = true
  SyncTablineVisibility()
  try
    while s_pick_mode
      TablinePickMode()
      if empty(s_char_to_bufnr)
        break
      endif
      ForceRedrawTabline()
      var keys = join(s_pick_chars[: len(s_char_to_bufnr) - 1], ' ')
      var help = s_pick_next > 0 ? '   Tab / S-Tab' : ''
      var prompt = 'Pick' .. s_pick_range .. '   ' .. VisibleText(keys) .. help .. '   Esc cancel'
      # Don't wrap the prompt into a hit-enter dialog on narrow grids.
      if strdisplaywidth(prompt) > &columns - 12
        prompt = 'Pick' .. s_pick_range .. (s_pick_next > 0 ? '   Tab page' : '') .. '   Esc cancel'
      endif
      echo strcharpart(prompt, 0, max([0, &columns - 12]))
      var ch = getcharstr()
      if ch ==# "\<Esc>" || ch ==# "\<C-C>"
        break
      endif
      var next = ch ==# "\<Tab>" || ch ==# "\<Right>"
      var prev = ch ==# "\<S-Tab>" || ch ==# "\<Left>"
      if (next || prev) && !has_key(s_char_to_bufnr, ch)
        if s_pick_next > 0
          s_pick_direction = next ? 1 : -1
          s_pick_anchor = next ? s_pick_next : s_pick_prev
        endif
        continue
      endif
      PickChar(ch)
    endwhile
  catch
    DebugLog('buffer pick failed: ' .. v:exception)
  finally
    CancelPick()
  endtry
enddef

export def CancelPick()
  if !s_pick_mode
    return
  endif
  s_pick_mode = false
  s_pick_anchor = 0
  s_pick_direction = 0
  SyncTablineVisibility()
  s_char_to_bufnr = {}
  ForceRedrawTabline()
  echo ''
enddef

export def PickChar(ch: string)
  if !has_key(s_char_to_bufnr, ch)
    echo '[SimpleLine] No buffer bound to "' .. ch .. '"'
    call CancelPick()
    return
  endif
  var bn = s_char_to_bufnr[ch]
  if IsEligibleBuffer(bn)
    OpenTabBuffer(bn)
  else
    echo '[SimpleLine] Invalid buffer'
  endif
  call CancelPick()
enddef

# ----------- BufferJump commands -----------
export def BufferJump(n: number)
  # Recompute indexes so the command never uses a mapping from an older width
  # or buffer set.
  Tabline()
  if !has_key(s_idx_to_buf, n)
    echo '[SimpleLine] No visible buffer bound to ' .. (n == 0 ? '0' : string(n))
    return
  endif
  var bn = s_idx_to_buf[n]
  if bn > 0 && bufexists(bn)
    OpenTabBuffer(bn)
  else
    echo '[SimpleLine] Invalid buffer'
  endif
enddef

export def BufferJumpCommand(argument: string)
  if argument !~# '^\d$'
    echoerr '[SimpleLine] buffer index must be one digit (0-9)'
    return
  endif
  BufferJump(str2nr(argument))
enddef

export def BufferJump1()
  BufferJump(1)
enddef
export def BufferJump2()
  BufferJump(2)
enddef
export def BufferJump3()
  BufferJump(3)
enddef
export def BufferJump4()
  BufferJump(4)
enddef
export def BufferJump5()
  BufferJump(5)
enddef
export def BufferJump6()
  BufferJump(6)
enddef
export def BufferJump7()
  BufferJump(7)
enddef
export def BufferJump8()
  BufferJump(8)
enddef
export def BufferJump9()
  BufferJump(9)
enddef
export def BufferJump0()
  BufferJump(0)
enddef

# =============================================================
# Backend (daemon) management
# =============================================================
def FindDaemon(): string
  SetupCore()
  return simpleline#core#FindExe()
enddef

# The JVide supervisor owns the daemon process: job_status-based
# liveness, generation-guarded callbacks, backoff restarts and a crash-loop
# breaker.  Only the protocol handshake and git bookkeeping live here.
var s_core_ready: bool = false

def SetupCore()
  if s_core_ready
    return
  endif
  s_core_ready = true
  simpleline#core#Setup({
    name: 'SimpleLine',
    path_var: 'simpleline_daemon_path',
    debug_var: 'simpleline_debug',
    handshake: {request: {type: 'version'}, reply_type: 'version', proto_key: 'protocol'},
    OnEvent: OnDaemonEvent,
    OnExit: OnDaemonExit,
  })
enddef

def OnDaemonExit(code: number, restarting: bool)
  s_daemon_ready = false
  s_daemon_version = ''
  s_daemon_protocol = 0
  # Requests that were in flight when the daemon died will never be answered,
  # and their directories go back on the waiting list so the next successful
  # handshake re-issues them.  Clearing the list here instead — which is what
  # this did — meant FlushDaemonWaiters() ran over an empty dictionary after
  # every restart: with g:simpleline_git_interval = 0 the Git segment then kept
  # showing pre-crash data until the next BufEnter, which for someone editing
  # one file in one window is forever.
  var orphaned = restarting ? values(s_git_pending) : []
  ClearPending()
  s_daemon_waiting_dirs = {}
  if restarting && s_enabled && ConfBool('simpleline_git_enabled', true)
    for dir in orphaned
      s_daemon_waiting_dirs[dir] = true
    endfor
    # The directory on screen matters even when nothing was in flight: the
    # restart itself is the only event that will ever prompt a refresh.
    s_daemon_waiting_dirs[CurrentGitDir()] = true
  endif
enddef

def ClearPending()
  s_git_pending = {}
  s_git_inflight = {}
  s_git_refresh_again = {}
  # Watches live in the daemon process.  A restarted daemon watches nothing, so
  # believing otherwise would leave every previously watched directory both
  # unpolled and unreported — frozen for the rest of the session.  The refusals
  # go with them: a fresh process has fresh capacity.
  s_git_watched = {}
  s_git_watch_pending = {}
  s_git_watch_refused = {}
  s_git_watch_files = {}
  s_git_unwatch_pending = {}
enddef

def TakePending(id: number): string
  var key = string(id)
  if id <= 0 || !has_key(s_git_pending, key)
    return ''
  endif
  var dir = remove(s_git_pending, key)
  if get(s_git_inflight, dir, -1) == id
    remove(s_git_inflight, dir)
  endif
  return dir
enddef

def ValidGitInfo(ev: dict<any>, dir: string): bool
  var path = get(ev, 'path', v:null)
  var branch = get(ev, 'branch', v:null)
  if type(path) != v:t_string || path !=# dir || type(branch) != v:t_string
    return false
  endif
  for field in ['dirty', 'is_git']
    if type(get(ev, field, v:null)) != v:t_bool
      return false
    endif
  endfor
  for field in ['added', 'modified', 'deleted', 'ahead', 'behind']
    var count = get(ev, field, v:null)
    if type(count) != v:t_number || count < 0
      return false
    endif
  endfor
  # Additive protocol-1 fields; a pre-0.3 daemon simply omits them.
  for field in ['conflicts', 'stash']
    if has_key(ev, field)
      var count = ev[field]
      if type(count) != v:t_number || count < 0
        return false
      endif
    endif
  endfor
  # Also additive: older protocol-1 daemons omit the current repository
  # operation and the client treats it as no operation in progress.
  if has_key(ev, 'operation') && type(ev.operation) != v:t_string
    return false
  endif
  # Protocol-2 per-file status, equally additive.  Every value is checked here
  # rather than at render time: this is the one place a malformed payload can
  # be rejected wholesale, and the renderer must never have to guard a type.
  if has_key(ev, 'repo_root') && type(ev.repo_root) != v:t_string
    return false
  endif
  if has_key(ev, 'files_truncated') && type(ev.files_truncated) != v:t_bool
    return false
  endif
  if has_key(ev, 'files')
    if type(ev.files) != v:t_dict
      return false
    endif
    for mark in values(ev.files)
      if type(mark) != v:t_string
        return false
      endif
    endfor
  endif
  return true
enddef

def OnGitInfo(ev: dict<any>)
  if !s_daemon_ready || index(SUPPORTED_PROTOCOLS, s_daemon_protocol) < 0
    DebugLog('ignored git response before a compatible daemon handshake')
    return
  endif
  var id = get(ev, 'id', 0)
  if type(id) != v:t_number
    DebugLog('daemon returned a git event without a numeric id')
    return
  endif
  # Every answer is correlated to the request that asked for it — except a
  # watch push, which no request asked for.  Id 0 is reserved for those, and
  # they are correlated by path instead, against the directories this client
  # asked to watch and the daemon agreed to.  Without that check any event
  # could write any cache entry, which is precisely what the id correlation
  # exists to prevent; relaxing TakePending() instead would give up the rule
  # for solicited replies too.
  var pushed = id == 0
  var dir = ''
  if pushed
    var path = get(ev, 'path', v:null)
    dir = type(path) == v:t_string ? path : ''
    if dir ==# '' || !has_key(s_git_watched, dir)
      DebugLog('ignored unsolicited git event for unwatched ' .. VisibleText(dir))
      return
    endif
  else
    dir = TakePending(id)
    if dir ==# ''
      DebugLog('ignored stale git response ' .. id)
      return
    endif
  endif
  if !ValidGitInfo(ev, dir)
    DebugLog('ignored malformed git response for request ' .. id)
    if !pushed
      RefreshQueuedGit(dir)
    endif
    return
  endif
  var info: dict<any> = {
    branch: get(ev, 'branch', ''),
    dirty: get(ev, 'dirty', false),
    added: get(ev, 'added', 0),
    modified: get(ev, 'modified', 0),
    deleted: get(ev, 'deleted', 0),
    conflicts: get(ev, 'conflicts', 0),
    stash: get(ev, 'stash', 0),
    operation: get(ev, 'operation', ''),
    ahead: get(ev, 'ahead', 0),
    behind: get(ev, 'behind', 0),
    is_git: get(ev, 'is_git', false),
    files: get(ev, 'files', {}),
    files_truncated: get(ev, 'files_truncated', false),
    repo_root: get(ev, 'repo_root', ''),
  }
  if !has_key(s_git_cache, dir) && len(s_git_cache) >= 128
    remove(s_git_cache, keys(s_git_cache)[0])
  endif
  var changed = !has_key(s_git_cache, dir) || s_git_cache[dir] != info
  s_git_cache[dir] = info
  if s_daemon_version !=# ''
    s_last_error = ''
  endif
  if changed
    # Per-buffer marks are resolved against this payload and cached; the tick
    # is what tells that cache its inputs moved.
    s_git_tick += 1
    redrawstatus
    redrawtabline
  endif
  if !pushed
    RefreshQueuedGit(dir)
  endif
enddef

# A watch reply, the acknowledgement of an unwatch, or an unsolicited
# withdrawal carrying id 0.  Either way the payload is the daemon's own account
# of what it is watching, and this client's poll follows it: what the daemon
# reports, the timer does not ask for.
def OnWatchReply(ev: dict<any>)
  var path = get(ev, 'path', v:null)
  var watching = get(ev, 'watching', v:null)
  if type(path) != v:t_string || path ==# '' || type(watching) != v:t_bool
    DebugLog('ignored malformed watch response')
    return
  endif
  var id = get(ev, 'id', 0)
  var key = type(id) == v:t_number ? string(id) : ''
  var withdrawn_by_us = key !=# '' && has_key(s_git_unwatch_pending, key)
  if withdrawn_by_us
    remove(s_git_unwatch_pending, key)
  endif
  if has_key(s_git_watch_pending, path)
    remove(s_git_watch_pending, path)
  endif
  if watching
    s_git_watched[path] = true
    return
  endif
  if has_key(s_git_watched, path)
    remove(s_git_watched, path)
  endif
  if has_key(s_git_watch_files, path)
    remove(s_git_watch_files, path)
  endif
  if withdrawn_by_us
    # This client asked for the withdrawal (DropWatch()), so the directory is
    # not refused — recording it as such would keep it from ever being watched
    # again after the workspace it was withdrawn for goes away.  The request
    # that prompted the drop already asked about it, too.
    return
  endif
  s_git_watch_refused[path] = true
  # The directory is back on the poll and nothing has reported it since the
  # watch ended, so ask once now instead of waiting out an interval.
  RequestGitDir(path)
enddef

def OnDaemonError(ev: dict<any>)
  var id = get(ev, 'id', 0)
  var numeric_id = type(id) == v:t_number ? id : -1
  var dir = ''
  if numeric_id >= 0
    dir = TakePending(numeric_id)
  endif
  if numeric_id == 0 && s_daemon_version ==# ''
    s_daemon_incompatible = true
    s_daemon_waiting_dirs = {}
    DebugLog('daemon version is incompatible or unknown; run :JVideBuild')
  else
    DebugLog('daemon error: ' .. VisibleText(get(ev, 'message', 'unknown error')))
  endif
  if dir !=# ''
    RefreshQueuedGit(dir)
  endif
enddef

def OnDaemonEvent(ev: dict<any>)
  if !has_key(ev, 'type') || type(ev.type) != v:t_string
    DebugLog('malformed daemon response')
    return
  endif
  if ev.type ==# 'version'
    # The supervisor assigned the id and already correlated this reply to its
    # handshake request; only the payload still needs validating.
    var version = get(ev, 'version', '')
    var protocol = get(ev, 'protocol', 0)
    if type(version) == v:t_string && version !=# '' && type(protocol) == v:t_number
      s_daemon_version = version
      s_daemon_protocol = protocol
      if index(SUPPORTED_PROTOCOLS, protocol) < 0
        s_daemon_ready = false
        s_daemon_incompatible = true
        s_daemon_waiting_dirs = {}
        DebugLog('unsupported daemon protocol ' .. protocol .. '; run :JVideBuild')
      else
        s_daemon_ready = true
        s_daemon_incompatible = false
        s_last_error = ''
        FlushDaemonWaiters()
      endif
    else
      s_daemon_ready = false
      s_daemon_incompatible = true
      s_daemon_waiting_dirs = {}
      DebugLog('malformed daemon version response; run :JVideBuild')
    endif
  elseif ev.type ==# 'git_info'
    OnGitInfo(ev)
  elseif ev.type ==# 'watch'
    OnWatchReply(ev)
  elseif ev.type ==# 'error'
    OnDaemonError(ev)
  endif
enddef

def StartDaemon(): bool
  SetupCore()
  if simpleline#core#IsRunning()
    return true
  endif
  s_daemon_version = ''
  s_daemon_protocol = 0
  s_daemon_ready = false
  s_daemon_incompatible = false
  s_daemon_waiting_dirs = {}
  return simpleline#core#Ensure()
enddef

def SendReq(req: dict<any>): bool
  return simpleline#core#Send(req)
enddef

def NextId(): number
  s_next_id += 1
  return s_next_id
enddef

# Whether anything is still left to read the daemon's answer.  With
# g:simpleline_git_provider = 'simplegit' GitStr() discards the whole reply
# before it looks at it, so the only remaining consumer is the tabline's
# per-file marks.  When those are off too — or the tabline is not ours — the
# request buys nothing at all, and sending it anyway means spawning the daemon
# and running `git status --porcelain=v2` over the entire worktree on every
# poll, forever, for output nobody reads.  That is precisely the cost the
# option is chosen to avoid.
def DaemonGitNeeded(): bool
  if GitProvider() !=# 'simplegit'
    return true
  endif
  return ConfBool('simpleline_tabline', true)
        \ && TabConfBool('simpletabline_git_status', true)
enddef

def RequestGitDir(dir: string)
  # '' is CurrentGitDir()'s answer for a remote virtual buffer: nothing local to
  # ask about, so not even the daemon is spawned on its account.
  if dir ==# '' || !s_enabled || !ConfBool('simpleline_git_enabled', true)
    return
  endif
  if !DaemonGitNeeded()
    return
  endif
  if has_key(s_git_inflight, dir)
    s_git_refresh_again[dir] = true
    return
  endif
  if !simpleline#core#IsRunning() && !StartDaemon()
    return
  endif
  if s_daemon_incompatible
    return
  endif
  if !s_daemon_ready
    s_daemon_waiting_dirs[dir] = true
    return
  endif
  var id = NextId()
  s_git_pending[string(id)] = dir
  s_git_inflight[dir] = id
  var request: dict<any> = {type: 'git_info', id: id, path: dir}
  if WantFileStatus()
    # Asked for per request rather than always: collecting and serializing
    # every changed path is only worth its wire cost when something paints it.
    request.want_files = true
  endif
  if !SendReq(request)
    TakePending(id)
    return
  endif
  NoteSshfsPoll(dir)
  # Ask to be told about this directory only after asking what it looks like
  # now: the answer to the question already in flight is the newer of the two,
  # and a watch granted first would have its opening push overwritten by it.
  MaybeWatch(dir)
enddef

# The daemon advertises 'git-status' on the handshake, so an older binary that
# knows nothing about per-file marks is simply never asked for them.
def WantFileStatus(): bool
  # The marks have exactly one consumer, the tabline.  With g:simpleline_tabline
  # off, Enable() never touches 'tabline', so simpleline#Tabline() is never
  # called and TablineGitMarks() never runs — asking the daemon to collect,
  # serialize and ship up to 2000 paths on every refresh would buy a payload
  # nobody ever reads.
  if !ConfBool('simpleline_tabline', true)
    return false
  endif
  if !TabConfBool('simpletabline_git_status', true)
    return false
  endif
  try
    return simpleline#core#HasCap('git-status')
  catch
    return false
  endtry
enddef

# Whether this client would rather be told than keep asking.  The option is
# checked before the capability so a user can keep the poll on a filesystem
# where notifications are unreliable — a network mount, a container bind mount
# — without having to rebuild the daemon.
def WantWatch(): bool
  if !ConfBool('simpleline_git_watch', true)
    return false
  endif
  try
    return simpleline#core#HasCap('watch')
  catch
    return false
  endtry
enddef

# Give a watch back.  Only the daemon can end a watch it granted: forgetting
# the entry here alone would leave it holding a recursive inotify tree — over
# the network, for an sshfs mount — and pushing events this client would then
# log as unsolicited.  The local state is dropped at once all the same, because
# what matters is that GitTimerCb() starts polling the directory again; the
# acknowledgement only confirms it.
def DropWatch(dir: string)
  if !has_key(s_git_watched, dir) && !has_key(s_git_watch_pending, dir)
    return
  endif
  var id = NextId()
  if SendReq({type: 'unwatch', id: id, path: dir})
    s_git_unwatch_pending[string(id)] = true
  endif
  for state in [s_git_watched, s_git_watch_pending, s_git_watch_files]
    if has_key(state, dir)
      remove(state, dir)
    endif
  endfor
enddef

def MaybeWatch(dir: string)
  # An sshfs projection is never watched: a FUSE mount gets no inotify event
  # for an edit made on the remote side, so a granted watch would silence the
  # poll for good.  One may already have been granted, though — simpleremote's
  # mountpoint is a stable path it reuses between sessions, so a buffer under
  # it can be opened (session restore, MRU, plain :edit) before the workspace
  # is published and the daemon asked to watch a directory nobody yet knew was
  # a mount.  This is where such a grant is given back; without that the timer
  # would find the directory watched and never poll it again.
  if IsSshfsProjection(dir)
    DropWatch(dir)
    return
  endif
  if !WantWatch()
    return
  endif
  if has_key(s_git_watch_pending, dir) || has_key(s_git_watch_refused, dir)
    return
  endif
  # want_files travels with the watch: a push is not answering a git_info
  # request, so there is no later request left to carry it.  Which means a
  # watch granted once would keep the answer it was granted with forever, and
  # the options it came from can change under it in either direction: turn the
  # tabline marks on and every push arrives with `files: {}`, wiping the marks
  # a BufEnter refresh just collected; turn them off and the daemon goes on
  # collecting, serializing and shipping up to 2000 paths per push for a
  # tabline that no longer exists.  Re-sending the watch is the renegotiation —
  # the daemon updates the entry in place and re-grants it — and a watched
  # directory has nothing else that would ever reach the daemon again.
  var want_files = WantFileStatus()
  if has_key(s_git_watched, dir) && get(s_git_watch_files, dir, false) == want_files
    return
  endif
  var id = NextId()
  if SendReq({type: 'watch', id: id, path: dir, want_files: want_files})
    s_git_watch_pending[dir] = true
    s_git_watch_files[dir] = want_files
  endif
enddef

def FlushDaemonWaiters()
  var dirs = keys(s_daemon_waiting_dirs)
  s_daemon_waiting_dirs = {}
  for dir in dirs
    RequestGitDir(dir)
  endfor
enddef

def RefreshQueuedGit(dir: string)
  if has_key(s_git_refresh_again, dir)
    remove(s_git_refresh_again, dir)
    RequestGitDir(dir)
  endif
enddef

def RequestGitInfo()
  RequestGitDir(CurrentGitDir())
enddef

# The poll over an sshfs projection runs at most once per SSHFS_POLL_MS (or
# g:simpleline_git_interval when that is longer): a `git status` there is a
# round trip per file, and the mount is never watched (MaybeWatch()), so
# without a floor the ordinary 2 s poll would run over the network for the
# whole session.  Buffer entry, write and focus still refresh at once — only
# the timer is slowed, and it counts from the last request of any origin.
const SSHFS_POLL_MS = 10000
var s_git_sshfs_polled: dict<list<number>> = {}

def NoteSshfsPoll(dir: string)
  if !IsSshfsProjection(dir)
    return
  endif
  if !has_key(s_git_sshfs_polled, dir) && len(s_git_sshfs_polled) >= 128
    s_git_sshfs_polled = {}
  endif
  s_git_sshfs_polled[dir] = reltime()
enddef

def SshfsPollDue(dir: string): bool
  var last = get(s_git_sshfs_polled, dir, [])
  if empty(last)
    return true
  endif
  var floor = max([ConfNumber('simpleline_git_interval', 2000), SSHFS_POLL_MS])
  return reltimefloat(reltime(last)) * 1000 >= floor
enddef

def GitTimerCb(_id: number)
  var dir = CurrentGitDir()
  if dir ==# ''
    return
  endif
  # The mount is decided before the watch, not after.  A watch is never asked
  # for over an sshfs projection (MaybeWatch()), but one granted before the
  # workspace was published is still in s_git_watched, and it reports nothing
  # a remote peer does; taking the watched branch below would freeze the
  # segment for the rest of the session — the exact failure the floor exists
  # to prevent.  RequestGitDir() hands the stale grant back through
  # MaybeWatch() once the request is away.
  if IsSshfsProjection(dir)
    if SshfsPollDue(dir)
      RequestGitDir(dir)
    endif
    return
  endif
  # The point of the whole feature: a directory the daemon reports on is not
  # asked about.  Polling it anyway would spawn `git status` over the worktree
  # every interval to learn what the daemon has already undertaken to say.
  if has_key(s_git_watched, dir)
    # The terms of the watch still have to follow the options, though, and this
    # is the only thing that runs for a directory nothing asks about: without
    # it, want_files would only ever be renegotiated by an autocommand that
    # happened to fire afterwards, or not at all.
    MaybeWatch(dir)
    return
  endif
  RequestGitDir(dir)
enddef

def StopDaemon()
  SetupCore()
  simpleline#core#Stop()
  s_daemon_ready = false
  s_daemon_incompatible = false
  s_daemon_waiting_dirs = {}
  ClearPending()
enddef

# =============================================================
# Enable / Disable
# =============================================================
def SetWindowStatusline(winid: number, active: bool)
  if !s_enabled || !ConfBool('simpleline_statusline', true)
    return
  endif
  var tabwin = win_id2tabwin(winid)
  if len(tabwin) < 2 || tabwin[0] == 0
    return
  endif
  # Sidebars install their own local expression after WinEnter. A later
  # WinLeave must not replace it with our inactive statusline.
  var ft = gettabwinvar(tabwin[0], tabwin[1], '&filetype')
  var skip = get(g:, 'simpleline_preserve_filetypes',
    ['simpletree', 'simpleminimap', 'simpletreesitter_outline', 'simplemarkdown'])
  if type(skip) == v:t_list && index(skip, ft) >= 0
    return
  endif
  var key = string(winid)
  var current = gettabwinvar(tabwin[0], tabwin[1], '&l:statusline')
  if !has_key(s_saved_window_statuslines, key)
    # Read the raw local value, not the effective global-local value. An empty
    # local option must remain empty so the window resumes inheriting the
    # user's global statusline after teardown.
    var old = current
    if !s_capturing_existing_windows && type(old) == v:t_string
          \ && old =~# '^%!simpleline#\%(Active\|Inactive\)Statusline()$'
      old = ''
    endif
    s_saved_window_statuslines[key] = type(old) == v:t_string ? old : ''
  endif
  var value = active ? '%!simpleline#ActiveStatusline()'
        \ : '%!simpleline#InactiveStatusline()'
  # BufEnter, WinEnter and BufWinEnter can all fire for the same switch.
  if current !=# value
    settabwinvar(tabwin[0], tabwin[1], '&statusline', value)
  endif
enddef

export def ForgetWindow(key: string)
  if has_key(s_saved_window_statuslines, key)
    remove(s_saved_window_statuslines, key)
  endif
enddef

export def ActivateWindow()
  SetWindowStatusline(win_getid(), true)
enddef

export def DeactivateWindow()
  SetWindowStatusline(win_getid(), false)
enddef

def RestoreWindowStatuslines()
  for [key, old] in items(s_saved_window_statuslines)
    var winid = str2nr(key)
    var tabwin = win_id2tabwin(winid)
    if len(tabwin) < 2 || tabwin[0] == 0
      continue
    endif
    var current = gettabwinvar(tabwin[0], tabwin[1], '&statusline')
    if type(current) == v:t_string && current =~# '^%!simpleline#\%(Active\|Inactive\)Statusline()$'
      settabwinvar(tabwin[0], tabwin[1], '&statusline', old)
    endif
  endfor
  s_saved_window_statuslines = {}
enddef

export def Enable()
  if s_enabled
    return
  endif

  SetupSeparators()
  SetupHighlights()
  ResetRenderCaches()
  # Separators and highlights have just been re-derived; a render produced
  # under the previous ones must not survive a :SimpleLineReload.
  s_sep_groups = {}
  InvalidateTabline()
  # The sshfs poll floor counts from the last request; a fresh enable starts
  # from nothing rather than from a request made before the last :SimpleLineDisable.
  s_git_sshfs_polled = {}
  try
    g:SimpleTablineApplyHL()
  catch
  endtry

  s_saved_global_statusline = &g:statusline
  s_saved_global_tabline = &g:tabline
  s_saved_showtabline = &showtabline
  s_saved_laststatus = &laststatus
  s_saved_window_statuslines = {}
  s_owns_statusline = ConfBool('simpleline_statusline', true)
  s_owns_tabline = ConfBool('simpleline_tabline', true)
  s_changed_laststatus = false
  s_enabled = true

  if s_owns_statusline
    if &laststatus < 2
      &laststatus = 2
      s_changed_laststatus = true
    endif
    &g:statusline = '%!simpleline#ActiveStatusline()'
    s_capturing_existing_windows = true
    try
      for info in getwininfo()
        SetWindowStatusline(info.winid, info.winid == win_getid())
      endfor
    finally
      s_capturing_existing_windows = false
    endtry
  endif
  if s_owns_tabline
    &g:tabline = '%!simpleline#Tabline()'
    s_tabline_visibility = 2
    &showtabline = 2
    SyncTablineVisibility()
  endif

  augroup SimpleLineAutoUpdate
    autocmd!
    autocmd User JTermVim9Ready,JTermVim9Disconnected simpleline#SyncTablineVisibility()
    autocmd BufAdd,BufDelete,BufWinEnter * simpleline#ScheduleTablineVisibility()
    autocmd WinEnter,BufEnter,BufWinEnter * simpleline#ActivateWindow()
    autocmd WinLeave * simpleline#DeactivateWindow()
    autocmd WinClosed * simpleline#ForgetWindow(expand('<amatch>'))
    autocmd BufEnter,BufWritePost,DirChanged,FocusGained * simpleline#RequestGitRefresh()
    autocmd ColorScheme * simpleline#ResetHighlights()
    autocmd VimResized * redrawtabline | redrawstatus
    # The diagnostics memo is keyed on the buffer and its changedtick, neither
    # of which moves when a linter or language server finishes in the
    # background.  These are the supported providers' documented public
    # notifications; without them a memoized count could sit stale until the
    # buffer was edited or left.
    autocmd User SimpleCCDiagnosticsChanged,CocDiagnosticChange,ALELintPost,ALEJobStarted,lsp_diagnostics_updated
          \ simpleline#RefreshDiagnostics()
    # simplegit fires this whenever the buffer's status dictionary changes; it
    # is what makes the handed-off branch appear without waiting for a poll.
    autocmd User SimpleGitUpdate,SimpleMultiChanged redrawstatus
    # The next normal redraw reads fresh metadata even if a callback fires
    # while Vim disallows a redraw. No provider or list mutation runs here.
    autocmd User SimpleResultsChanged silent! redrawstatus
    # simpleremote's connection lifecycle and workspace moves: the remote
    # segment and the remote buffers' tabline labels follow them at once.
    # Harmless when nothing fires them.
    autocmd User SimpleRemoteConnecting,SimpleRemoteConnected,
          \SimpleRemoteWorkspaceChanged,SimpleRemoteRuntimeReady,
          \SimpleRemoteTreeRootChanged,SimpleRemoteDisconnected
          \ simpleline#RefreshRemote()
    # Repaint the recording indicator immediately where Vim supports the events.
    if exists('##RecordingEnter')
      autocmd RecordingEnter,RecordingLeave * redrawstatus
    endif
  augroup END

  # Event-driven refresh plus optional, bounded polling.
  RequestGitInfo()
  var interval = get(g:, 'simpleline_git_interval', 2000)
  if ConfBool('simpleline_git_enabled', true) && exists('*timer_start')
        \ && type(interval) == v:t_number && interval > 0
    s_git_timer = timer_start(
      max([interval, 250]),
      (id) => GitTimerCb(id),
      {repeat: -1}
    )
  endif
enddef

export def Disable()
  if !s_enabled
    return
  endif

  augroup SimpleLineAutoUpdate
    autocmd!
  augroup END

  if s_git_timer != 0
    try | timer_stop(s_git_timer) | catch | endtry
    s_git_timer = 0
  endif

  if s_pick_mode
    CancelPick()
  endif
  s_enabled = false
  if s_owns_statusline
    RestoreWindowStatuslines()
  else
    s_saved_window_statuslines = {}
  endif

  if s_owns_statusline && &g:statusline ==# '%!simpleline#ActiveStatusline()'
    &g:statusline = s_saved_global_statusline
  endif
  if s_owns_tabline && &g:tabline ==# '%!simpleline#Tabline()'
    &g:tabline = s_saved_global_tabline
  endif
  if s_tabline_timer >= 0
    timer_stop(s_tabline_timer)
    s_tabline_timer = -1
  endif
  if s_owns_tabline && &showtabline == s_tabline_visibility
    &showtabline = s_saved_showtabline
  endif
  if s_changed_laststatus && &laststatus == 2
    &laststatus = s_saved_laststatus
  endif
  s_owns_statusline = false
  s_owns_tabline = false
  s_changed_laststatus = false
  StopDaemon()
enddef

export def Stop()
  Disable()
  StopDaemon()
enddef

export def Restart()
  SetupCore()
  s_daemon_ready = false
  s_daemon_incompatible = false
  s_daemon_waiting_dirs = {}
  ClearPending()
  if simpleline#core#Restart()
    echom '[SimpleLine] daemon restarted'
  endif
enddef

export def ShowLog()
  simpleline#core#ShowLog()
enddef

export def RequestGitRefresh()
  RequestGitInfo()
enddef

export def ResetHighlights()
  SetupHighlights()
  try
    g:SimpleTablineApplyHL()
  catch
  endtry
  # The synthesized separator transitions are derived from groups the new
  # colorscheme has just redefined, and they are only re-derived while
  # rendering, so the memo has to go with them.
  s_sep_groups = {}
  InvalidateTabline()
  redrawstatus
  redrawtabline
enddef

export def Toggle()
  if s_enabled
    Disable()
  else
    Enable()
  endif
enddef

export def Reload()
  var was_enabled = s_enabled
  if was_enabled
    Disable()
    Enable()
  else
    SetupSeparators()
    SetupHighlights()
    ResetRenderCaches()
    InvalidateTabline()
  endif
enddef

export def IsEnabled(): bool
  return s_enabled
enddef

export def Health()
  var daemon = FindDaemon()
  echo '[SimpleLine] health (v' .. get(g:, 'simpleline_version', 'unknown') .. '):'
  echo '  Vim: ' .. v:version .. ' (vim9=' .. (has('vim9script') ? 'yes' : 'no') .. ')'
  echo '  job/channel/timer: ' .. (has('job') ? 'yes' : 'no') .. '/'
        \ .. (has('channel') ? 'yes' : 'no') .. '/' .. (has('timers') ? 'yes' : 'no')
  echo '  enabled: ' .. (s_enabled ? 'yes' : 'no')
  echo '  UI status/tab/laststatus: ' .. (ConfBool('simpleline_statusline', true) ? 'on' : 'off')
        \ .. '/' .. (ConfBool('simpleline_tabline', true) ? 'on' : 'off') .. '/' .. &laststatus
  echo '  Git enabled/executable: ' .. (ConfBool('simpleline_git_enabled', true) ? 'yes' : 'no')
        \ .. '/' .. (executable('git') ? 'yes' : 'no')
  var git_dir = CurrentGitDir()
  echo '  Git interval/timer: ' .. string(get(g:, 'simpleline_git_interval', 2000))
        \ .. '/' .. (s_git_timer == 0 ? 'stopped' : string(s_git_timer))
        \ .. ' (this one ' .. (git_dir ==# '' ? 'remote, not queried'
        \   : IsSshfsProjection(git_dir) ? 'polled every '
        \     .. max([ConfNumber('simpleline_git_interval', 2000), SSHFS_POLL_MS])
        \     .. 'ms, sshfs'
        \   : has_key(s_git_watched, git_dir) ? 'watched' : 'polled') .. ')'
  echo '  git watch: ' .. (ConfBool('simpleline_git_watch', true) ? 'on' : 'off')
        \ .. '/' .. (WantWatch() ? 'negotiated' : 'unavailable')
        \ .. ', ' .. len(s_git_watched) .. ' dir(s) watched'
        \ .. (empty(s_git_watch_refused) ? ''
        \   : ', ' .. len(s_git_watch_refused) .. ' refused')
  echo '  Git provider: ' .. GitProvider() .. ' (simplegit '
        \ .. (exists('*simplegit#StatusDict') ? 'available' : 'absent')
        \ .. ', this buffer: ' .. (empty(SimpleGitStatus()) ? 'daemon' : 'simplegit')
        \ .. ', daemon query: ' .. (DaemonGitNeeded() ? 'on' : 'off') .. ')'
  var h = simpleline#core#Health()
  echo '  daemon: ' .. (daemon ==# '' ? 'not found' : daemon)
  echo '  daemon running: ' .. (h.running ? 'yes' : 'no')
  echo '  daemon crashes/restarts: ' .. h.crashes .. '/' .. h.restarts
        \ .. (h.breaker_open ? ' (auto-restart disabled — :SimpleLineRestart)' : '')
  echo '  daemon version/protocol: ' .. (s_daemon_version ==# '' ? 'unknown' : s_daemon_version)
        \ .. '/' .. s_daemon_protocol
  echo '  daemon ready/compatible/waiting: ' .. (s_daemon_ready ? 'yes' : 'no')
        \ .. '/' .. (s_daemon_incompatible ? 'no' : 'yes')
        \ .. '/' .. len(s_daemon_waiting_dirs)
  echo '  diagnostics provider: ' .. DiagProviderName()
  # What the remote segment sees, so "why is it blank" has an answer: the
  # status string it keys on, the workspace mode, and whether this buffer is
  # one of simpleremote's.
  var remote_status = get(g:, 'simpleremote_status', '')
  var remote_mode = get(RemoteWorkspace(), 'mode', 'none')
  echo '  remote workspace: ' .. (!exists('*g:SimpleRemoteStatusline')
        \ ? 'simpleremote absent'
        \ : (type(remote_status) == v:t_string && remote_status !=# ''
        \     ? remote_status : 'disconnected')
        \   .. ' (mode ' .. (type(remote_mode) == v:t_string ? remote_mode : 'none')
        \   .. ', segment ' .. (ConfBool('simpleline_show_remote', true) ? 'on' : 'off')
        \   .. ', this buffer ' .. (RemoteBufferPath(bufnr('%')) ==# '' ? 'local' : 'remote')
        \   .. ')')
  var custom_left = get(g:, 'simpleline_custom_left', [])
  var custom_right = get(g:, 'simpleline_custom_right', [])
  var rendered_custom = len(CustomSegments('simpleline_custom_left', 'SimpleLineMid'))
        \ + len(CustomSegments('simpleline_custom_right', 'SimpleLineRight'))
  var registered_custom = (type(custom_left) == v:t_list ? len(custom_left) : 0)
        \ + (type(custom_right) == v:t_list ? len(custom_right) : 0)
  echo '  custom segments: ' .. rendered_custom .. ' rendering/'
        \ .. registered_custom .. ' registered (left/right '
        \ .. (type(custom_left) == v:t_list ? len(custom_left) : 0) .. '/'
        \ .. (type(custom_right) == v:t_list ? len(custom_right) : 0) .. ')'
  var sections = ResolveSections()
  echo '  sections left: ' .. join(SectionNames(sections.left), ' ')
  echo '  sections right: ' .. join(SectionNames(sections.right), ' ')
  echo '  segments available: ' .. join(SegmentNames(), ' ')
  if !empty(s_unknown_segments)
    # On its own line: this is the answer to "I listed it and nothing appeared",
    # and it must not be lost at the end of a line the terminal wrapped away.
    echo '  segments unknown: ' .. join(sort(keys(s_unknown_segments)), ' ')
  endif
  echo '  git cache/pending: ' .. len(s_git_cache) .. '/' .. len(s_git_pending)
  var current = get(s_git_cache, CurrentGitDir(), {})
  var files = get(current, 'files', {})
  # 'on' means "something would paint a mark", which takes both the tabline and
  # the option: with either off the daemon is not asked, and health has to say
  # so or "why are there no marks" has no answer.
  echo '  git file status: ' .. (TabConfBool('simpletabline_git_status', true)
        \ && ConfBool('simpleline_tabline', true) ? 'on' : 'off')
        \ .. '/' .. (WantFileStatus() ? 'negotiated' : 'unavailable')
        \ .. ', ' .. (type(files) == v:t_dict ? len(files) : 0) .. ' path(s)'
        \ .. (get(current, 'files_truncated', false) ? ' (truncated)' : '')
        \ .. ', root ' .. (get(current, 'repo_root', '') ==# ''
        \   ? 'unknown' : get(current, 'repo_root', ''))
  echo '  separator: ' .. SeparatorStyle()
  if s_last_error !=# ''
    echo '  last error: ' .. s_last_error
  endif
enddef

def CacheRate(hits: number, misses: number): string
  var total = hits + misses
  return total == 0 ? 'n/a' : (hits * 100 / total) .. '%'
enddef

export def DebugStatus()
  Health()
  # Both memos exist to keep work out of the redraw path, so report how often
  # they actually avoid it — the tabline memo was justified the same way.
  echo '  search cache: ' .. s_search_hits .. ' hit/' .. s_search_misses
        \ .. ' miss (' .. CacheRate(s_search_hits, s_search_misses) .. '), '
        \ .. len(s_search_slow) .. ' pattern(s) disabled after a timeout'
  echo '  diagnostics cache: ' .. s_diag_hits .. ' hit/' .. s_diag_misses
        \ .. ' miss (' .. CacheRate(s_diag_hits, s_diag_misses) .. '), provider '
        \ .. s_diag_provider
  echo '  git_cache: ' .. string(s_git_cache)
enddef
