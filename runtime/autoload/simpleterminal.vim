vim9script

var s_sessions: list<dict<any>> = []
var s_current = -1
var s_popup = 0
var s_visit = 0
# Buffers of shells that have exited, still waiting to be wiped. See Reap().
var s_orphans: list<number> = []

def Warn(message: string)
  echohl WarningMsg
  echomsg '[SimpleTerminal] ' .. message
  echohl None
enddef

def ClampPercent(value: any, fallback: number): number
  var n = fallback
  if type(value) == v:t_float
    n = float2nr(value)
  elseif type(value) == v:t_number
    n = value
  else
    return fallback
  endif
  return min([100, max([20, n])])
enddef

def ConfFlag(name: string, fallback: bool): bool
  var value = get(g:, name, fallback)
  if type(value) == v:t_bool
    return value
  endif
  if type(value) == v:t_number
    return value != 0
  endif
  return fallback
enddef

def ConfText(name: string, fallback: string): string
  var value = get(g:, name, fallback)
  return type(value) == v:t_string ? value : fallback
enddef

def DisconnectPolicy(): string
  var value = get(g:, 'simpleterminal_remote_on_disconnect', 'keep')
  if type(value) != v:t_string
    return 'keep'
  endif
  var lowered = tolower(value)
  return index(['keep', 'kill'], lowered) >= 0 ? lowered : 'keep'
enddef

# Vimrc's default root can point to the connected host even while the
# source file is local. A remote path can also exist on this machine.
def SourceRoot(): any
  if !exists('*g:VimrcProjectRoot') || bufname() =~# '^remote://'
    return getcwd()
  endif
  return exists('*g:SimpleRemoteProjectRoot') ? g:VimrcProjectRoot('', true) : g:VimrcProjectRoot()
enddef

def LocalRoot(): string
  if exists('*g:VimrcProjectRoot')
    try
      var root = SourceRoot()
      if type(root) == v:t_string && isdirectory(root)
        return root
      endif
    catch
    endtry
  endif
  return getcwd()
enddef

def ShellCommand(argument: string): list<string>
  var configured = ConfText('simpleterminal_shell', '')
  var shell = empty(configured) ? &shell : configured
  if empty(argument)
    return [shell]
  endif
  # On Unix Vim passes each whitespace-separated shellcmdflag separately.
  # Keep the command itself intact, and preserve the Windows flag convention.
  var flags = has('unix') ? split(&shellcmdflag) : [&shellcmdflag]
  return [shell] + flags + [argument]
enddef

def ValidSpec(value: any): bool
  if type(value) != v:t_dict
      || type(get(value, 'command', 0)) != v:t_list
      || empty(value.command)
    return false
  endif
  for index in range(len(value.command))
    var argument = value.command[index]
    # argv[0] names the executable; later empty strings are legitimate
    # arguments and must survive exactly (printf, language servers, etc.).
    if type(argument) != v:t_string || (index == 0 && empty(argument))
      return false
    endif
  endfor
  return (!has_key(value, 'cwd') || type(value.cwd) == v:t_string)
    && (!has_key(value, 'name') || type(value.name) == v:t_string)
    && (!has_key(value, 'remote')
      || type(value.remote) == v:t_bool || type(value.remote) == v:t_number)
    && (!has_key(value, 'workspace') || type(value.workspace) == v:t_dict)
enddef

def LocalSpec(argument: string, root: string = LocalRoot()): dict<any>
  return {
    command: ShellCommand(argument),
    cwd: root,
    name: 'local:' .. fnamemodify(root, ':t'),
    remote: false,
    workspace: {},
  }
enddef

def Spec(argument: string, local: bool = false): dict<any>
  # `local` is :SimpleTerminalNew!'s bang: the user wants a shell on this
  # machine no matter what workspace is active, so neither the provider hook
  # nor SimpleRemote gets a say.
  if local
    return LocalSpec(argument)
  endif
  var provider = get(g:, 'SimpleTerminalSpecProvider', v:null)
  if type(provider) == v:t_func
    try
      var provided = call(provider, [argument])
      if ValidSpec(provided)
        return provided
      endif
      Warn('terminal spec provider returned an invalid specification; refusing to start; use :SimpleTerminalNew! for local')
    catch
      Warn('terminal spec provider failed: ' .. v:exception .. '; refusing to start; use :SimpleTerminalNew! for local')
    endtry
    return {}
  endif
  if ConfFlag('simpleterminal_prefer_remote', true)
    if exists('*g:SimpleRemoteTerminalSpec')
      try
        var remote = g:SimpleRemoteTerminalSpec(argument)
        if ValidSpec(remote)
          return remote
        endif
        # Only an empty dictionary means "no workspace". A malformed spec
        # must never turn a command intended for another machine into local work.
        if type(remote) != v:t_dict || !empty(remote)
          Warn('SimpleRemote terminal provider returned an invalid specification; refusing to start')
          return {}
        endif
      catch
        Warn('SimpleRemote terminal provider failed: ' .. v:exception
          .. '; refusing to start; use :SimpleTerminalNew! for local')
        return {}
      endtry
    endif
    var status = get(g:, 'simpleremote_status', '')
    if !empty(get(g:, 'simpleremote_workspace', {}))
        || type(status) != v:t_string
        || (status !=# '' && status !=# 'disconnected')
      Warn('remote workspace is not ready; refusing to start; use :SimpleTerminalNew! for local')
      return {}
    endif
  endif
  return LocalSpec(argument)
enddef

def Text(value: any): string
  # A workspace field as text. SimpleRemote's own ids are numbers and its kind,
  # target and root are strings, but the documented type of what a
  # g:SimpleTerminalSpecProvider hands back is just `dict`, and Vim9 refuses to
  # compare a string with a number: a provider answering with a string id used
  # to take the whole User SimpleRemoteDisconnected handler down with E1030 the
  # moment its id met the numeric default, so the sessions were never detached.
  # Text is the one form every value has, and 7 and '7' still mean one id.
  return type(value) == v:t_string ? value : string(value)
enddef

def WorkspaceIdentity(workspace: any): dict<any>
  # What a session remembers about the workspace it was opened in. Enough to
  # recognise the same workspace again (kind, target, root) and to tell one
  # connection generation from the next (id); the rest of SimpleRemote's
  # snapshot is not ours to keep.
  if type(workspace) != v:t_dict || empty(workspace)
    return {}
  endif
  # The id is kept as it came -- it is only ever compared, never shown -- while
  # kind, target and root are the labels List() and Target() print and the keys
  # SameWorkspace() matches on, so they are stored as text once here.
  return {
    id: get(workspace, 'id', -1),
    kind: Text(get(workspace, 'kind', '')),
    target: Text(get(workspace, 'target', '')),
    root: Text(get(workspace, 'root', '')),
  }
enddef

def PopupAlive(): bool
  # s_popup can outlive the popup it names: popup_close() elsewhere, or a
  # :popupclear, leaves the id behind as a stale number. popup_close() happens
  # to tolerate a stale id, but code that has to decide *whether* a popup is on
  # screen cannot -- Toggle() would flip the wrong way and Prune() would refuse
  # to wipe a buffer nothing is showing. One place to ask, so all three agree.
  return s_popup > 0 && index(popup_list(), s_popup) >= 0
enddef

def Displayed(bufnr: number): bool
  # :bwipeout on a buffer that is on screen in a popup fails with E994, so
  # anything that reclaims a buffer has to look first. win_findbuf() does not
  # report popup windows, so our own popup has to be checked separately -- and
  # only when it is really open, because winbufnr(0) means the current window.
  return !empty(win_findbuf(bufnr))
    || (PopupAlive() && winbufnr(s_popup) == bufnr)
enddef

def SessionAlive(session: dict<any>): bool
  var bufnr = get(session, 'bufnr', -1)
  if !bufexists(bufnr) || getbufvar(bufnr, '&buftype') !=# 'terminal'
    return false
  endif
  # The job is authoritative, not session.running. term_start() is deliberately
  # given no term_finish, so an exited shell's buffer keeps buftype=terminal
  # forever -- bufexists() alone called every dead shell alive and Cycle() then
  # walked the user through them. session.running cannot stand in for the job
  # either: exit_cb only runs once Vim is back in its main loop, and a whole
  # Cycle() -> Prune() -> Show() chain runs without ever getting there. Measured
  # here: a shell dead for a full second still had session.running == true,
  # while job_status() said 'dead' immediately -- and asking is what reaps the
  # job and lets exit_cb fire at all. That stale window is exactly when the user
  # types `exit` and reaches straight for <F7>.
  var job = term_getjob(bufnr)
  if type(job) != v:t_job
    # No job to ask. Trust the bookkeeping rather than declare a session dead on
    # a guess -- Prune() wipes what it drops, and a wrong guess costs a shell.
    return get(session, 'running', false)
  endif
  return job_status(job) ==# 'run'
enddef

def Reap()
  # Wipe the buffers of shells that have exited. Dropping the session is not
  # enough on its own: term_start() leaves the finished shell's buffer behind
  # holding its whole scrollback, and once it is no longer a session nothing in
  # this plugin can reach it again, so it would sit there for the rest of the
  # Vim session.
  #
  # A buffer that is still on screen cannot be wiped -- :bwipeout fails with
  # E994 on one shown in a popup -- and that is not a rare corner: the popup
  # showing what the command printed on its way out is exactly the state a shell
  # exits into. So orphans are kept on a list and retried on the next Prune()
  # rather than being abandoned after one failed attempt.
  var pending: list<number> = []
  for bufnr in s_orphans
    if !bufexists(bufnr)
      continue
    endif
    if !Displayed(bufnr)
      execute 'silent! bwipeout! ' .. bufnr
    endif
    if bufexists(bufnr)
      add(pending, bufnr)
    endif
  endfor
  s_orphans = pending
enddef

def IndexOfBuffer(bufnr: number): number
  # Index of the session owning this buffer in the *current* s_sessions, or -1.
  # Every place that has to keep s_current on the same terminal across a
  # rebuild of the list goes through here: an index is only ever valid for the
  # list it was taken from, so it is remembered as a buffer number and looked
  # up again afterwards.
  if bufnr <= 0
    return -1
  endif
  for index in range(len(s_sessions))
    if get(s_sessions[index], 'bufnr', -1) == bufnr
      return index
    endif
  endfor
  return -1
enddef

def Prune()
  var current_buf = CurrentBuffer()
  var live: list<dict<any>> = []
  for session in s_sessions
    if SessionAlive(session)
      add(live, session)
    else
      add(s_orphans, get(session, 'bufnr', -1))
    endif
  endfor
  s_sessions = live
  Reap()
  s_current = IndexOfBuffer(current_buf)
  if s_current < 0 && !empty(s_sessions)
    s_current = len(s_sessions) - 1
  endif
enddef

def Current(): dict<any>
  Prune()
  return s_current >= 0 && s_current < len(s_sessions) ? s_sessions[s_current] : {}
enddef

def CurrentBuffer(): number
  # The buffer s_current names, read *without* pruning first. Prune() drops a
  # session whose shell has exited and slides s_current onto a live neighbour,
  # so any command that acts on the terminal the user is looking at has to read
  # s_current before that happens -- otherwise a shell exiting quietly redirects
  # :SimpleTerminalKill and :SimpleTerminalSend onto somebody else's still
  # running shell, which is a far worse outcome than doing nothing.
  return s_current >= 0 && s_current < len(s_sessions)
    ? get(s_sessions[s_current], 'bufnr', -1) : -1
enddef

def Registered(bufnr: number): bool
  # Is this buffer still one of the live sessions? Asked straight after a
  # Prune(), this is the only honest way to tell "the terminal the user was
  # pointed at is still running" from "its shell exited but its buffer is still
  # lying around". bufexists() cannot tell them apart -- the buffer outliving
  # the job is deliberate, and is the very thing that made bufexists() useless
  # as a liveness test in SessionAlive().
  return IndexOfBuffer(bufnr) >= 0
enddef

def FinishEmbedded(session: dict<any>, _timer: number)
  if v:dying
    return
  endif
  # The user may already have hidden this shell or opened another one.
  # Never act on the current session just because a different one exited.
  if PopupAlive() && winbufnr(s_popup) == session.bufnr
    if session.status == 0
      Hide()
    else
      RefreshTitle(session)
    endif
  endif
  redrawtabline
enddef

def OnExit(buf: number, _job: any, status: number)
  for session in s_sessions
    if get(session, 'bufnr', -1) == buf
      session.status = status
      session.running = false
      if session.embedded && !v:dying
        # Leave the terminal's exit callback before changing windows.
        timer_start(0, function(FinishEmbedded, [session]))
      endif
      break
    endif
  endfor
enddef

def InstallTerminalMaps(popup: number)
  # Respect both global terminal bindings and a buffer-local override
  # installed while this shell was hidden.
  for [key, action] in [['<F8>', 'Toggle'], ['<F7>', 'Next'], ['<S-F7>', 'Prev']]
    win_execute(popup, [$"if empty(maparg('{key}', 't'))",
      $'tnoremap <buffer> <silent> {key} <C-\><C-n><Cmd>SimpleTerminal{action}<CR>', 'endif'])
  endfor
enddef

# Vim groups combining accents with their base but splits emoji sequences.
# Group before strtrans(), which can expand one joiner into six cells.
def TitleTail(text: string, room: number): string
  var units: list<string> = []
  for ch in split(text, '\zs')
    var code = char2nr(ch)
    if !empty(units) && (code == 0x200d || units[-1] =~# '\%u200d$'
        || (code >= 0x1f3fb && code <= 0x1f3ff)
        || (code >= 0x1f1e6 && code <= 0x1f1ff && units[-1] =~# '^[🇦-🇿]$'))
      units[-1] ..= ch
    else
      add(units, ch)
    endif
  endfor
  var tail = ''
  for unit in reverse(units)
    var shown = strtrans(unit)
    if strwidth(shown .. tail) > room
      break
    endif
    tail = shown .. tail
  endfor
  return tail
enddef

def PopupTitle(session: dict<any>): string
  var alias: string = get(session, 'alias', '')
  if !get(session, 'embedded', false)
    var label = strtrans(get(session, 'name', 'terminal'))
    return empty(alias) ? $' {label} ' : $' {alias} · {label} '
  endif
  if !session.running && session.status != 0
    return $' 退出码 {session.status}  F8 返回 '
  endif
  var prefix = $' #{session.bufnr}'
  var leaf = fnamemodify(session.launch_dir, ':h:t')
  var title = (empty(alias) ? '' : alias .. ' · ') .. '启动 ' .. (empty(leaf) ? session.launch_dir : leaf)
  var hint = '  F8 隐藏 '
  var width = PopupWidth()
  var room = width - strwidth(prefix .. ' ' .. hint)
  if room > 0
    var shown = strtrans(title)
    if strwidth(shown) > room
      shown = '…' .. TitleTail(title, room - strwidth('…'))
    endif
    if strwidth(shown) <= room
      return prefix .. ' ' .. shown .. hint
    endif
  endif
  if strwidth(prefix .. hint) <= width
    return prefix .. hint
  endif
  return width >= strwidth(hint) ? hint : ' F8 '
enddef

def PopupWidth(): number
  var wanted = float2nr(&columns * ClampPercent(get(g:, 'simpleterminal_width', 82), 82) / 100.0)
  return max([1, min([&columns - 2, max([20, wanted])])])
enddef

def PopupSize(session: dict<any>): dict<any>
  var width = PopupWidth()
  var available = max([1, &lines - &cmdheight - 2])
  var wanted = float2nr(available * ClampPercent(get(g:, 'simpleterminal_height', 76), 76) / 100.0)
  var height = min([available, max([5, wanted])])
  return {minwidth: width, maxwidth: width, minheight: height, maxheight: height,
    title: PopupTitle(session)}
enddef

def ResizePopup()
  if PopupAlive()
    var idx = IndexOfBuffer(winbufnr(s_popup))
    if idx >= 0
      popup_setoptions(s_popup, PopupSize(s_sessions[idx]))
    endif
  endif
enddef

augroup simpleterminal_size
  autocmd!
  autocmd VimResized * call ResizePopup()
augroup END

def OpenPopup(session: dict<any>)
  Hide()
  s_popup = popup_create(session.bufnr, extend(PopupSize(session), {
    pos: 'center',
    border: ConfFlag('simpleterminal_border', true) ? [1, 1, 1, 1] : [0, 0, 0, 0],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    mapping: false,
    zindex: 250,
    highlight: 'Normal',
    borderhighlight: ['SimpleTerminalTitle', 'SimpleTerminalBorder', 'SimpleTerminalBorder', 'SimpleTerminalBorder'],
  }))
  # Visiting a popup establishes recency. Pruning a dead shell or querying
  # the workbench must never count as a visit to its surviving neighbour.
  s_visit += 1
  session.visit = s_visit
  InstallTerminalMaps(s_popup)
  win_execute(s_popup, 'setlocal nonumber norelativenumber signcolumn=no')
  # F8 and F7 leave the buffer in Terminal-Normal mode. :startinsert
  # does not resume the job there. Change mode inside this popup only,
  # without queueing a keystroke that might reach the source window.
  if term_getstatus(session.bufnr) =~# 'normal'
    win_execute(s_popup, 'normal! i')
  endif
enddef

def RefreshTitle(session: dict<any>)
  # A session's name can change after its popup was opened (see Detach()),
  # and the popup keeps the title it was created with. Only our own popup, and
  # only when it is showing this very session.
  if PopupAlive() && winbufnr(s_popup) == get(session, 'bufnr', -1)
    popup_setoptions(s_popup, {title: PopupTitle(session)})
  endif
enddef

def Start(spec: dict<any>, embedded: bool = false): number
  # Everything New() does, returning the new session's buffer number -- or -1
  # -- so that Run() can hand it to a caller.
  if !ValidSpec(spec)
    Warn('could not build a terminal command')
    return -1
  endif
  # No term_finish here, on purpose. It only accepts 'close' or 'open'; the
  # 'noclose' that used to sit here is not a value at all, so term_start() threw
  # E475 and took all of New() down with it -- every :SimpleTerminalNew failed
  # and no session was ever registered. Leaving the option out already gives
  # what 'noclose' was reaching for: the buffer survives the job so the popup
  # still shows what the shell printed on its way out. Prune() reclaims it once
  # nothing is showing it.
  var options: dict<any> = {
    hidden: 1,
    term_name: 'SimpleTerminal:' .. get(spec, 'name', 'shell'),
  }
  if embedded
    # This shell belongs to Vim's inner PTY. A nested editor must not
    # inherit the outer window's title, color query or native IDE route.
    options.env = {JTERM_JVIDE_TUI: '', JTERM_JVIDE_BACKGROUND: '', JTERM_VIM9_AUTO_GUI: '0'}
  endif
  var cwd = get(spec, 'cwd', '')
  if type(cwd) == v:t_string && !empty(cwd)
    if isdirectory(cwd)
      options.cwd = cwd
    else
      # cwd is part of the execution target, not a cosmetic preference. A
      # vanished project must not redirect its command into the editor's cwd.
      Warn('cwd is not a directory: ' .. cwd .. '; refusing to start')
      return -1
    endif
  endif
  var buf = -1
  options.exit_cb = (job, status) => OnExit(buf, job, status)
  try
    buf = term_start(spec.command, options)
  catch
    Warn('term_start() failed: ' .. v:exception)
    return -1
  endtry
  if buf <= 0
    Warn('term_start() failed')
    return -1
  endif
  # Close the previous popup only after the new job exists: a failed New()
  # used to Hide() first and leave the user staring at an empty screen while
  # the still-running session sat hidden.
  Hide()
  var remote = !!get(spec, 'remote', false)
  var workspace = WorkspaceIdentity(get(spec, 'workspace', {}))
  # Buffer-local breadcrumbs so a sibling looking at a terminal buffer can
  # tell it is ours and where its shell runs, without going through State().
  setbufvar(buf, 'simpleterminal_remote', remote)
  setbufvar(buf, 'simpleterminal_workspace', workspace)
  add(s_sessions, {
    bufnr: buf,
    name: get(spec, 'name', 'terminal-' .. buf),
    cwd: cwd,
    launch_dir: empty(cwd) ? getcwd() : fnamemodify(cwd, ':p'),
    remote: remote,
    workspace: workspace,
    detached: false,
    embedded: embedded,
    running: true,
    visit: 0,
    status: v:null,
  })
  s_current = len(s_sessions) - 1
  OpenPopup(s_sessions[s_current])
  return buf
enddef

export def New(argument: string = '', local: bool = false)
  # `local` is :SimpleTerminalNew!'s bang -- a shell on this machine even while
  # a remote workspace is ready. Without it the active workspace decides.
  Start(Spec(argument, local))
enddef

# An explicit local directory from the host chooser. Never change the
# source window's cwd or send a cd command into an existing shell.
export def OpenLocal(directory: string): number
  if empty(directory) || directory =~# '[[:cntrl:]]'
    Warn('invalid local directory')
    return -1
  endif
  return Start(LocalSpec('', directory), true)
enddef

# Vim permits only one terminal popup, including popups opened by
# another plugin. Nonterminal menus and previews can coexist.
def TerminalPopup(): bool
  for id in popup_list()
    if id == s_popup || getbufvar(winbufnr(id), '&buftype') ==# 'terminal'
      return true
    endif
  endfor
  return false
enddef

# Read-only tabline queries. Never prune or poll job_status() on redraw.
# A shell opened manually in a regular split isn't hidden either.
def IsHiddenLocal(session: dict<any>): bool
  return session.embedded && !session.remote && session.running
    && bufloaded(session.bufnr) && term_getstatus(session.bufnr) =~# 'running'
    && empty(win_findbuf(session.bufnr))
enddef

export def HiddenLocal(): number
  if s_current < 0 || s_current >= len(s_sessions) || TerminalPopup()
    return 0
  endif
  var session = s_sessions[s_current]
  return IsHiddenLocal(session) ? session.bufnr : 0
enddef

export def HiddenLocals(): list<dict<any>>
  var rows: list<dict<any>> = []
  if empty(s_sessions) || TerminalPopup()
    return rows
  endif
  var current = CurrentBuffer()
  for session in s_sessions
    if IsHiddenLocal(session)
      add(rows, {bufnr: session.bufnr, visit: session.visit, current: session.bufnr == current,
        alias: get(session, 'alias', ''), cwd: session.launch_dir})
    endif
  endfor
  return sort(rows, (a, b) => b.visit - a.visit)
enddef

def LocalSource(): bool
  return &buftype ==# '' && empty(win_gettype()) && !&previewwindow && !&diff
    && bufname() !~# '^\a[[:alnum:]+.-]*://' && empty(get(g:, 'simpleremote_workspace', {}))
    && (!exists('*g:VimrcCanPickTerminal') || g:VimrcCanPickTerminal())
enddef

export def ResumeLocal(buf: number, visit: number = -1): bool
  if buf <= 0 || !LocalSource() || TerminalPopup()
    return false
  endif
  var index = IndexOfBuffer(buf)
  if index < 0 || (visit == -1 ? index != s_current : s_sessions[index].visit != visit)
    return false
  endif
  var session = s_sessions[index]
  if !IsHiddenLocal(session) || !SessionAlive(session)
    return false
  endif
  # SetCurrent() calls Show(), which may prune the target and switch
  # to an unrelated job. Only open the exact session we checked.
  s_current = index
  OpenPopup(session)
  return true
enddef

def LocalContext(): dict<any>
  return {win: win_getid(), buf: bufnr(), path: expand('%:p'), cwd: getcwd()}
enddef

def PickLocalSession(source: dict<any>, row: dict<any>, _openmode: string)
  # Finder restores the source window before Accept, possibly running
  # BufEnter hooks. A resumed search can also belong to another file.
  var index = IndexOfBuffer(row.terminal)
  if index < 0 || source !=# LocalContext() || get(s_sessions[index], 'alias', '') !=# row.alias
      || !ResumeLocal(row.terminal, row.visit)
    Warn('内嵌终端或来源窗口已变化，请重新选择')
  endif
enddef

# Finder clips on the right. Put the shortest distinguishing directory
# suffix first, so two deep .../one/src and .../two/src rows are readable
# even with the preview closed. Identical paths still have distinct IDs.
def DirectoryLabel(parts: list<string>, paths: list<list<string>>): string
  var depth = 0
  for other in paths
    if parts ==# other
      continue
    endif
    var same = 0
    while same < len(parts) && same < len(other) && parts[same] ==# other[same]
      same += 1
    endwhile
    depth = max([depth, same])
  endfor
  return strtrans(join(reverse(parts[: depth]), '/'))
enddef

export def PickLocal(query: string = ''): bool
  if !LocalSource() || TerminalPopup()
    Warn('请从本地编辑窗口选择内嵌终端')
    return false
  endif
  if exists(':SimpleFinderFiles') != 2 && !exists('*simplefinder#Pick')
    Warn('选择内嵌终端需要 SimpleFinder')
    return false
  endif
  var rows: list<dict<any>> = []
  var shells = HiddenLocals()
  var paths = mapnew(shells, (_, item) => reverse(split(item.cwd, has('win32') ? '[/\\]' : '/')))
  for index in range(len(shells))
    var item = shells[index]
    var id = '#' .. item.bufnr
    var title = empty(item.alias) ? id : id .. '  ' .. item.alias
    var directory = strtrans(item.cwd)
    var label = (item.current ? '* ' : '  ') .. title .. '  '
    # A 24-column Finder leaves 20 cells after its marker and ellipsis.
    if strwidth(label .. directory) > 20
      label ..= DirectoryLabel(paths[index], paths) .. '  '
    endif
    label ..= directory
    # Keep terminal output out of the picker. In particular, a Finder
    # "bufnr" would enable buffer previews and unrelated buffer actions.
    add(rows, {display: label, terminal: item.bufnr, visit: item.visit, alias: item.alias,
      keys: [id, item.alias], preview_title: '内嵌终端',
      preview_lines: [title, '', '启动目录', directory]})
  endfor
  if empty(rows)
    Warn('没有可恢复的内嵌终端')
    return false
  endif
  simplefinder#Pick({title: '内嵌终端 · 启动目录', query: query, items: rows,
    exact_key: 'keys', initial_preview: false,
    hint: '⏎ 恢复  ^f 搜索  ^e 预览  Esc 取消', Accept: function(PickLocalSession, [LocalContext()])})
  return true
enddef

export def Run(command: string): number
  # For siblings that want to run something in the workspace terminal and keep
  # a handle on it: opens the popup like :SimpleTerminalNew {command} and
  # returns the terminal's buffer number, or -1 when no terminal was started.
  return Start(Spec(command, false))
enddef

export def Hide()
  # PopupAlive() rather than a bare s_popup test, so that Hide(), Toggle() and
  # Displayed() all decide "is a popup really up" by the same rule. The outcome
  # here is unchanged either way -- popup_close() on a stale id is a silent
  # no-op and s_popup lands on zero regardless -- but Displayed() now leans on
  # that question being answered in one place, and two spellings of it drift.
  if PopupAlive()
    # Reentering the source can grow an intentionally narrow split to
    # 'winwidth' or 'winheight'. Snapshot just before the close so any
    # resizing while the shell was up is retained.
    var index = IndexOfBuffer(winbufnr(s_popup))
    var preserve = index >= 0 && s_sessions[index].embedded && winnr('$') > 1
    var layout = preserve ? winlayout() : []
    var sizes = preserve ? winrestcmd() : ''
    popup_close(s_popup)
    if preserve && layout ==# winlayout() && sizes !=# winrestcmd()
      execute sizes
    endif
  endif
  s_popup = 0
enddef

export def Show()
  var session = Current()
  if empty(session)
    New('')
    return
  endif
  OpenPopup(session)
enddef

export def Toggle()
  if PopupAlive()
    Hide()
  else
    Show()
  endif
enddef

def SetCurrent(index: number)
  # Make s_sessions[index] the current session and show it. Callers have
  # pruned already, so the index is into the live list.
  Hide()
  s_current = index
  Show()
enddef

export def Cycle(delta: number)
  Prune()
  if empty(s_sessions)
    New('')
    return
  endif
  var index = (s_current + delta) % len(s_sessions)
  if index < 0
    index += len(s_sessions)
  endif
  SetCurrent(index)
enddef

def BaseName(session: dict<any>): string
  return substitute(get(session, 'name', ''), ' (detached)$', '', '')
enddef

def AliasSelector(name: string): bool
  return name =~# '^@[A-Za-z][A-Za-z0-9_-]\{0,31}$'
enddef

def FindSession(wanted: string): number
  # Explicit selectors cannot fall through to a similarly named shell.
  if wanted =~# '^@'
    for index in range(len(s_sessions))
      if get(s_sessions[index], 'alias', '') ==# wanted
        return index
      endif
    endfor
    return -1
  elseif wanted =~# '^\d\+$'
    return IndexOfBuffer(str2nr(wanted))
  endif
  var found = -1
  for index in range(len(s_sessions))
    if s_sessions[index].name ==# wanted || BaseName(s_sessions[index]) ==# wanted
      if found >= 0
        return -2
      endif
      found = index
    endif
  endfor
  return found
enddef

export def Select(name: string)
  Prune()
  var wanted = trim(name)
  var index = empty(wanted) ? -1 : FindSession(wanted)
  if index == -2
    Warn('ambiguous session name ' .. wanted .. '; use a buffer number or @alias')
    return
  elseif index < 0
    Warn(empty(s_sessions) ? 'no terminal session' : 'no session named ' .. name)
    return
  endif
  SetCurrent(index)
enddef

export def SetAlias(name: string)
  var target = PopupAlive() ? winbufnr(s_popup) : CurrentBuffer()
  Prune()
  var index = IndexOfBuffer(target)
  if index < 0
    Warn('no live current terminal to label')
    return
  endif
  var alias = trim(name)
  if !empty(alias) && !AliasSelector(alias)
    Warn('alias must be @ followed by 1–32 ASCII letters, digits, _ or -, starting with a letter')
    return
  endif
  if !empty(alias)
    var owner = FindSession(alias)
    if owner >= 0 && owner != index
      Warn('alias already in use: ' .. alias)
      return
    endif
  endif
  s_sessions[index].alias = alias
  RefreshTitle(s_sessions[index])
enddef

export def Complete(arglead: string, _cmdline: string, _cursorpos: number): list<string>
  # Do not Prune() in completion. Use a live snapshot and omit names shared
  # by another session (including its pre-detach name).
  var sessions = filter(copy(s_sessions), (_, session) => SessionAlive(session))
  var counts: dict<number> = {}
  for session in sessions
    var displayed: string = session.name
    var base = BaseName(session)
    counts[displayed] = get(counts, displayed, 0) + 1
    if base !=# displayed
      counts[base] = get(counts, base, 0) + 1
    endif
  endfor
  var names: list<string> = []
  for session in sessions
    var displayed: string = session.name
    if displayed !~# '^@\|^\d\+$' && get(counts, displayed, 0) == 1
      add(names, displayed)
    endif
    var alias: string = get(session, 'alias', '')
    if !empty(alias)
      add(names, alias)
    endif
    add(names, string(session.bufnr))
  endfor
  return empty(arglead) ? names : filter(names, (_, name) => stridx(name, arglead) >= 0)
enddef

export def Kill()
  var target = CurrentBuffer()
  Hide()
  if bufexists(target)
    var job = term_getjob(target)
    if type(job) == v:t_job && job_status(job) ==# 'run'
      job_stop(job)
    endif
    execute 'silent! bwipeout! ' .. target
  endif
  Prune()
enddef

def Deliver(lines: list<string>): bool
  # Type each line, followed by Enter, into the current terminal. Reads
  # CurrentBuffer() *before* Prune() -- see there for why the order matters.
  var target = CurrentBuffer()
  Prune()
  if !Registered(target)
    # Registered(), not bufexists(). The ordinary way a shell dies is with its
    # popup still up, and Reap() then cannot wipe the buffer (E994), so
    # bufexists() stays true for the terminal the user is looking at long after
    # its shell is gone. Guarding on bufexists() therefore waved the dead
    # terminal through to term_sendkeys(), which posts into a pty nobody is
    # reading: no output, no error, no warning -- the command just vanished and
    # the warning below never fired in the one case it was written for.
    #
    # Say which of the two it is. Refusing with 'no terminal session' while
    # three shells are running would send the user looking for the wrong
    # problem -- the sessions are fine, the one they were pointed at has exited.
    Warn(empty(s_sessions) ? 'no terminal session' : 'current terminal has exited')
    return false
  endif
  for line in lines
    term_sendkeys(target, line .. "\<CR>")
  endfor
  return true
enddef

export def Send(text: string)
  Deliver([text])
enddef

export def SendRange(count: number, line1: number, line2: number, text: string)
  # :SimpleTerminalSend's entry point. With a range (or a count) the lines of
  # the current buffer go first, one Enter after each; any argument text
  # follows. `count` is 0 when neither was given, which is how a plain
  # :SimpleTerminalSend {text} keeps working.
  var lines: list<string> = []
  if count > 0
    lines = getline(line1, line2)
  endif
  if !empty(text)
    add(lines, text)
  endif
  if empty(lines)
    Warn('nothing to send')
    return
  endif
  Deliver(lines)
enddef

def Detach(session: dict<any>)
  # The workspace this shell was opened in is gone or no longer the active
  # one. The shell itself is an independent process and keeps running; only
  # the label changes so that Cycle() and List() no longer present it as the
  # active workspace's terminal.
  if get(session, 'detached', false)
    return
  endif
  session.detached = true
  session.name = BaseName(session) .. ' (detached)'
  RefreshTitle(session)
enddef

def Reattach(session: dict<any>, workspace: dict<any>)
  # The workspace came back (same kind, target and root); the shell was there
  # all along. Adopt the new connection generation and drop the label.
  session.workspace = WorkspaceIdentity(workspace)
  setbufvar(session.bufnr, 'simpleterminal_workspace', session.workspace)
  if get(session, 'detached', false)
    session.detached = false
    session.name = BaseName(session)
    RefreshTitle(session)
  endif
enddef

def SameWorkspace(session: dict<any>, workspace: dict<any>): bool
  var mine = get(session, 'workspace', {})
  if empty(mine) || empty(workspace)
    return false
  endif
  # Text() on both sides: `mine` is normalised, but `workspace` is whatever the
  # live snapshot or the event payload holds.
  return Text(get(mine, 'kind', '')) ==# Text(get(workspace, 'kind', ''))
    && Text(get(mine, 'target', '')) ==# Text(get(workspace, 'target', ''))
    && Text(get(mine, 'root', '')) ==# Text(get(workspace, 'root', ''))
enddef

def LiveWorkspace(): dict<any>
  var workspace = get(g:, 'simpleremote_workspace', {})
  return type(workspace) == v:t_dict ? workspace : {}
enddef

def Attributable(session: dict<any>): bool
  # Can the connection events say anything about this session? Only a remote
  # one that recorded a workspace identity at New() time. A provider hook that
  # reports remote: true without a workspace is running shells SimpleRemote
  # knows nothing about, and neither do we -- leave them alone.
  return get(session, 'remote', false) && !empty(get(session, 'workspace', {}))
enddef

def WorkspaceGone(session: dict<any>, event: dict<any>): bool
  # Did the Disconnected event take this session's workspace away? SimpleRemote
  # unlets g:simpleremote_workspace before it fires, so "still connected" can
  # only be told from the id the session stored at New() time. A payload that
  # names the workspace it dropped is trusted first; without one, no live
  # workspace with our id means ours is the one that went.
  # Ids are compared as text, see Text(): a provider is free to hand back one
  # that is not a number.
  var mine = Text(get(get(session, 'workspace', {}), 'id', -1))
  var dropped = get(event, 'workspace', {})
  if type(dropped) == v:t_dict && has_key(dropped, 'id')
    return Text(dropped.id) ==# mine
  endif
  return Text(get(LiveWorkspace(), 'id', -1)) !=# mine
enddef

export def OnRemoteDisconnected()
  # User SimpleRemoteDisconnected. A workspace switch fires this with reason
  # 'reconnect' before Connecting/Connected; nothing is decided until the new
  # workspace is known, see OnRemoteConnected(). For a real disconnect the
  # remote sessions of the workspace that went away are detached -- renamed by
  # default, stopped when g:simpleterminal_remote_on_disconnect is 'kill'.
  var event = get(g:, 'simpleremote_event', {})
  if type(event) != v:t_dict
    event = {}
  endif
  if get(event, 'reason', '') ==# 'reconnect'
    return
  endif
  var kill = DisconnectPolicy() ==# 'kill'
  # The terminal the user is on, as a buffer number, before the list is rebuilt.
  # s_current is an index into the list as it stands now, so dropping a session
  # that sits *before* it slides every later session one place forward and the
  # index quietly comes to name the wrong shell -- and Prune() below, which
  # re-derives s_current from s_sessions[s_current], would then anchor onto that
  # wrong shell rather than notice. :SimpleTerminalToggle and
  # :SimpleTerminalSend went to somebody else's terminal, which is the one thing
  # that must never happen quietly.
  var current_buf = CurrentBuffer()
  var kept: list<dict<any>> = []
  # Where the current session lands in the rebuilt list -- the position it
  # keeps, or, when it is the one being stopped, the neighbour that slides into
  # its place. Only used when its buffer is gone from the list.
  var fallback = -1
  for index in range(len(s_sessions))
    var session = s_sessions[index]
    if index == s_current
      fallback = len(kept)
    endif
    var gone = Attributable(session)
      && !get(session, 'detached', false)
      && WorkspaceGone(session, event)
    if !gone
      add(kept, session)
    elseif !kill
      Detach(session)
      add(kept, session)
    else
      var bufnr = get(session, 'bufnr', -1)
      if PopupAlive() && winbufnr(s_popup) == bufnr
        Hide()
      endif
      if bufexists(bufnr)
        var job = term_getjob(bufnr)
        if type(job) == v:t_job && job_status(job) ==# 'run'
          job_stop(job)
        endif
        add(s_orphans, bufnr)
      endif
    endif
  endfor
  s_sessions = kept
  s_current = IndexOfBuffer(current_buf)
  if s_current < 0 && !empty(s_sessions)
    s_current = min([max([fallback, 0]), len(s_sessions) - 1])
  endif
  Prune()
enddef

export def OnRemoteConnected()
  # User SimpleRemoteConnected. Nothing destructive: sessions opened in the
  # workspace that just came (back) up are re-adopted -- a plain reconnect
  # bumps the connection id, and a session detached by an earlier disconnect
  # loses the label -- while remote sessions of any other workspace are
  # labelled detached, so a switch between hosts leaves the old shell
  # recognisable in Cycle() and List().
  var workspace = LiveWorkspace()
  if empty(workspace)
    var event = get(g:, 'simpleremote_event', {})
    if type(event) == v:t_dict && has_key(event, 'kind')
      workspace = event
    endif
  endif
  if empty(workspace)
    return
  endif
  for session in s_sessions
    if !Attributable(session)
      continue
    endif
    if SameWorkspace(session, workspace)
      Reattach(session, workspace)
    else
      Detach(session)
    endif
  endfor
enddef

def Target(session: dict<any>): string
  if !get(session, 'remote', false)
    return 'local'
  endif
  var workspace = get(session, 'workspace', {})
  if empty(get(workspace, 'target', ''))
    return 'remote'
  endif
  return printf('%s:%s', get(workspace, 'kind', ''), workspace.target)
enddef

export def List()
  Prune()
  if empty(s_sessions)
    echomsg '[SimpleTerminal] no sessions'
    return
  endif
  for index in range(len(s_sessions))
    var session = s_sessions[index]
    var workspace = get(session, 'workspace', {})
    var alias: string = get(session, 'alias', '')
    var location: string = get(workspace, 'root', '')
    if empty(location)
      location = get(session, 'cwd', '')
    endif
    echomsg printf('%s %d  %s  %s  %s  %s%s%s', index == s_current ? '*' : ' ',
      session.bufnr, get(session, 'remote', false) ? 'R' : 'L', strtrans(session.name),
      strtrans(Target(session)), get(session, 'running', false) ? 'running' : 'exited',
      empty(alias) ? '' : '  ' .. alias,
      empty(location) ? '' : '  ' .. strtrans(location))
  endfor
enddef

# Parsing resolves relative filenames immediately. Use an isolated local
# directory so this command never overwrites the caller's :cd - history.
def ParseOutput(lines: list<string>, cwd: string): dict<any>
  var input = {lines: lines, efm: &errorformat}
  var saved = getcwd()
  if empty(cwd) || fnamemodify(cwd, ':p') ==# fnamemodify(saved, ':p')
    return getqflist(input)
  endif
  var parsed: dict<any> = {}
  var parser = popup_create('', {hidden: true})
  try
    setwinvar(parser, 'input', input)
    win_execute(parser, [
      'try',
      '  noautocmd lcd! ' .. fnameescape(cwd),
      '  w:parsed = getqflist(w:input)',
      'finally',
      '  noautocmd lcd! ' .. fnameescape(saved),
      'endtry',
    ])
    parsed = getwinvar(parser, 'parsed', {})
  finally
    popup_close(parser)
  endtry
  return parsed
enddef

# Do not prune first: that could silently select a different terminal.
export def Quickfix(location: bool = false)
  var owner = win_getid()
  var buf = PopupAlive() ? winbufnr(s_popup) : CurrentBuffer()
  var index = IndexOfBuffer(buf)
  if index < 0 || !bufloaded(buf)
    Warn('no terminal output available')
    return
  endif
  var session = s_sessions[index]
  if session.remote || session.detached
    Warn('quickfix import requires a local terminal')
    return
  endif
  var cwd = session.launch_dir
  if !empty(cwd) && !isdirectory(cwd)
    Warn('terminal working directory no longer exists')
    return
  endif
  var lines: list<string> = []
  if term_getstatus(buf) =~# 'running'
    var scrolled = term_getscrolled(buf)
    if scrolled > 0
      lines = getbufline(buf, 1, scrolled)
    endif
    for row in range(1, term_getsize(buf)[0])
      add(lines, term_getline(buf, row))
    endfor
  else
    lines = getbufline(buf, 1, '$')
  endif
  var entries: list<dict<any>> = []
  try
    var parsed = ParseOutput(lines, cwd)
    # Watch commands can print the same diagnostics on every build. Keep
    # distinct messages, severities and ranges, even at a shared location.
    var seen: dict<bool> = {}
    for item in get(parsed, 'items', [])
      if item.valid && item.bufnr > 0 && item.lnum > 0
        var key = string(item)
        if has_key(seen, key)
          continue
        endif
        seen[key] = true
        add(entries, item)
      endif
    endfor
  catch /^Vim/
    Warn('could not parse terminal output: ' .. v:exception)
    return
  endtry
  if empty(entries)
    Warn('no file locations matched errorformat')
    return
  endif
  var title = 'SimpleTerminal ' .. buf
  var context = {simpleterminal: buf, cwd: cwd}
  var target = location ? 'location list' : 'quickfix'
  # Re-running the import on a quiet terminal must not evict useful history.
  # Avoid copying an unrelated project-wide list just to compare it.
  var fields = {size: 0, context: 0, title: 0}
  var current = location ? getloclist(owner, fields) : getqflist(fields)
  if get(current, 'size', 0) == len(entries) && current.title ==# title
      && type(current.context) == v:t_dict && current.context ==# context
      && (location ? getloclist(owner) : getqflist()) ==# entries
    echo '[SimpleTerminal] ' .. target .. ' already up to date'
    return
  endif
  var spec = {nr: '$', title: title, context: context, items: entries}
  var result = location ? setloclist(owner, [], ' ', spec) : setqflist([], ' ', spec)
  if result == 0
    if exists('#User#SimpleResultsChanged')
      try
        silent doautocmd <nomodeline> User SimpleResultsChanged
      catch
        # The list is already published. A failing listener must not abort the export.
      endtry
    endif
    echo printf('[SimpleTerminal] %d %s entries', len(entries), target)
  else
    Warn('could not update ' .. target)
  endif
enddef

# Match by launch directory or by the complete SimpleRemote identity. This
# check is also used on the workbench's hot path, without filesystem calls,
# provider calls, mutation of the session list or a switch of active shell.
def Owns(session: dict<any>, root: string, workspace: dict<any>): bool
  if !session.running || session.detached
    return false
  endif
  if session.remote
    if empty(workspace) || get(workspace, 'invalid', false)
        || empty(get(workspace, 'kind', '')) || empty(get(workspace, 'target', ''))
        || empty(get(workspace, 'root', '')) || !has_key(workspace, 'id')
        || !SameWorkspace(session, workspace)
        || Text(session.workspace.id) !=# Text(workspace.id)
      return false
    endif
  elseif !empty(workspace) || empty(root) || session.cwd !=# root
    return false
  endif
  var target = session.bufnr
  return target > 0 && bufexists(target) && term_getstatus(target) =~# 'running'
enddef

export def WorkbenchTarget(root: string, workspace: dict<any>): dict<any>
  if s_current < 0 || s_current >= len(s_sessions)
    return {}
  endif
  var session = s_sessions[s_current]
  return Owns(session, root, workspace) ? {buffer: session.bufnr} : {}
enddef

export def HasProject(root: string, workspace: dict<any>): bool
  for session in s_sessions
    if Owns(session, root, workspace)
      return true
    endif
  endfor
  return false
enddef

# Use the source buffer's identity. A connected global workspace alone
# cannot prove that a local file or an old remote buffer belongs to it.
def SourceProject(): dict<any>
  try
    if bufname() =~# '^remote://'
      if !exists('*g:VimrcSourceWorkspace')
        return {}
      endif
      var remote: any = g:VimrcSourceWorkspace()
      return type(remote) == v:t_dict && !empty(remote) && !get(remote, 'invalid', false)
        ? {root: '', workspace: remote} : {}
    endif
    if &buftype !=# '' || bufname() =~# '^\a[[:alnum:]+.-]*://'
      return {}
    endif
    var root = SourceRoot()
    return type(root) == v:t_string && !empty(root) && isdirectory(root)
      ? {root: root, workspace: {}} : {}
  catch
    return {}
  endtry
enddef

def Matches(session: dict<any>, project: dict<any>): bool
  return !empty(project) && Owns(session, project.root, project.workspace)
enddef

export def CompleteProject(lead: string, _cmdline: string, _cursorpos: number): list<string>
  var project = SourceProject()
  var aliases: list<string> = []
  for session in s_sessions
    var alias = get(session, 'alias', '')
    if !empty(alias) && stridx(alias, lead) == 0 && Matches(session, project)
      add(aliases, alias)
    endif
  endfor
  return aliases
enddef

def PickSession(row: dict<any>, _openmode: string)
  Prune()
  var index = IndexOfBuffer(row.terminal)
  # A resumed search can outlive a session or a remote connection. Do not
  # fall through to Show(), which may start a new shell or pick a neighbour.
  if index < 0 || get(job_info(term_getjob(row.terminal)), 'process', -1) != row.process
      || s_sessions[index].workspace !=# row.workspace
      || s_sessions[index].detached != row.detached
      || get(s_sessions[index], 'alias', '') !=# row.alias
      || (row.scoped && !Matches(s_sessions[index], SourceProject()))
    Warn('terminal, alias or source workspace changed. Reopen the picker')
    return
  endif
  Hide()
  s_current = index
  OpenPopup(s_sessions[index])
enddef

def PickFrom(query: string, project: dict<any>): bool
  if exists(':SimpleFinderFiles') != 2 && !exists('*simplefinder#Pick')
    Warn('SimpleTerminalPick requires SimpleFinder. Use :SimpleTerminalList to list sessions')
    return false
  endif
  var scoped = !empty(project)
  var rows: list<dict<any>> = []
  for index in range(len(s_sessions))
    var session = s_sessions[index]
    if scoped && !Matches(session, project)
      continue
    endif
    var root = get(session.workspace, 'root', '')
    var location = strtrans(root ==# '' ? session.cwd : root)
    var alias = get(session, 'alias', '')
    var name = strtrans(session.name)
    var target = strtrans(Target(session))
    var title = alias ==# '' ? name : alias .. '  ' .. name
    var label = printf('%s %d  %s  %s  %s', index == s_current ? '*' : ' ',
      session.bufnr, title, target, location)
    # Show identity and location only. Terminal output never enters search
    # results, history or the preview, including for detached workspaces.
    var preview = [title, '', 'Buffer  ' .. session.bufnr, 'Target  ' .. target,
      'Root    ' .. location, 'State   ' .. (session.detached ? 'detached' : 'running')]
    add(rows, {display: label, preview_lines: preview, preview_title: 'Terminal',
      terminal: session.bufnr, process: get(job_info(term_getjob(session.bufnr)), 'process', 0),
      workspace: deepcopy(session.workspace), detached: session.detached, alias: alias, scoped: scoped})
  endfor
  if empty(rows)
    Warn(scoped ? 'no running terminal for this project' : 'no terminal session')
    return false
  endif
  Hide()
  simplefinder#Pick({title: scoped ? 'Project terminals' : 'Terminals', query: query, items: rows,
    hint: '⏎ switch  ^f edit  ^e preview  esc', Accept: PickSession})
  return true
enddef

export def Pick(query: string = '')
  Prune()
  PickFrom(query, {})
enddef

export def Project(query: string = '', pick: bool = false): bool
  Prune()
  var project = SourceProject()
  if empty(project)
    Warn('no verified project for this buffer')
    return false
  endif
  if pick
    return PickFrom(query, project)
  endif
  var alias = trim(query)
  if !empty(alias) && !AliasSelector(alias)
    Warn('use @alias or :SimpleTerminalProject! to search')
    return false
  endif
  var best = -1
  for index in range(len(s_sessions))
    var session = s_sessions[index]
    if (empty(alias) || alias ==# get(session, 'alias', '')) && Matches(session, project)
        && (best < 0 || session.visit > s_sessions[best].visit)
      best = index
    endif
  endfor
  if best < 0
    Warn('no matching running terminal for this project')
    return false
  endif
  # Never call Show(): it may choose a neighbour or even start a new job.
  var chosen = s_sessions[best]
  if !SessionAlive(chosen)
    Warn('project terminal exited')
    return false
  endif
  Hide()
  s_current = best
  OpenPopup(chosen)
  return true
enddef

# This is an explicit editor action, never an automatic reaction to a read or
# state update. Text goes directly to the existing PTY, not through :execute.
export def SendWorkbenchLine(root: string, workspace: dict<any>, text: string)
  if strlen(text) > 4096 || empty(trim(text))
      || substitute(text, "\t", '', 'g') =~# '[[:cntrl:]]'
    throw '[SimpleTerminal] source line is empty, oversized or contains control keys'
  endif
  var proof = WorkbenchTarget(root, workspace)
  if empty(proof)
    throw '[SimpleTerminal] no live current terminal for this exact source workspace'
  endif
  var target = proof.buffer
  Prune()
  if CurrentBuffer() != target || !Registered(target)
    throw '[SimpleTerminal] current terminal exited or changed before delivery'
  endif
  # Keep the exact proved PTY even if pruning retired a neighbouring session.
  term_sendkeys(target, text .. "\<CR>")
enddef

export def State(): dict<any>
  Prune()
  return {
    sessions: deepcopy(s_sessions),
    current: s_current,
    popup: PopupAlive() ? s_popup : 0,
  }
enddef

export def Health()
  Prune()
  echomsg 'SimpleTerminal health'
  echomsg $'  terminal: {has("terminal") ? "yes" : "no"}'
  echomsg $'  popupwin: {has("popupwin") ? "yes" : "no"}'
  echomsg $'  popup: {PopupAlive() ? "open" : "closed"}'
  echomsg $'  sessions: {len(s_sessions)}'
  echomsg $'  pending wipe: {len(filter(copy(s_orphans), (_, bufnr) => bufexists(bufnr)))}'
  var provider = exists('*g:SimpleRemoteTerminalSpec')
  echomsg $'  remote provider: {provider ? "available" : "absent"}'
  echomsg $'  remote status: {get(g:, "simpleremote_status", provider ? "unknown" : "n/a")}'
  var spec = 'n/a'
  if provider
    try
      spec = ValidSpec(g:SimpleRemoteTerminalSpec('')) ? 'ready' : 'not ready'
    catch
      spec = 'error: ' .. v:exception
    endtry
  endif
  echomsg $'  remote spec: {spec}'
  echomsg $'  prefer remote: {ConfFlag("simpleterminal_prefer_remote", true) ? "yes" : "no"}'
  echomsg $'  on disconnect: {DisconnectPolicy()}'
enddef
