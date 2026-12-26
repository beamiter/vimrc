vim9script

# =============================================================
# SimpleFinder — fuzzy finder & grep (Vim9 + Rust daemon)
# =============================================================


# ─────────────────── Daemon state ───────────────────
#
# Process lifecycle (start, restart, backoff, liveness, request timeouts) is
# owned by the JVide supervisor; only the request bookkeeping
# below is SimpleFinder's own.

var s_next_id: number = 0

# ─────────────────── Panel state ───────────────────

var s_panel_winid: number = 0
var s_panel_bufnr: number = -1
var s_panel_snapshot: list<string> = []
# changedtick captured after the panel's own writes; a different tick on the
# next keystroke means the buffer was edited outside the render path (paste).
var s_panel_tick: number = 0
var s_source_winid: number = 0
var s_source_bufnr: number = 0
var s_mode: string = ''          # 'files' | 'gitfiles' | 'grep' | 'igrep' | 'symbols' | 'recent' | 'buffers' | 'lines' | 'help'
var s_query: string = ''
var s_file_target: dict<any> = {query: '', suffix: '', lnum: 0, col: 0}
var s_pending_key = ''
var s_expand_key = false
var s_expand_start = -1
const EXPAND_HINT = 'F4 放大'
var s_query_cursor: number = 0   # insertion point, in characters, within s_query
var s_items: list<dict<any>> = []
var s_cursor_idx: number = 0
var s_total: number = 0
var s_current_id: number = 0
var s_debounce_timer: number = 0
var s_tree_refresh_timer: number = 0
var s_project_root: string = ''
var s_local_search_root: string = '' # canonical root of the last local request
var s_scroll_off: number = 0
var s_eff_width: number = 50
var s_eff_height: number = 20
var s_loading: bool = false
var s_error: string = ''
var s_notice: string = ''  # transient panel action failure, search rows are still valid
var s_elapsed_ms: number = 0
var s_capped: bool = false
var s_total_exact: bool = true  # false once the daemon stopped counting matches
var s_stream_id: number = 0     # request whose partial batches are on screen
var s_regex: bool = false
var s_case_mode: string = 'smart'   # 'smart' | 'ignore' | 'sensitive'
var s_hidden: bool = false
var s_no_ignore: bool = false
var s_marked: dict<bool> = {}       # stable item identity -> marked
var s_marked_items: dict<dict<any>> = {} # complete snapshots, including hidden marks
var s_mark_order: list<string> = [] # first-mark order, independent of result sorting
var s_omitted: dict<bool> = {}      # quickfix/location picker only, keyed by original row
var s_omit_history: list<dict<any>> = []
var s_preview_on: bool = false
var s_preview_winid: number = 0
var s_has_session: bool = false     # a search was opened before (for Resume)
var s_include_globs: list<string> = []
var s_exclude_globs: list<string> = []
var s_glob_error: string = ''

# Snapshot of the SimpleRemote workspace owned by the current panel.  An empty
# local_root means the workspace is virtual and search I/O must cross the
# transport; a projection can use the ordinary local daemon unchanged, except
# an sshfs mount, which is searched through the transport too (see
# RemoteTransportFor).
var s_remote_workspace: dict<any> = {}
# True between SimpleRemoteConnecting (or a Disconnected whose reason is
# 'reconnect') and the event that ends the switch.  The snapshot above is kept
# through the gap so an open panel says `searching…` rather than
# `disconnected` while SimpleRemote swaps one connection for the next.
var s_remote_switching: bool = false
var s_remote_job: job = null_job
var s_remote_job_id: number = 0
var s_remote_job_kind: string = ''
var s_remote_job_key: string = ''
var s_remote_stdout: list<string> = []
var s_remote_stderr: list<string> = []
var s_remote_started: list<number> = []
var s_remote_path_format: string = ''
var s_remote_grep_format: string = ''
var s_remote_hex_pending: string = ''
var s_remote_grep_hex_path: string = ''
var s_remote_grep_hex_need_path: bool = true
var s_remote_command_status: number = -1
var s_remote_exit_status: number = -1
var s_remote_channel_closed: bool = false
var s_remote_match_count: number = 0
var s_remote_cap_stopped: bool = false
var s_remote_render_timer: number = 0
var s_remote_file_cache: dict<any> = {key: '', items: []}
var s_remote_preview_cache: list<dict<any>> = []
var s_remote_preview_path: string = ''
var s_remote_preview_epoch: number = 0

# ─────────────────── Recent files ───────────────────

var s_recent_files: list<string> = []

# ─────────────────── Logging ───────────────────

def Log(msg: string)
  simplefinder#core#Log(msg)
enddef

# =============================================================
# Daemon communication layer
#
# The supervisor owns the process; this file only decides what to send and
# what to do with what comes back.
# =============================================================

var s_core_ready: bool = false

def SetupCore()
  if s_core_ready
    return
  endif
  s_core_ready = true
  simplefinder#core#Setup({
    name: 'SimpleFinder',
    path_var: 'simplefinder_daemon_path',
    debug_var: 'simplefinder_debug',
    handshake: {request: {type: 'ping'}, reply_type: 'pong'},
    OnEvent: OnDaemonEvent,
    OnExit: OnDaemonExit,
    OnStart: OnDaemonStart,
    OnReady: OnDaemonReady,
  })
enddef

# ─────────────────── Waiting for the handshake ───────────────────
#
# EnsureBackend() only *starts* the daemon: the ping is on the wire and the
# pong has not come back, so simplefinder#core#HasCap() answers false for
# everything.  A request built in that window has to ask for the lowest common
# denominator — which meant the first grep of a session, of a restart, and of
# every crash-recovery went out with stream:false and came back in one lump.
# That is exactly the search most likely to be slow (nothing is cached yet),
# and :SimpleFinderGrep, GrepWord and GrepVisual are one-shot, so nothing ever
# re-sent them: the help promised streaming that the first search never did.
#
# Requests raised before the pong therefore wait for it and are re-dispatched
# from the panel's live state once capabilities are known.  The wait is
# bounded: a daemon that never answers still gets its request, un-negotiated
# and degraded exactly as before, rather than leaving the panel on `searching…`
# for good.
const NEGOTIATE_BUDGET_MS: number = 2000

var s_negotiated: bool = false      # capabilities known, or given up on
var s_negotiate_timer: number = 0
var s_deferred: bool = false        # a search is waiting for the handshake

def OnDaemonStart()
  # A restart renegotiates: the new process may be a different build.
  s_negotiated = false
  if s_negotiate_timer > 0
    timer_stop(s_negotiate_timer)
  endif
  s_negotiate_timer = timer_start(NEGOTIATE_BUDGET_MS, (_) => {
    s_negotiate_timer = 0
    FinishNegotiation()
  })
enddef

def OnDaemonReady(protocol: number, caps: dict<any>)
  FinishNegotiation()
enddef

def FinishNegotiation()
  if s_negotiate_timer > 0
    timer_stop(s_negotiate_timer)
    s_negotiate_timer = 0
  endif
  s_negotiated = true
  if !s_deferred
    return
  endif
  s_deferred = false
  # The panel may have been closed, or moved to another source, while the ping
  # was in flight.  DispatchSearch() reads the live panel state, so the first
  # thing worth checking is that there is still a panel to fill.
  if s_panel_winid == 0 || empty(getwininfo(s_panel_winid))
    s_loading = false
    return
  endif
  # And the second is that there is still a backend.  Re-dispatching goes
  # through EnsureBackend(), which *starts* the daemon: a request still held
  # when the process went away — :SimpleFinderStop, or a crash the supervisor
  # decided not to restart — would otherwise spawn a new one up to two seconds
  # later, silently undoing the stop.
  if !simplefinder#core#IsRunning()
    s_loading = false
    if s_error ==# ''
      s_error = 'backend stopped before the handshake completed'
    endif
    PanelRender()
    return
  endif
  DispatchSearch()
enddef

# :SimpleFinderStop is an instruction, not a pause: drop anything held for a
# handshake that is never going to arrive, rather than leave the panel on
# `searching…` until the budget runs out.
def CancelNegotiation()
  if s_negotiate_timer > 0
    timer_stop(s_negotiate_timer)
    s_negotiate_timer = 0
  endif
  if !s_deferred
    return
  endif
  s_deferred = false
  s_loading = false
  s_error = 'backend stopped before the handshake completed'
  PanelRender()
enddef

# True when the caller must hold this request back; the flush above re-runs it.
def AwaitNegotiation(): bool
  if s_negotiated
    return false
  endif
  s_deferred = true
  s_loading = true
  s_error = ''
  PanelRender()
  return true
enddef

def EnsureBackend(): bool
  SetupCore()
  return simplefinder#core#Ensure()
enddef

def Send(req: dict<any>): bool
  return simplefinder#core#Send(req)
enddef

def NextId(): number
  s_next_id += 1
  return s_next_id
enddef

# A daemon that dies mid-search must not leave the panel spinning forever.
def OnDaemonExit(code: number, restarting: bool)
  s_pending_key = ''
  if s_current_id <= 0
    return
  endif
  s_loading = false
  s_current_id = 0
  s_error = restarting
    ? printf('Backend exited (code %d); restarting…', code)
    : printf('Backend exited unexpectedly (code %d)', code)
  PanelRender()
enddef

def OnDaemonEvent(ev: dict<any>)
  if !has_key(ev, 'type')
    return
  endif

  # The handshake reply is bookkeeping, not a search result.  A configured
  # filter must fail closed with an old daemon instead of silently searching
  # paths the user explicitly excluded.
  if ev.type ==# 'pong'
    if (!empty(s_include_globs) || !empty(s_exclude_globs))
        && !get(get(ev, 'capabilities', {}), 'path_globs', false)
      if s_current_id > 0
        Send({type: 'cancel', id: s_current_id})
      endif
      s_current_id = 0
      s_loading = false
      s_error = 'backend lacks path-glob support; run :JVideBuild'
      PanelRender()
    endif
    return
  endif

  var id = CoerceNumber(get(ev, 'id', 0), 0)
  # Only handle events for the current active request
  if id != s_current_id
    return
  endif

  if ev.type ==# 'files_result'
    OnFilesResult(ev)
  elseif ev.type ==# 'grep_result'
    OnGrepResult(ev)
  elseif ev.type ==# 'error'
    s_pending_key = ''
    s_loading = false
    s_error = get(ev, 'message', 'Unknown backend error')
    s_current_id = 0
    Log('error from daemon: ' .. s_error)
    PanelRender()
  endif
enddef

export def Stop()
  CancelRelated()
  s_pending_key = ''
  CancelTreeRefresh()
  SetupCore()
  CancelNegotiation()
  simplefinder#core#Stop()
enddef

export def Restart()
  CancelTreeRefresh()
  SetupCore()
  if simplefinder#core#Restart()
    echom '[SimpleFinder] daemon restarted'
  endif
enddef

export def ShowLog()
  simplefinder#core#ShowLog()
enddef

# Configuration is deliberately read at point of use so runtime toggles take
# effect immediately. Every reader still has to enforce the type promised by
# its default: ValidateConfig() can explain a bad vimrc, but a finder must keep
# opening on safe defaults instead of throwing from a redraw or timer callback.
# A quoted number is the classic vimrc slip (`let g:foo = '0'`).  Treating it
# as "not a number, use the default" silently keeps debounce at 50 ms when the
# user asked for 0, and leaves a flag on when they wrote '0' to turn it off.
def CoerceNumber(value: any, default_value: number): number
  if type(value) == v:t_number
    return value
  endif
  if type(value) == v:t_string && value =~# '^[-+]\?\d\+$'
    return str2nr(value)
  endif
  return default_value
enddef

def ConfigNumber(name: string, default_value: number): number
  return CoerceNumber(get(g:, 'simplefinder_' .. name, default_value), default_value)
enddef

def ConfigFlag(name: string, default_value: bool): bool
  var value = get(g:, 'simplefinder_' .. name, default_value)
  if type(value) == v:t_bool
    return value
  endif
  if type(value) == v:t_number
    return value != 0
  endif
  if type(value) == v:t_string && value =~# '^[-+]\?\d\+$'
    return str2nr(value) != 0
  endif
  return default_value
enddef

def ConfigString(name: string, default_value: string): string
  var value = get(g:, 'simplefinder_' .. name, default_value)
  return type(value) == v:t_string ? value : default_value
enddef

def ConfigStringList(name: string, default_value: list<string>): list<string>
  var value = get(g:, 'simplefinder_' .. name, default_value)
  if type(value) != v:t_list
    return copy(default_value)
  endif
  for entry in value
    if type(entry) != v:t_string || entry ==# ''
      return copy(default_value)
    endif
  endfor
  return copy(value)
enddef

# =============================================================
# Configuration validation
#
# A mistyped option is the one failure with no symptom at all: every reader
# goes through get(g:, ...), so the misspelled name is simply never read and
# the line the user did write does nothing, for ever.  Nothing in the plugin
# was in a position to notice, because noticing means knowing the whole set of
# names — which is what the table below is.
# =============================================================

# Every documented option, declared once.  A table beats a wall of ifs for the
# reason that matters here: an option added to plugin/simplefinder.vim and not
# added below is reported as an *unknown* g:simplefinder_ name, so forgetting
# to describe an option fails loudly instead of quietly.
#
#   type      one of v:t_number / v:t_string / v:t_list / v:t_dict
#   flag      a number read as a truth value; v:true/v:false are fine too
#   allowed   the permitted strings
#   min       the smallest value the plugin actually honours
#   min_note  what the plugin does with a smaller one.  Its presence is what
#             makes an out-of-range value a WARN rather than an ERROR: the
#             behaviour is still defined, just not the one that was asked for.
#   items     'string' when a list may hold only non-empty strings
#   no_bang   list entries must not start with '!' — see ReadPathGlobList()
const CONFIG_SPEC: list<dict<any>> = [
  {name: 'debug', type: v:t_number, flag: true},
  {name: 'daemon_path', type: v:t_string},
  {name: 'max_results', type: v:t_number, min: 1},
  {name: 'threads', type: v:t_number, min: 0,
   min_note: 'the daemon runs one worker per core'},
  {name: 'grep_cache', type: v:t_number, flag: true},
  {name: 'debounce_ms', type: v:t_number, min: 0,
   min_note: 'the search fires as soon as the timer can run, as 0 does'},
  {name: 'panel_width', type: v:t_number, min: 24,
   min_note: 'the panel opens at 24 columns'},
  {name: 'position', type: v:t_string, allowed: ['left', 'right']},
  {name: 'close_on_select', type: v:t_number, flag: true},
  {name: 'terminal_ui', type: v:t_number, flag: true},
  {name: 'preview', type: v:t_number, flag: true},
  {name: 'preview_syntax', type: v:t_number, flag: true},
  {name: 'preview_width', type: v:t_number, min: 0,
   min_note: 'the preview picks its own width, exactly as 0 does'},
  {name: 'preview_max_bytes', type: v:t_number, min: 0,
   min_note: 'no size limit is applied, exactly as 0 does'},
  {name: 'preview_cache', type: v:t_number, min: 1,
   min_note: 'one previewed file is always kept'},
  {name: 'remote', type: v:t_number, flag: true},
  {name: 'remote_search_projected', type: v:t_number, flag: true},
  {name: 'hidden', type: v:t_number, flag: true},
  {name: 'no_ignore', type: v:t_number, flag: true},
  {name: 'regex', type: v:t_number, flag: true},
  {name: 'ignore_case', type: v:t_number, flag: true},
  {name: 'smart_case', type: v:t_number, flag: true},
  {name: 'recent_files_max', type: v:t_number, min: 1,
   min_note: 'the list is not trimmed'},
  {name: 'history_max', type: v:t_number, min: 0,
   min_note: 'no query is remembered, as 0 does'},
  {name: 'lines_max', type: v:t_number, min: 1,
   min_note: 'only the first line is listed, exactly as 1 does'},
  {name: 'root', type: v:t_string},
  {name: 'root_markers', type: v:t_list, items: 'string'},
  {name: 'include_globs', type: v:t_list, items: 'string', no_bang: true},
  {name: 'exclude_globs', type: v:t_list, items: 'string', no_bang: true},
  {name: 'symbol_keywords', type: v:t_dict},
  {name: 'symbol_all_languages', type: v:t_number, flag: true},
]

def TypeName(want: number): string
  if want == v:t_number
    return 'a number'
  elseif want == v:t_string
    return 'a string'
  elseif want == v:t_list
    return 'a list'
  endif
  return 'a dictionary'
enddef

# A value short enough to name in a diagnostic without swamping it.
def Brief(value: any): string
  var text = type(value) == v:t_string ? value : string(value)
  return strchars(text) > 40 ? strcharpart(text, 0, 40) .. '…' : text
enddef

def CheckList(spec: dict<any>, name: string, value: list<any>): list<string>
  if get(spec, 'items', '') !=# 'string'
    return []
  endif
  for entry in value
    if type(entry) != v:t_string || entry ==# ''
      return [printf('[ERROR] %s contains %s; every entry must be a non-empty string',
        name, Brief(entry))]
    endif
    # ReadPathGlobList() throws on a leading ! rather than guess which way the
    # user meant to invert the filter, so the search fails before it starts.
    if get(spec, 'no_bang', false) && entry[0] ==# '!'
      return [printf('[ERROR] %s contains %s; an exclusion belongs in '
        .. 'g:simplefinder_exclude_globs, not behind a leading !', name, Brief(entry))]
    endif
  endfor
  return []
enddef

def CheckOption(spec: dict<any>, value: any): list<string>
  var name = 'g:simplefinder_' .. spec.name
  var want: number = spec.type
  # A flag is read with `!= 0`, so v:true and v:false serve as well as 1 and 0.
  var is_bool = type(value) == v:t_bool && get(spec, 'flag', false)
  var quoted_number = want == v:t_number
    && type(value) == v:t_string && value =~# '^[-+]\?\d\+$'
  if type(value) != want && !is_bool && !quoted_number
    # Runtime readers fall back to the declared default. The configured value
    # is still named here so the typo can be fixed instead of staying silent.
    return [printf('[ERROR] %s = %s is not %s', name, Brief(value), TypeName(want))]
  endif
  if is_bool
    return []
  endif

  var problems: list<string> = []
  var number_value = quoted_number ? str2nr(value) : value
  if quoted_number
    add(problems, printf('[WARN] %s = %s is a quoted number; %d is used',
      name, Brief(value), number_value))
  endif
  if want == v:t_number
    if has_key(spec, 'min') && number_value < spec.min
      add(problems, has_key(spec, 'min_note')
        ? printf('[WARN] %s = %d is below the minimum %d; %s',
            name, number_value, spec.min, spec.min_note)
        : printf('[ERROR] %s = %d is below the minimum %d', name, number_value, spec.min))
    endif
    if get(spec, 'flag', false) && number_value != 0 && number_value != 1
      add(problems, printf('[WARN] %s = %d is an on/off flag; anything but 0 means on',
        name, number_value))
    endif
  elseif want == v:t_string && has_key(spec, 'allowed')
    if index(spec.allowed, value) < 0
      add(problems, printf('[ERROR] %s = %s is not one of %s',
        name, Brief(value), join(spec.allowed, '/')))
    endif
  elseif want == v:t_list
    extend(problems, CheckList(spec, name, value))
  endif
  return problems
enddef

# Facts about the configuration that no single option can express on its own.
def CrossCheck(): list<string>
  var problems: list<string> = []

  var daemon_path = get(g:, 'simplefinder_daemon_path', '')
  if type(daemon_path) == v:t_string && daemon_path !=# '' && !executable(daemon_path)
    add(problems, printf('[ERROR] g:simplefinder_daemon_path = %s is not executable — '
      .. 'fix it or clear it to use the JVide daemon',
      Brief(daemon_path)))
  endif

  var root = get(g:, 'simplefinder_root', '')
  if type(root) == v:t_string && root !=# '' && !isdirectory(fnamemodify(root, ':p'))
    add(problems, printf('[ERROR] g:simplefinder_root = %s is not a directory — '
      .. 'the root is detected from the markers instead', Brief(root)))
  endif

  # Both are legal and one simply wins; saying which one saves the user the
  # experiment of grepping for a capital letter and not understanding why.
  if ConfigFlag('ignore_case', false) && ConfigFlag('smart_case', true)
    add(problems, '[WARN] g:simplefinder_ignore_case overrides '
      .. 'g:simplefinder_smart_case; set only one')
  endif

  # The preview popup is never opened narrower than 30 columns, so a width
  # between 1 and 29 does something other than what it says.
  var preview_width = get(g:, 'simplefinder_preview_width', 0)
  if type(preview_width) == v:t_number && preview_width > 0 && preview_width < 30
    add(problems, printf('[WARN] g:simplefinder_preview_width = %d is below the '
      .. 'minimum 30; the preview opens at 30 columns', preview_width))
  endif

  var keywords = get(g:, 'simplefinder_symbol_keywords', {})
  if type(keywords) == v:t_dict
    for [filetype, list] in items(keywords)
      if type(list) != v:t_list
        add(problems, printf('[ERROR] g:simplefinder_symbol_keywords[%s] is not a list — '
          .. "the built-in keywords for that filetype are used instead", filetype))
        continue
      endif
      for keyword in list
        if type(keyword) != v:t_string || keyword ==# ''
          add(problems, printf('[ERROR] g:simplefinder_symbol_keywords[%s] contains %s; '
            .. 'every keyword must be a non-empty string', filetype, Brief(keyword)))
          break
        endif
      endfor
    endfor
  endif
  return problems
enddef

# Everything wrong with the configuration as it stands, as `[LEVEL] fact —
# remedy` lines.  An empty list means there is nothing to say.
#
# Nothing here throws and nothing here changes anything: a bad option is
# reported and then left alone by the code that reads it, because a finder that
# refuses to open is a worse answer to a typo than one that opens on defaults.
export def ValidateConfig(): list<string>
  var problems: list<string> = []
  var known: dict<bool> = {simplefinder_pick_validate: true, simplefinder_initial_query: true}
  for spec in CONFIG_SPEC
    var key = 'simplefinder_' .. spec.name
    known[key] = true
    if has_key(g:, key)
      extend(problems, CheckOption(spec, g:[key]))
    endif
  endfor
  extend(problems, CrossCheck())

  # Only names this plugin owns are considered: g:loaded_simplefinder is the
  # load guard and a bare g:simplefinder belongs to whoever set it, so neither
  # is ours to complain about.
  for key in sort(keys(g:))
    if key =~# '^simplefinder_' && !has_key(known, key)
      add(problems, printf('[ERROR] g:%s is not a SimpleFinder option — check the '
        .. 'spelling against :help simplefinder-config', key))
    endif
  endfor
  return problems
enddef

# Validation runs once, on the first panel of the session, and echoes only the
# ERROR lines: a warning is a value the plugin still honours, and belongs in
# :SimpleFinderHealth where the user went looking for it, rather than in front
# of a search they just asked for.
var s_config_checked: bool = false

def CheckConfigOnce()
  if s_config_checked
    return
  endif
  s_config_checked = true
  for line in ValidateConfig()
    if line =~# '^\[ERROR\]'
      echohl WarningMsg | echom '[SimpleFinder] ' .. line | echohl NONE
    endif
  endfor
enddef

# =============================================================
# Health report
# =============================================================

const PLUGIN_ROOT: string = expand('<sfile>:p:h:h:h')

def PluginVersion(): string
  var manifest = PLUGIN_ROOT .. '/crates/simplefinder/Cargo.toml'
  if !filereadable(manifest)
    return ''
  endif
  # [package] comes first, so the first bare `version =` is the crate's; the
  # 20-line budget keeps `rust-version` and the dependency table out of it.
  for line in readfile(manifest, '', 20)
    var version = matchstr(line, '^version\s*=\s*"\zs[^"]\+\ze"')
    if version !=# ''
      return version
    endif
  endfor
  return ''
enddef

# The daemon's own --version, probed with job_start().
#
# Never system(): this report is what you run *because* something is wedged,
# and a synchronous probe of a wedged binary hangs the very command you are
# using to diagnose it.  The answer is cached per binary — path *and* mtime, so
# a rebuild is probed again — and the report redraws itself when the answer
# lands, so the first one says `probing…` and then fills itself in.
#
# Asynchrony alone is not enough, though.  The failure this command is most
# often run for is a binary that answers nothing at all, and that is precisely
# the one the probe cannot see by itself: job_start() succeeds, the child sits
# there, and exit_cb never arrives — so without a deadline the line reads
# `probing…` for the rest of the session and the user gets no fact whatsoever,
# which is the same dead end as the `[ERROR] daemon` red herring.
var s_probe: dict<any> = {key: '', state: 'idle', version: '', timer: -1}

# A healthy `--version` answers in single-digit milliseconds; three seconds is
# a deadline no working binary can miss and no wedged one can hide behind.
const PROBE_TIMEOUT_MS: number = 3000

def StopProbe()
  if s_probe.timer >= 0
    timer_stop(s_probe.timer)
    s_probe.timer = -1
  endif
enddef

# exit_cb can run before stdout has drained. close_cb can also arrive
# before the exit status. Only the active probe may publish the verdict.
def FinishProbe(answer: dict<any>)
  if s_probe.state !=# 'running' || s_probe.answer isnot answer
      || !answer.closed || !has_key(answer, 'status')
    return
  endif
  StopProbe()
  s_probe.version = matchstr(join(answer.output, ' '), '\d\+\.\d\+\.\d\+')
  s_probe.state = answer.status == 0 && s_probe.version !=# '' ? 'done' : 'failed'
  RefreshHealthBuffer()
enddef

def ProbeVersion(exe: string)
  if exe ==# '' || !has('job')
    return
  endif
  var key = exe .. '@' .. getftime(exe)
  if s_probe.key ==# key && s_probe.state !=# 'idle'
    return
  endif
  # A probe still in flight when a newer one starts no longer owns s_probe, so
  # its deadline would never fire and its child would outlive the report.
  if s_probe.state ==# 'running'
    StopProbe()
    if has_key(s_probe, 'job') && job_status(s_probe.job) ==# 'run'
      job_stop(s_probe.job)
    endif
  endif
  var answer: dict<any> = {output: [], closed: false}
  s_probe = {key: key, state: 'running', version: '', timer: -1, answer: answer}
  var job = job_start(jvide#daemon#Command('simplefinder', exe) + ['--version'], {
    out_cb: (_, msg: string) => {
      add(answer.output, msg)
    },
    close_cb: (_) => {
      answer.closed = true
      FinishProbe(answer)
    },
    exit_cb: (_, status: number) => {
      answer.status = status
      FinishProbe(answer)
    },
    err_io: 'null',
  })
  # job_start() hands back a job even when the exec failed, and then no
  # exit callback ever arrives; without this the report says `probing…` for
  # the rest of the session.
  if job_status(job) ==# 'fail'
    s_probe.state = 'failed'
    return
  endif
  s_probe.job = job
  if !has('timers')
    return
  endif
  s_probe.timer = timer_start(PROBE_TIMEOUT_MS, (_) => {
    if s_probe.key !=# key || s_probe.state !=# 'running'
      return
    endif
    s_probe.timer = -1
    s_probe.state = 'timeout'
    job_stop(job)
    RefreshHealthBuffer()
  })
enddef

# A deadline that fired is a verdict, not an answer: the user who runs the
# command again is asking for another attempt, and a machine that was merely
# thrashing for a moment should not carry a red line for the rest of the
# session.  Only :SimpleFinderHealth itself retries — RefreshHealthBuffer()
# must not, or the report, being redrawn by the very timeout it is showing,
# would re-probe a wedged binary every three seconds for as long as it is on
# screen.
def RetryTimedOutProbe()
  if s_probe.state ==# 'timeout'
    s_probe = {key: '', state: 'idle', version: '', timer: -1}
  endif
enddef

def BinaryLines(): list<string>
  var lines: list<string> = []
  var exe = simplefinder#core#ExePath()
  if exe ==# ''
    exe = simplefinder#core#FindExe()
  endif
  if exe ==# ''
    add(lines, '[ERROR] binary: not found — run :JVideBuild')
    return lines
  endif
  add(lines, printf('[OK] binary: %s', exe))

  var built = getftime(exe)
  var newest = 0
  for source in jvide#daemon#Sources('simplefinder')
    newest = max([newest, getftime(source)])
  endfor
  if built > 0 && newest > built
    add(lines, '[WARN] binary is older than src/ — run :JVideBuild, then restart Vim')
  endif

  ProbeVersion(exe)
  var plugin_version = PluginVersion()
  if s_probe.state ==# 'running'
    add(lines, '[INFO] version: probing…')
  elseif s_probe.state ==# 'idle'
    add(lines, '[INFO] version: not probed — this Vim has no +job')
  elseif s_probe.state ==# 'timeout'
    add(lines, printf('[ERROR] version: the binary did not answer --version '
      .. 'within %ds — it looks wedged; run :JVideBuild, then restart Vim', PROBE_TIMEOUT_MS / 1000))
  elseif s_probe.state ==# 'failed'
    add(lines, '[ERROR] version: the binary did not answer --version — '
      .. 'run :JVideBuild, then restart Vim')
  elseif plugin_version !=# '' && s_probe.version !=# plugin_version
    add(lines, printf('[ERROR] version: daemon %s, plugin %s — an upgrade left the '
      .. 'old binary behind; run :JVideBuild, then restart Vim',
      s_probe.version, plugin_version))
  else
    add(lines, printf('[OK] version: %s', s_probe.version))
  endif
  return lines
enddef

# Nothing here is optional: the daemon is a job, its replies arrive on a
# channel, every debounce is a timer, the panel highlights matches with text
# properties and the preview is a popup.  None of those calls is guarded, so a
# Vim missing any of them does not degrade — it throws.
const REQUIRED_FEATURES: list<string> = ['job', 'channel', 'timers', 'textprop', 'popupwin']

def EnvironmentLines(): list<string>
  var lines: list<string> = []
  add(lines, printf('[%s] vim: %d.%d (needs 9.0 or later, with :vim9script)',
    has('vim9script') ? 'OK' : 'ERROR', v:version / 100, v:version % 100))
  var missing = filter(copy(REQUIRED_FEATURES), (_, f) => !has(f))
  if empty(missing)
    add(lines, printf('[OK] features: %s',
      join(mapnew(REQUIRED_FEATURES, (_, f) => '+' .. f), ', ')))
  else
    add(lines, printf('[ERROR] features: missing %s — rebuild Vim with them',
      join(mapnew(missing, (_, f) => '+' .. f), ', ')))
  endif
  add(lines, printf('[%s] encoding: %s',
    &encoding ==# 'utf-8' ? 'OK' : 'WARN', &encoding))
  return lines
enddef

def RuntimeLines(): list<string>
  var lines: list<string> = []
  var core = simplefinder#core#Health()
  if !core.running && core.starts == 0
    # The daemon starts with the first search, so before then `not running` is
    # the expected state and not a fault.  Reporting it as an error opened the
    # one command a user runs when something is wrong with a red herring, and
    # sent every bug report that quoted it down the same blind alley.
    add(lines, '[INFO] daemon: not started yet — it starts with the first search')
    return lines
  endif
  extend(lines, simplefinder#core#HealthLines())
  if simplefinder#core#Ready() && empty(simplefinder#core#Caps())
    add(lines, '[WARN] daemon predates the capability handshake — '
      .. 'run :JVideBuild, then restart Vim')
  endif
  return lines
enddef

# The SimpleRemote functions the remote code paths call.  A missing one is not
# fatal -- each caller degrades to a message -- but the message shows up in
# the middle of a search, and this is where a user goes to find out why.
const REMOTE_API: list<string> = [
  'g:SimpleRemoteShellCommand', 'g:SimpleRemoteReadFile',
  'g:SimpleRemoteTreeSetRoot', 'g:SimpleRemoteRemotePath',
]
# What :SimpleFinderRemoteWorkspaces needs; it works with no workspace open,
# so it is reported separately and never as a fault of the active one.
const REMOTE_PICKER_API: list<string> = [
  'g:SimpleRemoteRecentWorkspaces', 'g:SimpleRemoteProfiles',
  'g:SimpleRemoteOpenWorkspace',
]

def MissingFunctions(names: list<string>): list<string>
  return filter(copy(names), (_, name) => exists('*' .. name) != 1)
enddef

# Whether :SimpleFinderRemoteWorkspaces has the API it needs -- or nothing at
# all.  With a workspace open the picker is part of the picture; with none it
# is the answer to the question the report just raised: how do I get one.
#
# Unless there is no SimpleRemote to pick from.  With no workspace and not one
# of these functions defined, the plugin is simply not installed, and three
# unfamiliar names in a report meant to be pasted into a bug report send its
# reader down a blind alley -- the same reason a daemon that has not started
# yet is not reported as an error.  Any of them existing means a SimpleRemote
# is there and its picker's state is worth a line.
def RemotePickerLines(active: bool): list<string>
  var missing = MissingFunctions(REMOTE_PICKER_API)
  if !active && len(missing) == len(REMOTE_PICKER_API)
    return []
  endif
  if empty(missing)
    return ['[INFO] remote workspace picker: :SimpleFinderRemoteWorkspaces available']
  endif
  return [printf('[INFO] remote workspace picker: unavailable, missing %s',
    join(missing, ', '))]
enddef

def RemoteContextLines(): list<string>
  var lines: list<string> = []
  var remote = ActiveRemoteWorkspace()
  if empty(remote)
    var status = get(g:, 'simpleremote_status', '')
    var reason = !ConfigFlag('remote', true)
      ? 'g:simplefinder_remote = 0'
      : type(status) == v:t_string && status !=# '' && status !=# 'disconnected'
        ? 'SimpleRemote status: ' .. status
        : 'no SimpleRemote workspace'
    add(lines, printf('[INFO] remote workspace: inactive (%s)', reason))
    extend(lines, RemotePickerLines(false))
    return lines
  endif
  var local_root = get(remote, 'local_root', '')
  var mode = get(remote, 'mode', '')
  add(lines, printf('[INFO] remote workspace: %s:%s:%s (mode %s%s)',
    remote.kind, remote.target, remote.root, mode ==# '' ? 'unknown' : mode,
    empty(local_root) ? '' : ', projected to ' .. local_root))
  # Which of the two engines a search runs on, and where.  In a virtual
  # workspace there is one answer; a projection has both and the choice is a
  # setting, so the report says which one is in force.
  if RemoteTransportFor(remote)
    add(lines, printf('[INFO] remote search: through the SimpleRemote transport in %s%s',
      RemoteSearchRoot(remote),
      empty(local_root) ? '' : ' (g:simplefinder_remote_search_projected = 1)'))
  else
    add(lines, printf('[INFO] remote search: local daemon on %s%s',
      ProjectedSearchRoot(remote),
      mode ==# 'sshfs' ? ' (g:simplefinder_remote_search_projected = 0)' : ''))
  endif
  var tree_root = get(remote, 'tree_root', '')
  if tree_root !=# '' && tree_root !=# CleanRemoteRoot(remote)
    add(lines, printf('[INFO] remote tree root: %s (%s)', tree_root,
      RemoteSearchSubdir(remote) !=# ''
        ? 'searches run there; g:simpleremote_sync_tree_root = 0'
        : get(g:, 'simpleremote_sync_tree_root', 1) != 0
          ? 'view only; searches run in the workspace root'
          : 'outside the workspace; searches run in the workspace root'))
  endif
  var runtime = get(remote, 'runtime', '')
  var protocol = get(remote, 'protocol', '')
  add(lines, printf('[INFO] remote transport: %s%s',
    type(runtime) == v:t_string && runtime !=# ''
      ? runtime : 'ssh/docker fallback (no SimpleRemote runtime)',
    type(protocol) == v:t_string && protocol !=# '' ? ' (protocol ' .. protocol .. ')' : ''))
  var missing = MissingFunctions(REMOTE_API)
  if empty(missing)
    add(lines, printf('[OK] SimpleRemote API: %s present', join(REMOTE_API, ', ')))
  else
    add(lines, printf('[WARN] SimpleRemote API: missing %s — the workspace is '
      .. 'published by a SimpleRemote too old for this SimpleFinder; update it',
      join(missing, ', ')))
  endif
  extend(lines, RemotePickerLines(true))
  return lines
enddef

def ContextLines(): list<string>
  var lines: list<string> = []
  add(lines, printf('[INFO] project root: %s',
    s_project_root ==# '' ? '(resolved on the first search)' : s_project_root))
  extend(lines, RemoteContextLines())
  try
    var includes = ReadPathGlobList('simplefinder_include_globs')
    var excludes = ReadPathGlobList('simplefinder_exclude_globs')
    add(lines, printf('[INFO] path globs: %d include, %d exclude',
      len(includes), len(excludes)))
  catch
    # A glob list this file refuses to read is not cosmetic: the panel opens
    # on the error instead of on results.
    add(lines, '[ERROR] path globs: ' .. v:exception)
  endtry
  add(lines, printf('[INFO] preview: %s',
    ConfigFlag('preview', true)
      ? 'on by default' : 'off (g:simplefinder_preview = 0)'))
  return lines
enddef

# Fixed sections, always in this order and always present, so two reports from
# two machines can be read side by side and a missing fact reads as a missing
# fact rather than as a shorter report.
def AddSection(lines: list<string>, title: string, body: list<string>)
  add(lines, '')
  add(lines, title)
  extend(lines, body)
enddef

def HealthReport(): list<string>
  SetupCore()
  var lines = ['SimpleFinder health', repeat('─', 60)]
  AddSection(lines, 'ENVIRONMENT', EnvironmentLines())
  AddSection(lines, 'BINARY', BinaryLines())
  var config = ValidateConfig()
  AddSection(lines, 'CONFIG', empty(config)
    ? ['[OK] every option holds a value this plugin understands']
    : config)
  AddSection(lines, 'RUNTIME', RuntimeLines())
  AddSection(lines, 'CONTEXT', ContextLines())
  return lines
enddef

const HEALTH_BUFNAME = 'SimpleFinderHealth'
var s_health_bufnr: number = -1

# Redraw the report in place, without stealing focus, when the version probe
# lands after the buffer was already on screen.
def RefreshHealthBuffer()
  if s_health_bufnr <= 0 || !bufloaded(s_health_bufnr)
      || empty(win_findbuf(s_health_bufnr))
    return
  endif
  var report = HealthReport()
  setbufvar(s_health_bufnr, '&modifiable', 1)
  deletebufline(s_health_bufnr, 1, '$')
  setbufline(s_health_bufnr, 1, report)
  setbufvar(s_health_bufnr, '&modifiable', 0)
  setbufvar(s_health_bufnr, '&modified', 0)
enddef

# A scratch buffer of our own, never one that a name happened to resolve to.
#
# `:split SimpleFinderHealth` binds the new window to that *file name*, so in a
# directory that holds a file called SimpleFinderHealth the command hijacked
# whatever buffer was editing it: the contents were deleted, 'buftype' was
# forced to nofile so the file could no longer be written back, and 'modified'
# was cleared, so unsaved work vanished with nothing said.  bufadd('') always
# makes a *new* buffer, which can collide with nothing.
def NewHealthBuffer(): number
  var nr = bufadd('')
  bufload(nr)
  setbufvar(nr, '&buftype', 'nofile')
  setbufvar(nr, '&bufhidden', 'hide')
  setbufvar(nr, '&swapfile', 0)
  setbufvar(nr, '&buflisted', 0)
  return nr
enddef

# The report is a scratch buffer rather than a wall of :echom, because it is
# read, scrolled and pasted into bug reports — none of which the message area
# supports, and the last of which is the whole point of the command.
export def Health()
  RetryTimedOutProbe()
  var report = HealthReport()
  var windows = s_health_bufnr > 0 && bufexists(s_health_bufnr)
    ? win_findbuf(s_health_bufnr) : []
  if !empty(windows)
    win_gotoid(windows[0])
  else
    if s_health_bufnr <= 0 || !bufexists(s_health_bufnr)
      s_health_bufnr = NewHealthBuffer()
    endif
    execute 'silent keepalt botright sbuffer ' .. s_health_bufnr
    if bufname('%') ==# ''
      # A name is what makes the window recognisable in :ls! and in the status
      # line, but it is worth having only when it is free: :file on a name some
      # other buffer already holds fails with E95, and an unnamed report reads
      # exactly the same.  'buftype' is already nofile here, so the name binds
      # no file and :w still refuses.
      try
        execute 'silent keepalt file ' .. fnameescape(HEALTH_BUFNAME)
      catch /^Vim\%((\a\+)\)\=:E95:/
      endtry
    endif
  endif
  setlocal buftype=nofile bufhidden=hide noswapfile nobuflisted nowrap
  setlocal modifiable
  silent deletebufline('%', 1, '$')
  setline(1, report)
  setlocal nomodifiable nomodified
  execute 'resize ' .. min([len(report) + 1, max([10, &lines / 2])])
  normal! gg
enddef

# =============================================================
# Event handlers
# =============================================================

def OnFilesResult(ev: dict<any>)
  s_items = []
  for item in get(ev, 'items', [])
    add(s_items, {
      path: get(item, 'path', ''),
      score: get(item, 'score', 0),
      indices: get(item, 'indices', []),
    })
  endfor
  s_total = get(ev, 'total', len(s_items))
  s_capped = get(ev, 'capped', false)
  s_elapsed_ms = get(ev, 'elapsed_ms', 0)
  s_loading = false
  s_error = ''
  s_current_id = 0
  ResetResultCursor()
  PanelRender()
  RunPendingKey()
enddef

def OnGrepResult(ev: dict<any>)
  var id = CoerceNumber(get(ev, 'id', 0), 0)
  # A streaming daemon repaints the same request several times, each batch a
  # refined snapshot rather than an append.  The first batch of a request is a
  # new result set and belongs at the top; a later one must not yank the
  # viewport, so the row under the cursor is followed by its stable identity —
  # a match found late can sort in above it and shift every index below.
  var anchor = ''
  var anchor_row = 0
  # A cursor still pinned at the top has nothing to follow: the reset below
  # lands it right back at (0, 0), so skip the identity work in that case.
  if id != 0 && id == s_stream_id && s_cursor_idx < len(s_items)
      && (s_cursor_idx != 0 || s_scroll_off != 0)
    # PanelRender only assigns identities while marks exist, so assign them
    # here, on demand, before reading the anchor.
    AssignItemIdentities(s_items)
    anchor = ItemIdentity(s_items[s_cursor_idx])
    # Following the identity restores the *selection*; the viewport is a second,
    # independent thing.  Zeroing the scroll offset and letting PanelRender pull
    # it back just far enough to expose the cursor scrolls the whole panel to the
    # top on every batch, so keep the anchored row where the eye left it instead.
    anchor_row = s_cursor_idx - s_scroll_off
  endif

  s_items = []
  for item in get(ev, 'items', [])
    add(s_items, {
      path: get(item, 'path', ''),
      lnum: CoerceNumber(get(item, 'lnum', 0), 0),
      col: CoerceNumber(get(item, 'col', 0), 0),
      col_end: CoerceNumber(get(item, 'col_end', 0), 0),
      spans: get(item, 'spans', []),
      text: get(item, 'text', ''),
    })
  endfor
  s_total = get(ev, 'total', len(s_items))
  s_capped = get(ev, 'capped', false)
  # A daemon that stopped counting at its scan ceiling says so; one too old to
  # know about the field reports total == len(items) anyway, so defaulting to
  # true cannot turn a lower bound into a claimed exact count.
  s_total_exact = get(ev, 'total_exact', true)
  s_elapsed_ms = get(ev, 'elapsed_ms', 0)
  s_error = ''

  # `done` has always been on the wire; until streaming landed it was always
  # true, so a daemon that does not stream still takes exactly this path once.
  var done = get(ev, 'done', true)
  s_loading = !done
  s_current_id = done ? 0 : id
  s_stream_id = done ? 0 : id

  s_cursor_idx = 0
  s_scroll_off = 0
  if anchor !=# ''
    AssignItemIdentities(s_items)
    var found = indexof(s_items, (_, item) => ItemIdentity(item) ==# anchor)
    if found >= 0
      s_cursor_idx = found
      # PanelRender clamps this against the item count and the viewport height.
      s_scroll_off = max([0, found - anchor_row])
    endif
  endif
  PanelRender()
  if done
    RunPendingKey()
  endif
enddef

# =============================================================
# Project root detection
# =============================================================

def ActiveRemoteWorkspace(): dict<any>
  if !ConfigFlag('remote', true)
    return {}
  endif
  var workspace = get(g:, 'simpleremote_workspace', {})
  # The transport kind is opaque here: every byte crosses through
  # g:SimpleRemoteShellCommand() and g:SimpleRemoteReadFile(), so a kind this
  # file has never heard of works exactly like ssh or docker.  Only the shape
  # is checked -- a snapshot without a target or an absolute root cannot be
  # searched.
  if type(workspace) != v:t_dict
      || empty(get(workspace, 'kind', ''))
      || empty(get(workspace, 'target', ''))
      || get(workspace, 'root', '') !~# '^/'
    return {}
  endif
  return copy(workspace)
enddef

# The workspace root without its trailing slash, '/' for the filesystem root.
def CleanRemoteRoot(workspace: dict<any>): string
  var root = substitute(get(workspace, 'root', ''), '/\+$', '', '')
  return root ==# '' ? '/' : root
enddef

# The directory searches run in, relative to the workspace root: '' for the
# root itself, 'a/b' for a subdirectory.
#
# SimpleRemote's tree has a view root (`tree_root`) beside the workspace root.
# With g:simpleremote_sync_tree_root on, re-rooting the tree reconnects the
# workspace, so root and tree_root only differ during a view-only reveal and
# the finder keeps searching the whole workspace.  With it off, re-rooting is
# the tree's only way to say "work here": nothing reconnects, tree_root moves
# and SimpleRemoteTreeRootChanged fires -- so that is the root searches
# follow.  A tree_root outside the workspace is not followed: SimpleRemote
# refuses to read files outside the root, so results there could not be
# previewed or opened.
def RemoteSearchSubdir(workspace: dict<any>): string
  if empty(workspace) || get(g:, 'simpleremote_sync_tree_root', 1) != 0
    return ''
  endif
  var root = CleanRemoteRoot(workspace)
  var tree_root = substitute(get(workspace, 'tree_root', ''), '/\+$', '', '')
  if tree_root ==# '' || tree_root ==# root || tree_root !~# '^/'
    return ''
  endif
  var prefix = root ==# '/' ? '/' : root .. '/'
  if stridx(tree_root, prefix) != 0
    return ''
  endif
  return strpart(tree_root, len(prefix))
enddef

# The absolute remote directory searches run in.
def RemoteSearchRoot(workspace: dict<any>): string
  var root = CleanRemoteRoot(workspace)
  var subdir = RemoteSearchSubdir(workspace)
  if subdir ==# ''
    return root
  endif
  return (root ==# '/' ? '/' : root .. '/') .. subdir
enddef

# The local directory a projected workspace's searches run in.
def ProjectedSearchRoot(workspace: dict<any>): string
  var local_root = substitute(fnamemodify(get(workspace, 'local_root', ''), ':p'),
    '/$', '', '')
  var subdir = RemoteSearchSubdir(workspace)
  return subdir ==# '' ? local_root : local_root .. '/' .. subdir
enddef

# Whether searches in `workspace` cross the SimpleRemote transport rather than
# run the local daemon.
#
# A virtual workspace (no local_root) has nowhere else to run.  A projected
# one usually does: docker-bind and local-map are real local directories and
# the local daemon is the fastest thing that can read them.  sshfs is the
# exception -- it is a FUSE mount, and a daemon walking it reads every file
# over SSH one syscall at a time, which is slower than running `rg` on the
# host and streaming the results back.  Its results still resolve to plain
# local paths under the mount, so they open as ordinary buffers.
def RemoteTransportFor(workspace: dict<any>): bool
  if empty(workspace)
    return false
  endif
  if empty(get(workspace, 'local_root', ''))
    return true
  endif
  return get(workspace, 'mode', '') ==# 'sshfs'
    && ConfigFlag('remote_search_projected', true)
enddef

def RemoteTransportActive(): bool
  return RemoteTransportFor(s_remote_workspace)
enddef

# Whether SimpleRemote is still working on the switch this file is waiting
# for.
#
# The switch opens on Disconnected(reason 'reconnect') or Connecting and
# normally closes on the Connected that follows.  It can also never close:
# SimpleRemote emits Disconnected *before* it starts the transport, and a
# transport that fails to start (no ssh or docker binary, a target the
# transport refuses) clears its globals and returns without another event.
# Nothing would then end the switch, and every later search would sit on
# `searching…` for the rest of the session.
#
# SimpleRemote's own status says which of the two happened: a switch in
# flight is 'connecting kind:target', set before Connecting is emitted, while
# an abandoned one is back to 'disconnected'.  A status this file cannot read
# -- absent, not a string -- is an older SimpleRemote (or a test firing the
# event by hand) and the switch is taken at its word.
def RemoteSwitchPending(): bool
  if !empty(get(g:, 'simpleremote_workspace', {}))
    return true
  endif
  var status = get(g:, 'simpleremote_status', '')
  return type(status) != v:t_string || status !=# 'disconnected'
enddef

# Whether the finder is between two connections and waiting for the new one.
#
# Nothing pushes the end of an abandoned switch, so it is resolved here, on
# the way to every question whose answer depends on it: what to search, where
# the project root is, and whether |:SimpleFinderRoot| may pin a local one.
def RemoteSwitchInProgress(): bool
  if !s_remote_switching
    return false
  endif
  # The switching fallback follows a remote workspace, so it answers to the
  # setting that governs workspace-following: turning the integration off at
  # runtime must not leave the finder chasing the snapshot it took before.
  if !ConfigFlag('remote', true) || !RemoteSwitchPending()
    s_remote_switching = false
    return false
  endif
  return !empty(s_remote_workspace)
enddef

# The workspace a panel opened now should search.  Normally what SimpleRemote
# publishes; during a workspace switch nothing is published, and the panel
# opened in that gap keeps following the connection being replaced -- its
# search waits on `searching…` and SimpleRemoteConnected re-dispatches it
# against the new root -- rather than falling back to a local search of
# whatever the cwd happens to be.
def CurrentRemoteWorkspace(): dict<any>
  var workspace = ActiveRemoteWorkspace()
  if empty(workspace) && RemoteSwitchInProgress()
    return s_remote_workspace
  endif
  return workspace
enddef

def FindProjectRoot(): string
  # CurrentRemoteWorkspace(), not ActiveRemoteWorkspace(): mid-switch the
  # panel still follows the connection being replaced, and a project root
  # taken from the local cwd in that gap would contradict everything else on
  # screen -- the title, the search, and the health report -- for as long as
  # the switch lasts.
  var remote = CurrentRemoteWorkspace()
  if !empty(remote)
    return empty(get(remote, 'local_root', ''))
      ? RemoteSearchRoot(remote) : ProjectedSearchRoot(remote)
  endif
  var configured = ConfigString('root', '')
  if configured !=# ''
    var root = fnamemodify(configured, ':p')
    if isdirectory(root)
      return substitute(root, '/$', '', '')
    endif
  endif
  var markers = ConfigStringList('root_markers',
    ['.git', 'Cargo.toml', 'package.json', 'go.mod', 'CMakeLists.txt', 'Makefile', '.project_root'])
  var dir = expand('%:p:h')
  if dir ==# ''
    dir = getcwd()
  endif
  var prev = ''
  while dir !=# prev
    for m in markers
      if isdirectory(dir .. '/' .. m) || filereadable(dir .. '/' .. m)
        return dir
      endif
    endfor
    prev = dir
    dir = fnamemodify(dir, ':h')
  endwhile
  return getcwd()
enddef

def ReadPathGlobList(option: string): list<string>
  var configured = get(g:, option, [])
  if type(configured) != v:t_list
    throw option .. ' must be a list of strings'
  endif
  var result: list<string> = []
  for value in configured
    if type(value) != v:t_string || value ==# ''
      throw option .. ' must contain only non-empty strings'
    endif
    if value[0] ==# '!'
      throw option .. ' entries must not start with !; use the separate exclude option'
    endif
    add(result, value)
  endfor
  return result
enddef

def SnapshotPathGlobs(mode: string)
  s_include_globs = []
  s_exclude_globs = []
  s_glob_error = ''
  if index(['files', 'grep', 'igrep', 'symbols'], mode) < 0
    return
  endif
  try
    s_include_globs = ReadPathGlobList('simplefinder_include_globs')
    s_exclude_globs = ReadPathGlobList('simplefinder_exclude_globs')
  catch
    s_include_globs = []
    s_exclude_globs = []
    s_glob_error = v:exception
  endtry
enddef

def PathGlobsReady(): bool
  if s_glob_error !=# ''
    s_loading = false
    s_error = s_glob_error
    PanelRender()
    return false
  endif
  # Remote searches apply globs in the transport command (rg --glob / the
  # portable fallback).  The local daemon's path_globs capability is irrelevant
  # there, and an older daemon left running from a previous local search must
  # not fail-close a remote listing that never talks to it.
  if RemoteTransportActive()
    return true
  endif
  if (!empty(s_include_globs) || !empty(s_exclude_globs))
      && simplefinder#core#Ready() && !simplefinder#core#HasCap('path_globs')
    s_loading = false
    s_error = 'backend lacks path-glob support; run :JVideBuild'
    PanelRender()
    return false
  endif
  return true
enddef

# =============================================================
# Panel UI
# =============================================================

const LOCAL_SOURCES = ['files', 'buffers', 'recent', 'windows']
var s_source_index = -1
var s_source_views: dict<dict<any>> = {}
var s_source_missing = false

# A list picker's mark IDs are row numbers, and display paths can change
# with the working directory. Track the destination across fresh listings,
# keeping two views of the same file distinct even at the same cursor.
def SourceIdentity(item: dict<any>): list<any>
  return [get(item, 'winid', 0), get(item, 'bufnr', 0),
    get(item, 'full_path', get(item, 'path', ''))]
enddef

def RememberSourceView()
  # Until debounce and the backend have settled, old rows can still be
  # visible. Passing through Files quickly must also keep its last anchor.
  if s_source_index < 0 || s_loading || s_debounce_timer > 0
      || s_error !=# '' || s_cursor_idx >= len(s_items)
    return
  endif
  s_source_views[LOCAL_SOURCES[s_source_index]] = {
    target: SourceIdentity(s_items[s_cursor_idx]), row: s_cursor_idx - s_scroll_off}
enddef

def ResetResultCursor()
  s_preview_pick = {}
  s_cursor_idx = 0
  s_scroll_off = 0
  s_source_missing = false
  if s_source_index < 0 || !has_key(s_source_views, LOCAL_SOURCES[s_source_index])
    return
  endif
  # Consume once, on arrival of the new rows. PanelRender clamps the
  # viewport if the result count or the panel height changed meanwhile.
  var view = remove(s_source_views, LOCAL_SOURCES[s_source_index])
  var found = indexof(s_items, (_, item) => SourceIdentity(item) ==# view.target)
  if found >= 0
    s_cursor_idx = found
    s_scroll_off = max([0, found - view.row])
  elseif !empty(s_items)
    s_source_missing = true
    s_notice = 'Result gone. Choose again.'
  endif
enddef

def LocalSourceOwner(): bool
  return LocalProject() && win_id2win(s_source_winid) > 0
    && winbufnr(s_source_winid) == s_source_bufnr && LocalTextBuffer(s_source_bufnr)
enddef

def CycleSource(delta: number)
  if s_source_index < 0 || !LocalSourceOwner() || !empty(s_remote_workspace)
    s_notice = 'Original local window unavailable'
    PanelRender()
    return
  endif
  RememberSourceView()
  var count = len(LOCAL_SOURCES)
  var next = LOCAL_SOURCES[(s_source_index + delta + count) % count]
  if next ==# 'files'
    Files(s_query)
  elseif next ==# 'buffers'
    Buffers(s_query)
  elseif next ==# 'recent'
    RecentFiles(s_query)
  else
    Windows(s_query)
  endif
enddef

def PanelOpen(mode: string, initial_query: string = '', keep_options: bool = false)
  CancelRelated()
  CancelActiveSearch()
  s_deferred = false
  s_source_missing = false
  s_notice = ''
  if s_debounce_timer > 0
    timer_stop(s_debounce_timer)
    s_debounce_timer = 0
  endif
  # Whatever the panel was searching for is now history, even when the user
  # went straight from one source to another without closing it.
  RecordHistory()

  # Editing another file into the old panel window makes that window the new
  # source just as surely as closing/reopening the panel does.
  if s_panel_winid <= 0 || win_id2win(s_panel_winid) == 0
      || winbufnr(s_panel_winid) != s_panel_bufnr
    s_source_winid = win_getid()
    s_source_bufnr = bufnr('%')
  elseif win_getid() != s_panel_winid
    s_source_winid = win_getid()
    s_source_bufnr = bufnr('%')
  endif

  # Only the built-in Windows picker joins this group. Other list pickers
  # may have custom actions, validation and their own query syntax.
  var windows = mode ==# 'list' && get(get(s_list_hooks, '_result_source', {}), 'windows', false)
  var source_index = index(LOCAL_SOURCES, windows ? 'windows' : mode)
  if source_index >= 0 && !LocalSourceOwner()
    source_index = -1
  endif
  var cycling = source_index >= 0 && s_source_index >= 0 && source_index != s_source_index
    && win_getid() == s_panel_winid && bufnr() == s_panel_bufnr && initial_query ==# s_query
  s_source_index = source_index
  var insertion = s_query_cursor
  s_mode = mode
  SetQuery(initial_query)
  if cycling
    s_query_cursor = insertion
  endif
  s_history_idx = -1
  s_items = []
  s_cursor_idx = 0
  s_scroll_off = 0
  s_total = 0
  s_current_id = 0
  s_loading = false
  s_error = ''
  s_elapsed_ms = 0
  s_capped = false
  s_total_exact = true
  s_stream_id = 0
  s_marked = {}
  s_marked_items = {}
  s_mark_order = []
  s_omitted = {}
  s_omit_history = []
  s_has_session = true
  if !keep_options && !cycling
    s_regex = ConfigFlag('regex', false)
    if ConfigFlag('ignore_case', false)
      s_case_mode = 'ignore'
    elseif ConfigFlag('smart_case', true)
      s_case_mode = 'smart'
    else
      s_case_mode = 'sensitive'
    endif
    s_hidden = ConfigFlag('hidden', false)
    s_no_ignore = ConfigFlag('no_ignore', false)
  endif
  if !keep_options
    SnapshotPathGlobs(mode)
  endif
  if s_glob_error !=# ''
    s_error = s_glob_error
  endif
  s_preview_key = ''
  PreviewReset()
  s_local_search_root = ''
  if !cycling
    s_source_views = {}
    # Cycling keeps the original project. A new root inferred from the
    # scratch buffer can point to an entirely different working directory.
    s_preview_on = mode ==# 'list' && has_key(s_list_hooks, 'initial_preview')
      ? s_list_hooks.initial_preview : ConfigFlag('preview', true)
    s_remote_workspace = CurrentRemoteWorkspace()
    s_project_root = FindProjectRoot()
    EnsurePanel()
    SetupSyntax()
  endif
  SetupExpandKey()
  PanelRender()
  # After the render, not before it: a message echoed first is painted over by
  # the panel and the user never sees the one thing that explains why their
  # setting is not taking effect.
  CheckConfigOnce()
enddef

# With 'equalalways', closing a vertical split can flatten every custom
# width in the tab. Keep Vim's own resize commands private to this panel,
# and discard them if a user changed the layout or resized a split.
var s_panel_layouts: dict<dict<any>> = {}

def LayoutStamp(): list<any>
  return [tabpagenr(), winlayout(), &columns, &lines, &cmdheight]
enddef

def TakePanelLayout(): dict<any>
  var id = string(win_getid())
  if !has_key(s_panel_layouts, id)
    return {}
  endif
  var saved = remove(s_panel_layouts, id)
  return saved.visible ==# LayoutStamp() && saved.sizes ==# winrestcmd() ? saved : {}
enddef

def EnsurePanel()
  var width = ConfigNumber('panel_width', 50)
  # A 52-column panel otherwise suppresses the preview completely on an
  # 80-column terminal. Reserve its 30 text cells and the border/gutters.
  var local_files = FileSource() && empty(s_remote_workspace)
  var room = (s_mode ==# 'buffers' || local_files) && s_preview_on && ConfigFlag('terminal_ui', false) ? 35 : 10
  width = min([max([width, 24]), max([&columns - room, 24])])

  if s_panel_bufnr <= 0 || !bufexists(s_panel_bufnr)
    s_panel_bufnr = bufadd('SimpleFinder')
    bufload(s_panel_bufnr)
    setbufvar(s_panel_bufnr, '&buftype', 'nofile')
    setbufvar(s_panel_bufnr, '&bufhidden', 'hide')
    setbufvar(s_panel_bufnr, '&buflisted', 0)
    setbufvar(s_panel_bufnr, '&swapfile', 0)
  endif

  # The tracked window must still display the panel buffer; the user may
  # have :edit-ed another file into it.
  var layout: dict<any> = {}
  if s_panel_winid <= 0 || win_id2win(s_panel_winid) == 0
      || winbufnr(s_panel_winid) != s_panel_bufnr
    filter(s_panel_layouts, (id, _) => winbufnr(str2nr(id)) == s_panel_bufnr)
    if winnr('$') > 1
      layout = {before: LayoutStamp(), restore: winrestcmd()}
    endif
    if ConfigString('position', 'right') ==# 'left'
      execute 'topleft vertical sbuffer ' .. s_panel_bufnr
    else
      execute 'botright vertical sbuffer ' .. s_panel_bufnr
    endif
    s_panel_winid = win_getid()
  else
    win_gotoid(s_panel_winid)
    layout = TakePanelLayout()
  endif

  execute 'vertical resize ' .. width
  s_eff_width = winwidth(0)
  s_eff_height = winheight(0)
  setlocal nowrap nonumber norelativenumber signcolumn=no foldcolumn=0
  setlocal nobuflisted noswapfile buftype=nofile bufhidden=hide
  # Terminal bracketed paste bypasses Normal mappings and writes literally.
  # Keep the scratch buffer writable so the delta can be captured below; all
  # ordinary printable keys are still consumed by buffer-local mappings.
  setlocal cursorline modifiable
  setlocal winfixwidth
  if !empty(layout)
    layout.visible = LayoutStamp()
    layout.sizes = winrestcmd()
    s_panel_layouts[string(s_panel_winid)] = layout
  endif
  if empty(prop_type_get('sf_match', {bufnr: s_panel_bufnr}))
    prop_type_add('sf_match', {bufnr: s_panel_bufnr, highlight: 'SFinderMatch', combine: true})
  endif
  SetupMappings()
enddef

def PanelClose()
  CancelRelated()
  StopClicks()
  CancelTreeRefresh()
  RecordHistory()
  PreviewClose()
  PreviewCacheClear()
  s_remote_preview_epoch += 1
  s_remote_preview_path = ''
  if s_debounce_timer > 0
    timer_stop(s_debounce_timer)
    s_debounce_timer = 0
  endif
  CancelRemoteRender()
  if s_negotiate_timer > 0
    timer_stop(s_negotiate_timer)
    s_negotiate_timer = 0
  endif
  s_deferred = false
  # Cancel running request
  if s_remote_job_id > 0
    CancelRemoteJob()
    s_current_id = 0
  elseif s_current_id > 0
    Send({type: 'cancel', id: s_current_id})
    s_current_id = 0
  endif
  if s_panel_winid > 0 && win_id2win(s_panel_winid) > 0
    var src = s_source_winid
    win_gotoid(s_panel_winid)
    var layout = TakePanelLayout()
    if winnr('$') > 1
      close
    else
      enew
      setlocal nobuflisted bufhidden=wipe
    endif
    if src > 0 && win_id2win(src) > 0
      win_gotoid(src)
    endif
    if !empty(layout) && layout.before ==# LayoutStamp()
      execute layout.restore
    endif
  endif
  s_panel_winid = 0
  s_source_views = {}
  # A closed panel owns no selectable state. Resume restores the search, not a
  # hidden selection that can unexpectedly populate a later quickfix list.
  s_marked = {}
  s_marked_items = {}
  s_mark_order = []
  s_omitted = {}
  s_omit_history = []
enddef

def ItemIdentityBase(item: dict<any>): string
  # Include every field that makes a result independently actionable. The
  # display score/highlight indices are intentionally excluded so a new query
  # can reorder/re-score an otherwise identical result without losing marks.
  return string([
    get(item, 'path', ''),
    get(item, 'bufnr', -1),
    get(item, 'lnum', 0),
    get(item, 'col', 0),
    get(item, 'col_end', 0),
    get(item, 'spans', []),
    get(item, 'text', ''),
  ])
enddef

def AssignItemIdentities(items: list<dict<any>>)
  var needs_ids = false
  for item in items
    if type(get(item, '_simplefinder_mark_id', v:null)) != v:t_string
      needs_ids = true
      break
    endif
  endfor
  if !needs_ids
    return
  endif
  var occurrences: dict<number> = {}
  for item in items
    var base = ItemIdentityBase(item)
    var occurrence = get(occurrences, base, 0) + 1
    occurrences[base] = occurrence
    item._simplefinder_mark_id = base .. '#' .. string(occurrence)
  endfor
enddef

def ItemIdentity(item: dict<any>): string
  var identity = get(item, '_simplefinder_mark_id', '')
  return type(identity) == v:t_string && identity !=# '' ? identity .. s_file_target.suffix : ''
enddef

# Truncate a string to a maximum display width (handles wide/ambiguous glyphs),
# appending an ellipsis when content is cut.
def TruncDisplay(str: string, maxwidth: number): string
  if strdisplaywidth(str) <= maxwidth
    return str
  endif
  if maxwidth <= 1
    return "…"
  endif
  var budget = maxwidth - 1   # leave room for the ellipsis
  var out = ''
  for ch in split(str, '\zs')
    var w = strdisplaywidth(ch)
    if strdisplaywidth(out) + w > budget
      break
    endif
    out ..= ch
  endfor
  return out .. "…"
enddef

def PanelRender()
  # win_id2win() is tabpage-local: it returns 0 for a live panel that simply
  # lives in another tab.  Guarding on it meant results arriving while you were
  # elsewhere were stored and never drawn, so coming back showed a stale
  # `searching…` until the next keypress.  getwininfo() and setbufline() are
  # both tabpage-agnostic, so there is nothing to skip.
  var panel_info = s_panel_winid == 0 ? [] : getwininfo(s_panel_winid)
  if empty(panel_info) || s_panel_bufnr < 0
    return
  endif
  # Item identities exist only to keep multi-select marks attached to their
  # rows. Pick() already gave list rows IDs, including duplicates. Don't
  # rescan thousands of them every time a mark or the cursor changes.
  if s_mode !=# 'list' && !empty(s_mark_order)
    AssignItemIdentities(s_items)
  endif

  s_eff_width = panel_info[0].width
  s_eff_height = panel_info[0].height
  var width = s_eff_width
  var lines: list<string> = []

  var mode_names = {
    files: 'Files',
    grep: 'Grep',
    igrep: 'Interactive Grep',
    recent: 'Recent Files',
    buffers: 'Buffers',
    lines: 'Buffer Lines',
    help: 'Help Tags',
    gitfiles: 'Git Files',
    symbols: 'Symbols',
  }

  # Title line
  var title = s_mode ==# 'list' ? s_list_title : get(mode_names, s_mode, s_mode)
  var count_str = ''
  if s_loading
    # A streamed search paints partial results while the walk is still going,
    # so say how much is on screen as well as that more is coming.
    count_str = empty(s_items)
      ? 'searching…'
      : printf('%d %s · searching…', len(s_items), len(s_items) == 1 ? 'result' : 'results')
  elseif s_error !=# ''
    count_str = 'error'
  elseif s_capped && s_total > len(s_items)
    # An honest cap: how many were kept out of how many exist. The trailing +
    # marks a total the daemon stopped counting at its scan ceiling.
    count_str = printf('%d/%d%s results', len(s_items), s_total,
      s_total_exact ? '' : '+')
  elseif s_capped
    count_str = string(len(s_items)) .. '+ results'
  elseif s_total != len(s_items)
    count_str = string(len(s_items)) .. '/' .. string(s_total) .. ' results'
  else
    count_str = string(s_total) .. (s_total == 1 ? ' result' : ' results')
  endif
  if !s_loading && s_error ==# '' && s_elapsed_ms > 0
    count_str ..= ' · ' .. string(s_elapsed_ms) .. 'ms'
  endif
  if !empty(s_mark_order)
    count_str = string(len(s_mark_order)) .. ' marked · ' .. count_str
  endif
  if !empty(s_omitted)
    count_str = string(len(s_omitted)) .. ' hidden · ' .. count_str
  endif
  var title_line = ' ' .. title
  if s_mode ==# 'list' && has_key(s_list_hooks, '_result_source')
    # A long search title must not push the selection state off screen.
    if strdisplaywidth(count_str) + 7 > width
      count_str = printf('%d  *%d  -%d', len(s_items), len(s_mark_order), len(s_omitted))
    endif
    title_line = TruncDisplay(title_line, width - strdisplaywidth(count_str) - 1)
  endif
  var pad = width - strdisplaywidth(title_line) - strdisplaywidth(count_str)
  if pad < 1
    pad = 1
  endif
  title_line ..= repeat(' ', pad) .. count_str
  add(lines, title_line)

  # Input line and active search flags
  var flags = ''
  if s_mode ==# 'grep' || s_mode ==# 'igrep'
    flags ..= s_regex ? ' [.*]' : ' [txt]'
    if s_case_mode ==# 'smart'
      flags ..= ' [sC]'
    elseif s_case_mode ==# 'ignore'
      flags ..= ' [aa]'
    else
      flags ..= ' [Aa]'
    endif
  endif
  if s_hidden
    flags ..= ' [hidden]'
  endif
  if s_no_ignore
    flags ..= ' [all]'
  endif
  if RemoteTransportActive()
    flags ..= ' [' .. get(s_remote_workspace, 'kind', 'remote') .. ':'
      .. get(s_remote_workspace, 'target', '?') .. ']'
  endif
  if !empty(s_include_globs) || !empty(s_exclude_globs)
    flags ..= printf(' [glob +%d/-%d]', len(s_include_globs), len(s_exclude_globs))
  endif
  # The block glyph is the query cursor, so it is drawn where the next
  # character will be inserted rather than always at the end.
  s_query_cursor = max([0, min([s_query_cursor, strchars(s_query)])])
  add(lines, TruncDisplay(' > ' .. strcharpart(s_query, 0, s_query_cursor)
    .. "\u2581" .. strcharpart(s_query, s_query_cursor) .. flags, width))

  # Separator
  add(lines, repeat('─', width))

  # Result items
  var height = s_eff_height
  var max_items = height - 4  # title + input + sep + help
  if max_items < 1
    max_items = 1
  endif

  # Scrolling: keep the viewport stable, only shift when the cursor leaves it
  var scroll_off = s_scroll_off
  if s_cursor_idx < scroll_off
    scroll_off = s_cursor_idx
  elseif s_cursor_idx >= scroll_off + max_items
    scroll_off = s_cursor_idx - max_items + 1
  endif
  var max_off = max([0, len(s_items) - max_items])
  if scroll_off > max_off
    scroll_off = max_off
  endif
  s_scroll_off = scroll_off

  var display_count = 0
  var idx = scroll_off
  while display_count < max_items && idx < len(s_items)
    add(lines, FormatItemLine(idx, width))
    display_count += 1
    idx += 1
  endwhile

  if display_count == 0
    if s_error !=# ''
      add(lines, TruncDisplay(' ! ' .. s_error, width))
      display_count += 1
    elseif s_loading
      add(lines, '   Searching…')
      display_count += 1
    elseif (s_mode ==# 'grep' || s_mode ==# 'igrep') && s_query ==# ''
      add(lines, '   Type to search project text')
      display_count += 1
    else
      add(lines, '   No matches')
      display_count += 1
    endif
  endif

  # Pad empty lines
  while display_count < max_items
    add(lines, '')
    display_count += 1
  endwhile

  # Help line
  var help = " \u23ce open  \u21e5 mark  ^f edit  ^q qf  ^l loc  ^e preview  esc"
  if s_error !=# '' && !empty(s_items)
    help = ' ! ' .. s_error
  elseif s_notice !=# ''
    help = ' ! ' .. s_notice
  elseif s_mode ==# 'list' && has_key(s_list_hooks, '_result_source') && width < 50
    help = ' Tab ^A ^D ^R ^Q ^L'
  elseif s_mode ==# 'list' && has_key(s_list_hooks, 'hint')
    help = ' ' .. s_list_hooks.hint
  elseif s_mode ==# 'list' && has_key(s_list_hooks, 'Accept')
      && !empty(s_items) && get(s_items[s_cursor_idx], 'path', '') ==# ''
      && get(s_items[s_cursor_idx], 'bufnr', 0) <= 0
    help = " \u23ce choose  ^f edit  ^e preview  esc"
  elseif s_mode ==# 'grep' || s_mode ==# 'igrep'
    help = (exists('*simplemulti#SelectRanges') ? ' ^b select' : '')
      .. ' ^f edit  ^r regex  ^a case  ^o hidden  ^g ignores  ^q qf  ^l loc'
  elseif s_mode ==# 'buffers'
    help = " \u23ce open  \u21e5 mark  ^f edit  ^d bdelete  ^q qf  ^l loc  esc"
  endif
  if (s_mode ==# 'buffers' || s_expand_key) && ConfigFlag('terminal_ui', false) && s_notice ==# '' && s_error ==# ''
    help = s_mode ==# 'buffers' ? ' 回车打开  ^D 关闭' : ' 回车打开'
    var hints = s_expand_key ? [EXPAND_HINT] : []
    if has_key(s_preview_pick, 'origin')
      add(hints, '^R 复位')
    endif
    extend(hints, ['^E 预览', 'Tab 标记'])
    if s_source_index >= 0
      add(hints, 'Shift+←→ 切换')
    endif
    for hint in hints + ['Esc 返回']
      if strdisplaywidth(help .. '  ' .. hint) <= width
        help ..= '  ' .. hint
      endif
    endfor
  elseif s_source_index >= 0 && s_notice ==# '' && s_error ==# ''
    help = ' Shift+←/→ source ' .. help
  endif
  add(lines, TruncDisplay(help, width))

  setbufvar(s_panel_bufnr, '&modifiable', 1)
  setbufline(s_panel_bufnr, 1, lines)
  var extra_start = len(lines) + 1
  var last = getbufinfo(s_panel_bufnr)[0].linecount
  if last >= extra_start
    deletebufline(s_panel_bufnr, extra_start, last)
  endif
  # The buffer now holds exactly `lines`; keep that list as the paste-diff
  # reference instead of reading the whole buffer back.  The changedtick is
  # the O(1) "edited outside the render path" check in PanelHandleKey.
  s_panel_snapshot = copy(lines)
  s_panel_tick = getbufvar(s_panel_bufnr, 'changedtick')
  setbufvar(s_panel_bufnr, '&modified', 0)

  # Highlight matched characters on the visible rows
  try
    prop_remove({type: 'sf_match', bufnr: s_panel_bufnr, all: true})
  catch
  endtry
  var pidx = scroll_off
  var pcount = 0
  while pcount < max_items && pidx < len(s_items)
    AddItemProps(pidx)
    pcount += 1
    pidx += 1
  endwhile

  SyncCursorLine()
  PreviewUpdate()
enddef

# Move the panel cursor onto the selected result row so cursorline tracks it.
def SyncCursorLine()
  # win_execute() reaches a window in any tabpage, so this must not use the
  # tabpage-local win_id2win() either — the cursor row has to be right when
  # the user comes back to the tab, not one repaint later.
  if s_panel_winid == 0 || empty(getwininfo(s_panel_winid)) || s_panel_bufnr < 0
    return
  endif
  if empty(s_items)
    return
  endif
  var bufline = s_cursor_idx - s_scroll_off + 4
  win_execute(s_panel_winid, 'normal! ' .. bufline .. 'G')
enddef

# 3-char row prefix: cursor indicator, multi-select mark, space.
def ItemMarker(idx: number): string
  var cursor_ch = idx == s_cursor_idx ? "\u25b8" : ' '
  var identity = idx >= 0 && idx < len(s_items) ? ItemIdentity(s_items[idx]) : ''
  var mark_ch = identity !=# '' && has_key(s_marked, identity) ? '*' : ' '
  return cursor_ch .. mark_ch .. ' '
enddef

# On narrow panels retain the basename, explicit address and buffer flags.
# Only the displayed path is shortened. Match indices still refer to the
# full path, so report the hidden character count to AddItemProps.
def FileRow(marker: string, idx: number, width: number, clip: dict<number>): string
  var item = s_items[idx]
  var path = get(item, 'path', '')
  # An explicit return from the enlarged popup also needs a visible
  # destination when the terminal cannot fit the side preview.
  var picked = idx == s_cursor_idx && has_key(s_preview_pick, 'origin')
  var tail = picked ? printf(' 选中 %d:%d', s_preview_pick.lnum, s_preview_pick.col) : s_file_target.suffix
  if s_mode ==# 'buffers'
    tail ..= get(item, 'modified', 0) ? ' [+]' : ''
    tail ..= get(item, 'remote', false) ? ' [remote]' : ''
    var view = picked ? {} : BufferView(item)
    if !empty(view)
      var at = printf(' %d:%d', view.lnum, view.col)
      if strdisplaywidth(marker .. '…' .. at .. tail) + 8 <= width
        tail = at .. tail
      endif
    endif
  endif
  return FitFileRow(marker, path, tail, width, clip)
enddef

def FitFileRow(marker: string, path: string, tail: string, width: number, clip: dict<number>): string
  var line = marker .. path .. tail
  if strdisplaywidth(line) <= width
    return line
  endif
  var room = width - strdisplaywidth(marker .. '…' .. tail)
  if room < 1 || stridx(path, "\t") >= 0 || (empty(s_file_target.suffix) && !ConfigFlag('terminal_ui', false))
    return TruncDisplay(line, width)
  endif
  var count = strchars(path, true)
  var visible = 0
  for glyph in reverse(split(strcharpart(path, max([0, count - room]), room, true), '\zs'))
    room -= strwidth(glyph)
    if room < 0
      break
    endif
    visible += 1
  endfor
  clip.hidden = count - visible
  return marker .. '…' .. strcharpart(path, clip.hidden, visible, true) .. tail
enddef

def FormatItemLine(idx: number, width: number, clip: dict<number> = {}): string
  var item = s_items[idx]
  var marker = ItemMarker(idx)
  var line = ''

  if FileSource()
    return FileRow(marker, idx, width, clip)
  elseif s_mode ==# 'grep' || s_mode ==# 'igrep' || s_mode ==# 'symbols'
    var path = get(item, 'path', '')
    var lnum = get(item, 'lnum', 0)
    var text = get(item, 'text', '')
    line = marker .. path .. ':' .. string(lnum) .. ': ' .. text
  elseif s_mode ==# 'lines'
    line = marker .. string(get(item, 'lnum', 0)) .. ': ' .. get(item, 'text', '')
  elseif s_mode ==# 'help'
    line = marker .. get(item, 'path', '')
  elseif s_mode ==# 'list'
    # A picker source renders itself: the row is whatever the source put in
    # `display`, which is also the field the fuzzy filter matches, so the
    # highlight offsets below line up with no per-source arithmetic.
    line = marker .. get(item, 'display', '')
  endif

  return TruncDisplay(line, width)
enddef

# Older daemons only report the first match. That is enough to navigate and
# highlight, but not enough to promise an entire line for a batch edit.
def DisplaySpans(item: dict<any>): list<any>
  var spans = index(['grep', 'igrep', 'symbols'], s_mode) >= 0
        || has_key(item, '_simplefinder_live_bytes') ? get(item, 'spans', []) : []
  if type(spans) == v:t_list && !empty(spans)
    return spans
  endif
  return [[get(item, 'col', 0), get(item, 'col_end', 0)]]
enddef

# Add match-highlight text properties for one visible item row.
def AddItemProps(idx: number)
  if idx < s_scroll_off || s_panel_bufnr < 0
    return
  endif
  var bufline = idx - s_scroll_off + 4
  var clip: dict<number> = {}
  var line = FormatItemLine(idx, s_eff_width, clip)
  var item = s_items[idx]
  try
    if s_mode ==# 'grep' || s_mode ==# 'igrep' || s_mode ==# 'symbols'
      var col = get(item, 'col', 0)
      var col_end = get(item, 'col_end', 0)
      if col <= 0 || col_end <= col
        return
      endif
      var prefix = ItemMarker(idx) .. get(item, 'path', '') .. ':'
        .. string(get(item, 'lnum', 0)) .. ': '
      var maxb = strlen(line) - (line =~# '…$' ? strlen('…') : 0)
      for span in DisplaySpans(item)
        var start = strlen(prefix) + span[0] - 1
        if start >= maxb
          break
        endif
        var length = min([span[1] - span[0], maxb - start])
        prop_add(bufline, start + 1, {type: 'sf_match', bufnr: s_panel_bufnr, length: length})
      endfor
    else
      var truncated = line =~# "\u2026$"
      # byteidx() below counts a base and its composing marks together.
      var last_ci = strchars(line, true) - 1
      # Char offset of the matched field within the rendered row.
      var prefix_chars = 3
      if s_mode ==# 'lines'
        prefix_chars = 3 + strchars(string(get(item, 'lnum', 0)) .. ': ')
      elseif has_key(clip, 'hidden')
        prefix_chars += 1 - clip.hidden
      endif
      for i in get(item, 'indices', [])
        if i < get(clip, 'hidden', 0)
          continue
        endif
        var ci = prefix_chars + i
        if truncated && ci >= last_ci
          break
        endif
        var b0 = byteidx(line, ci)
        if b0 < 0
          break
        endif
        var b1 = byteidx(line, ci + 1)
        if b1 < 0
          b1 = strlen(line)
        endif
        prop_add(bufline, b0 + 1, {type: 'sf_match', bufnr: s_panel_bufnr, length: b1 - b0})
      endfor
    endif
  catch
  endtry
enddef

def PanelMoveCursor(old_idx: number, new_idx: number, redraw_footer: bool)
  if s_panel_winid == 0 || win_id2win(s_panel_winid) == 0
    return
  endif
  # A preview scrolled with <PageDown> is scrolled relative to the match being
  # looked at, so selecting another result starts it over.
  PreviewReset()

  var height = s_eff_height
  var max_items = height - 4
  if max_items < 1
    max_items = 1
  endif

  # Check if scrolling is needed (viewport shifts only when cursor leaves it)
  var new_scroll_off = s_scroll_off
  if new_idx < new_scroll_off
    new_scroll_off = new_idx
  elseif new_idx >= new_scroll_off + max_items
    new_scroll_off = new_idx - max_items + 1
  endif

  if new_scroll_off != s_scroll_off || redraw_footer
    # Clear any transient notice when the user picks a different row.
    PanelRender()
    return
  endif

  var width = s_eff_width
  # Buffer line = display_position + 4 (title + input + sep + 1-indexed)
  var old_bufline = old_idx - s_scroll_off + 4
  var new_bufline = new_idx - s_scroll_off + 4

  setbufvar(s_panel_bufnr, '&modifiable', 1)
  if old_idx >= 0 && old_idx < len(s_items)
    var old_line = FormatItemLine(old_idx, width)
    setbufline(s_panel_bufnr, old_bufline, old_line)
    # Keep the paste-diff reference in sync one row at a time rather than
    # reading the whole buffer back.
    if old_bufline - 1 < len(s_panel_snapshot)
      s_panel_snapshot[old_bufline - 1] = old_line
    endif
  endif
  if new_idx >= 0 && new_idx < len(s_items)
    var new_line = FormatItemLine(new_idx, width)
    setbufline(s_panel_bufnr, new_bufline, new_line)
    if new_bufline - 1 < len(s_panel_snapshot)
      s_panel_snapshot[new_bufline - 1] = new_line
    endif
  endif
  s_panel_tick = getbufvar(s_panel_bufnr, 'changedtick')
  setbufvar(s_panel_bufnr, '&modified', 0)
  if old_idx >= 0 && old_idx < len(s_items)
    AddItemProps(old_idx)
  endif
  if new_idx >= 0 && new_idx < len(s_items)
    AddItemProps(new_idx)
  endif
  SyncCursorLine()
  PreviewUpdate()
enddef

# Return the text added by a pure insertion, or an empty string for any other
# kind of edit.  The comparison is character-based so a pasted CJK identifier
# can never be split in the middle of its UTF-8 bytes.
def InsertedText(before: string, after: string): string
  var old_chars = split(before, '\zs')
  var new_chars = split(after, '\zs')
  var added = len(new_chars) - len(old_chars)
  if added <= 0
    return ''
  endif

  var prefix = 0
  while prefix < len(old_chars) && old_chars[prefix] ==# new_chars[prefix]
    prefix += 1
  endwhile
  if old_chars[prefix :] !=# new_chars[prefix + added :]
    return ''
  endif
  return join(new_chars[prefix : prefix + added - 1], '')
enddef

# Capture text inserted directly by Vim's bracketed-paste/middle-mouse path.
# The paste may have landed on any result row because cursorline follows the
# selected item; only the inserted delta matters, not that temporary location.
export def OnPanelTextChanged()
  if s_panel_bufnr <= 0 || bufnr() != s_panel_bufnr
    return
  endif
  var current = getbufline(s_panel_bufnr, 1, '$')
  if current ==# s_panel_snapshot
    return
  endif

  var pasted = InsertedText(join(s_panel_snapshot, "\n"), join(current, "\n"))
  # A query is one line.  Match register paste: discard linewise trailing
  # newlines and join internal line breaks with a single space.
  pasted = substitute(pasted, '[\r\n]\+$', '', '')
  pasted = substitute(pasted, '[\r\n]\+', ' ', 'g')
  if pasted ==# ''
    PanelRender()
    return
  endif
  ReplaceQueryRange(s_query_cursor, s_query_cursor, pasted)
enddef

def SetupSyntax()
  if s_panel_winid == 0 || win_id2win(s_panel_winid) == 0
    return
  endif
  win_execute(s_panel_winid, 'syntax clear')
  win_execute(s_panel_winid, 'syntax match SFinderTitle /^ .\+ \(Files\|Grep\|Interactive Grep\|Recent Files\|Buffers\)/')
  win_execute(s_panel_winid, 'syntax match SFinderStatus /\d\+ results$/')
  win_execute(s_panel_winid, 'syntax match SFinderPrompt /^ > /')
  win_execute(s_panel_winid, 'syntax match SFinderError /^ ! .*/')
  win_execute(s_panel_winid, 'syntax match SFinderFlag /\[[^]]\+\]/')
  win_execute(s_panel_winid, 'syntax match SFinderSep /^─\+$/')
  win_execute(s_panel_winid, 'syntax match SFinderLnum /:\d\+:/')
  win_execute(s_panel_winid, 'syntax match SFinderStatus /^ \(⏎ open\|\^r regex\).*$/')
  win_execute(s_panel_winid, 'syntax match SFinderMarked /\%2v\*/')
enddef

# ─────────────────── Preview popup ───────────────────

var s_preview_scroll: number = 0   # extra lines scrolled past the match line
var s_preview_bounds = [0, 0]      # valid offsets for this slice, including zero
# The displayed slice and the optional destination are local to this result.
# Neither is written into the query, marks, history or quickfix exports.
var s_preview_slice: dict<any> = {}
var s_preview_pick: dict<any> = {}
var s_preview_frame = 0           # popup_settext may leave changedtick unchanged
var s_preview_syntax: string = ''  # what the popup window is currently set to
var s_preview_key: string = ''     # what the popup currently shows; '' = nothing drawn

# Cached whole-file reads, newest first: {key: '<path>:<ftime>:<size>', lines}.
#
# The preview used to call readfile(path, '', start + height - 1) on every
# cursor move, which reads the file from byte 0 down to the line it wants: a
# result 30,000 lines into a file re-parsed 30,000 lines per <C-j>, and moving
# between two results in the same file paid for it twice.  Reading the file
# once and slicing it is the same work for a single visit and free thereafter;
# the size guard below bounds what that can cost.
var s_preview_cache: list<dict<any>> = []

def PreviewCacheClear()
  s_preview_cache = []
  s_remote_preview_cache = []
enddef

# filereadable() also accepts FIFOs and devices. A zero size says nothing
# about whether readfile() will wait forever or consume an unbounded stream.
# Follow symlinks for ordinary files, but never read special files for preview.
def PreviewDiskFile(path: string): bool
  try
    return path !=# '' && getftype(resolve(path)) ==# 'file' && filereadable(path)
  catch
    # A cyclic symlink or other failed resolution is not a previewable file.
    return false
  endtry
enddef

def CachedFileLines(path: string): list<string>
  if !PreviewDiskFile(path)
    return []
  endif
  var key = printf('%s:%d:%d', path, getftime(path), getfsize(path))
  var hit = indexof(s_preview_cache, (_, e) => e.key ==# key)
  if hit >= 0
    if hit > 0
      # Most recently used first, so the eviction below drops the coldest.
      insert(s_preview_cache, remove(s_preview_cache, hit), 0)
    endif
    return s_preview_cache[0].lines
  endif
  var lines: list<string> = []
  try
    lines = readfile(path)
  catch
    return []
  endtry
  insert(s_preview_cache, {key: key, lines: lines}, 0)
  var mx = max([1, ConfigNumber('preview_cache', 4)])
  if len(s_preview_cache) > mx
    s_preview_cache = s_preview_cache[: mx - 1]
  endif
  return lines
enddef

# The loaded buffer showing `path`, if there is one.
#
# bufnr() takes a *pattern*, so a path holding regex punctuation would match
# the wrong buffer or none at all; comparing full names is both cheaper to
# reason about and correct.
def LoadedBufferFor(path: string): number
  if path ==# ''
    return 0
  endif
  if path =~# '^remote://'
    for info in getbufinfo({bufloaded: 1})
      if info.name ==# path
        return info.bufnr
      endif
    endfor
    return 0
  endif
  var full = fnamemodify(path, ':p')
  for info in getbufinfo({bufloaded: 1})
    if info.name !=# '' && fnamemodify(info.name, ':p') ==# full
      return info.bufnr
    endif
  endfor
  return 0
enddef

# remote:// names contain no host. After a reconnect (or a rename while
# hidden) the buffer under that name may belong to a different file.
# A provider without identity metadata keeps its existing behavior.
def RemoteBufferConflict(buf: number, path: string): bool
  if buf <= 0 || empty(s_remote_workspace) || path !~# '^remote://'
      || index(['files', 'gitfiles', 'grep', 'igrep', 'symbols'], s_mode) < 0
    return false
  endif
  for key in ['vimrc_remote_read', 'vimrc_remote_deferred', 'vimrc_remote']
    var info = getbufvar(buf, key, {})
    if type(info) == v:t_dict && has_key(info, 'generation')
      return (has_key(s_remote_workspace, 'id')
          && !SameRemoteId(s_remote_workspace, {id: info.generation}))
        || (has_key(info, 'path') && 'remote://' .. info.path !=# path)
    endif
  endfor
  return false
enddef

def RemotePreviewKey(path: string): string
  return json_encode([
    get(s_remote_workspace, 'kind', ''),
    get(s_remote_workspace, 'target', ''),
    get(s_remote_workspace, 'root', ''),
    path,
  ])
enddef

def CacheRemotePreview(key: string, lines: list<string>)
  insert(s_remote_preview_cache, {key: key, lines: lines}, 0)
  var maximum = max([1, ConfigNumber('preview_cache', 4)])
  if len(s_remote_preview_cache) > maximum
    s_remote_preview_cache = s_remote_preview_cache[: maximum - 1]
  endif
enddef

# The bounded fetch for a remote preview body, or an empty string when there
# is none to make.
#
# A preview never shows more than g:simplefinder_preview_max_bytes, and for a
# local file getfsize() settles that before anything is read.  A remote file
# has no size to measure, so the whole body used to cross the transport and
# then be thrown away by the same limit.  A 150MB CSV sitting in the workspace
# therefore timed out instead of previewing, and kept the agent busy encoding
# it while every preview behind it queued.
#
# Asking for one byte past the limit answers both questions in a transfer the
# limit bounds -- whether the file fits, and what it says -- and leaves the
# too-large branch below deciding exactly what it decided before.
def RemotePreviewCommand(path: string, max_bytes: number): string
  if max_bytes <= 0 || exists('*g:SimpleRemoteExecute') != 1
    return ''
  endif
  return 'head -c ' .. (max_bytes + 1) .. ' '
    .. shellescape(substitute(path, '^remote://', '', ''))
enddef

def RemotePreview(path: string): dict<any>
  var key = RemotePreviewKey(path)
  var hit = indexof(s_remote_preview_cache, (_, entry) => entry.key ==# key)
  if hit >= 0
    if hit > 0
      insert(s_remote_preview_cache, remove(s_remote_preview_cache, hit), 0)
    endif
    return {ready: true, lines: s_remote_preview_cache[0].lines}
  endif
  if s_remote_preview_path ==# key
    return {ready: false, lines: ['── loading remote preview… ──']}
  endif
  s_remote_preview_epoch += 1
  var epoch = s_remote_preview_epoch
  s_remote_preview_path = key
  var maximum = ConfigNumber('preview_max_bytes', 2097152)
  var bounded = RemotePreviewCommand(path, maximum)
  if empty(bounded) && exists('*g:SimpleRemoteReadFile') != 1
    s_remote_preview_path = ''
    CacheRemotePreview(key, ['── SimpleRemote preview API unavailable ──'])
    return {ready: true, lines: s_remote_preview_cache[0].lines}
  endif
  var Reader = empty(bounded)
    ? function('g:SimpleRemoteReadFile')
    : function('g:SimpleRemoteExecute')
  call(Reader, [empty(bounded) ? path : bounded, (ok, body) => {
    if epoch != s_remote_preview_epoch || key !=# s_remote_preview_path
      return
    endif
    s_remote_preview_path = ''
    var lines: list<string> = []
    if !ok
      lines = ['── remote preview failed: ' .. body .. ' ──']
    elseif maximum > 0 && strlen(body) > maximum
      lines = ['── file too large to preview ──']
    else
      lines = split(body, "\n", 1)
      if body =~# "\n$" && len(lines) > 1 && lines[-1] ==# ''
        remove(lines, -1)
      endif
      if empty(lines)
        lines = ['']
      endif
    endif
    CacheRemotePreview(key, lines)
    # The loading text is already up with this exact preview key, so the
    # no-op guard in PreviewUpdate() would keep it on screen forever; force
    # the repaint that swaps in the fetched body.
    s_preview_key = ''
    PreviewUpdate()
  }])
  return {ready: false, lines: ['── loading remote preview… ──']}
enddef

# Extension -> filetype for files that are not open in a buffer.  Vim's own
# filetype detection needs a buffer to run against, and creating one per
# preview would fire autocommands for a file the user only pointed at.
var s_preview_filetypes: dict<string> = {
  rs: 'rust', py: 'python', js: 'javascript', jsx: 'javascriptreact',
  ts: 'typescript', tsx: 'typescriptreact', go: 'go', c: 'c', h: 'c',
  cc: 'cpp', cpp: 'cpp', cxx: 'cpp', hpp: 'cpp', hh: 'cpp', java: 'java',
  rb: 'ruby', lua: 'lua', vim: 'vim', sh: 'sh', bash: 'bash', zsh: 'zsh',
  hs: 'haskell', jl: 'julia', php: 'php', cs: 'cs', kt: 'kotlin',
  swift: 'swift', scala: 'scala', pl: 'perl', r: 'r', sql: 'sql',
  md: 'markdown', markdown: 'markdown', rst: 'rst', tex: 'tex',
  json: 'json', yaml: 'yaml', yml: 'yaml', toml: 'toml', ini: 'dosini',
  conf: 'conf', xml: 'xml', html: 'html', css: 'css', scss: 'scss',
  txt: '', log: '',
}

def PreviewFiletype(path: string, buf: number): string
  if !ConfigFlag('preview_syntax', true)
    return ''
  endif
  if buf > 0 && bufloaded(buf)
    return getbufvar(buf, '&filetype')
  endif
  var inspect_path = substitute(path, '^remote://', '', '')
  var name = fnamemodify(inspect_path, ':t')
  if name ==# 'Makefile' || name ==# 'makefile'
    return 'make'
  endif
  return get(s_preview_filetypes, tolower(fnamemodify(inspect_path, ':e')), '')
enddef

def PreviewReset()
  s_preview_scroll = 0
  s_preview_pick = {}
enddef

# Returning from F4 also adds the address to the selected result. Clear
# that row even if the terminal is too narrow for the preview itself.
def RestorePreview()
  var returned = has_key(s_preview_pick, 'origin')
  PreviewReset()
  if returned
    PanelRender()
  else
    PreviewUpdate()
  endif
enddef

def PreviewClose(keep_returned: bool = false)
  s_preview_slice = {}
  if !keep_returned || !has_key(s_preview_pick, 'origin')
    s_preview_pick = {}
  endif
  if s_preview_winid > 0
    try
      popup_close(s_preview_winid)
    catch
    endtry
    s_preview_winid = 0
    s_preview_syntax = ''
    s_preview_key = ''
  endif
enddef

# Scroll the preview without moving the selection.  The offset is in lines and
# is reset whenever the selected result changes, so scrolling is always
# relative to the match you are looking at.
def PreviewScroll(delta: number)
  if !s_preview_on || s_preview_winid <= 0
    return
  endif
  # Don't accumulate overscroll (or repaint) at a boundary. One wheel
  # report in the opposite direction should move the preview immediately.
  s_preview_scroll = max([s_preview_bounds[0], min([s_preview_bounds[1], s_preview_scroll + delta])])
  PreviewUpdate()
enddef

# Offset zero is always the initial, fully visible slice, even when the
# target is on the last line. Wheel input reverses immediately at each end.
def PreviewFirst(target: number, total: number, height: number): number
  var bottom = max([1, total - height + 1])
  var origin = min([bottom, max([1, target - height / 2])])
  s_preview_bounds = [1 - origin, bottom - origin]
  var first = max([1, min([bottom, origin + s_preview_scroll])])
  s_preview_scroll = first - origin
  return first
enddef

def PreviewTitle(label: string, address: string, width: number, first: number,
    last: number, total: number): string
  # Keep the filename and byte address readable in a narrow split. Point
  # back toward the starting slice even if the target is still on screen.
  var budget = width - 2 - strdisplaywidth(address) - min([8, strdisplaywidth(label)])
  var extent = printf('%d–%d/%d', first, last, total)
  var compact = printf('%d/%d', first, total)
  var choices: list<string> = []
  var mouse = exists('#SimpleFinderMouse#KeyInputPre')
  var reset = mouse ? '点击复位' : '^R 复位'
  if s_preview_scroll != 0
    var arrow = s_preview_scroll < 0 ? '↓' : '↑'
    if mouse || FileSource()
      add(choices, '  ' .. arrow .. ' ' .. reset .. '  ' .. extent)
      add(choices, '  ' .. arrow .. (mouse ? ' 复位  ' : ' ^R  ') .. extent)
    endif
    add(choices, '  ' .. arrow .. ' ' .. extent)
    add(choices, ' ' .. arrow .. extent)
    add(choices, ' ' .. arrow .. compact)
  elseif !empty(s_preview_pick)
    add(choices, '  ' .. reset .. '  ' .. extent)
    add(choices, mouse ? '  复位' : '  ^R 复位')
  elseif !empty(s_preview_slice) && mouse
    add(choices, '  单击选字  ' .. extent)
  endif
  var extra = ''
  for hint in choices + ['  ' .. extent, '  ' .. compact]
    if strdisplaywidth(hint) <= budget
      extra = hint
      break
    endif
  endfor
  return ' ' .. FitFileRow('', label, address .. extra, width - 2, {}) .. ' '
enddef

# A popup buffer starts with Vim's default eight-cell tabs, independent
# of the Finder panel's 'tabstop'. Measure before creating the popup.
def PreviewCells(text: string): number
  if stridx(text, "\t") < 0
    return strdisplaywidth(text)
  endif
  var cells = 0
  for [i, part] in items(split(text, "\t", true))
    if i > 0
      cells += 8 - cells % 8
    endif
    cells += strdisplaywidth(part)
  endfor
  return cells
enddef

# A nowrap popup always starts at column one. If the target is off screen,
# show context just on that row and remap the highlight into the excerpt.
# The title, source text, cursor and exported positions stay unchanged.
def FocusBufferRow(lines: list<string>, row: number, col: number, width: number): number
  var text = lines[row]
  if text ==# '' || col <= 1
    return col
  endif
  var index = charidx(text, min([col, strlen(text)]) - 1)
  if index < width && PreviewCells(strcharpart(text, 0, index + 1, true)) <= width
    return col
  endif
  var first = byteidx(text, max([0, index - width / 2]))
  var at = byteidx(text, index)
  var before = strpart(text, first, at - first)
  var glyph = matchstr(text, '.', at)
  while !empty(before) && PreviewCells('…' .. before .. glyph) > width
    before = strcharpart(before, 1, strlen(before), true)
  endwhile
  lines[row] = '…' .. before .. strpart(text, at)
  return strlen('…' .. before) + 1
enddef

def FocusPreview(lines: list<string>, line: number, focus: dict<any>, width: number): number
  var text = lines[line - 1]
  if empty(text)
    return 1
  endif
  # A typed address may fall inside a multibyte character or past EOL.
  var col = byteidx(text, charidx(text, min([focus.col, strlen(text)]) - 1)) + 1
  # Keep a clipped excerpt stable while picking another character in it,
  # so a second press still hits that character. Recenter on resize.
  var anchor = get(focus, 'width', 0) == width ? focus.anchor : col
  var offset = anchor - FocusBufferRow(lines, line - 1, anchor, width)
  if !empty(s_preview_slice) && lines[line - 1] !=# text
    s_preview_slice.clipped = line
    s_preview_slice.offset = offset
    s_preview_slice.anchor = anchor
  endif
  return col - offset
enddef

# Paint only the visible local snapshot. Read neither a second copy of
# the file nor the ellipsis on the clipped focus row as source text.
def PreviewSwatches(): bool
  var slice = s_preview_slice
  if empty(slice) || !g:VimrcTerminalPath(slice.path)
    return false
  endif
  try
    var resolved = resolve(slice.path)
    if resolved !=# slice.path && !g:VimrcTerminalPath(resolved)
      return false
    endif
  catch
    return false  # A symlink may have become cyclic since the panel opened.
  endtry
  var rows = mapnew(slice.rows, (i, text) => ({source: text,
    offset: i + 1 == slice.clipped ? slice.offset : 0}))
  return g:JVidePreviewSwatches(s_preview_winid, rows, 'finder', slice.buf)
enddef

def PreviewUpdate()
  var panel_info = s_panel_winid == 0 ? [] : getwininfo(s_panel_winid)
  if !s_preview_on || empty(panel_info)
    PreviewClose(!s_preview_on)
    return
  endif
  # PanelRender() is tabpage-agnostic and repaints a panel wherever it lives,
  # but a popup is not: it is created in the current tabpage, and its geometry
  # below comes from the panel window.  From another tab win_id2win() answers
  # 0 and win_screenpos(0) means "the current window", so drawing anyway put a
  # preview over whatever the user was editing in a tab with no panel in it.
  # The preview is redrawn when the user comes back to the panel.
  if panel_info[0].tabnr != tabpagenr()
    PreviewClose()
    return
  endif
  if empty(s_items) || s_cursor_idx >= len(s_items)
    PreviewClose()
    return
  endif
  var item = Located(s_items[s_cursor_idx])
  if (IsLocalList() && !s_list_hooks.Validate(item)) || (s_mode ==# 'buffers' && !BufferRowCurrent(item))
    PreviewClose()
    return
  endif
  # Keep inferred addresses out of marks, exports and AcceptItem. In
  # particular, supplying lnum there would bypass split reuse on <CR>.
  var view = s_mode ==# 'buffers' ? BufferView(item) : {}
  if !empty(view)
    item = extendnew(item, view)
  endif
  var supplied = s_mode ==# 'list' && type(get(item, 'preview_lines', 0)) == v:t_list
    && !empty(item.preview_lines)
  # No expand() here: it is a wildcard, environment-variable and %/#-special
  # expander pointed at a file name, and a name is not an expression.
  # fnamemodify(':p') resolves '~' and relative paths, which is all that is
  # wanted.
  var raw_path = ResolvePath(item)
  var remote_path = raw_path =~# '^remote://'
  var path = raw_path ==# '' || remote_path ? raw_path : fnamemodify(raw_path, ':p')
  var buf = get(item, 'bufnr', 0)
  if !supplied && (buf <= 0 || !bufloaded(buf))
    buf = LoadedBufferFor(path)
  endif
  if !supplied && remote_path && RemoteBufferConflict(buf, path)
    # Preview the active target through its transport, never another
    # connection's hidden buffer. Opening still requires resolving the clash.
    buf = 0
  endif
  if !supplied && buf <= 0 && !remote_path && !PreviewDiskFile(path)
    PreviewClose()
    return
  endif

  # Fill the space beside the panel; skip when too narrow to be useful
  var pcol = panel_info[0].wincol
  var width = 0
  var col = 2
  if ConfigString('position', 'right') !=# 'left'
    width = pcol - 4
    col = 2
  else
    col = pcol + s_eff_width + 3
    width = &columns - col - 1
  endif
  var wanted = ConfigNumber('preview_width', 0)
  if wanted > 0
    width = min([width, max([30, wanted])])
  endif
  if width < 30
    PreviewClose(true)
    return
  endif
  var height = max([5, s_eff_height - 2])

  if !empty(s_preview_pick) && s_preview_pick.path !=# path
    PreviewReset()
  endif
  var lnum = get(item, 'lnum', 0)
  # Color feedback is independent of the optional click mappings.
  var colors = exists('*g:JVidePreviewSwatches') && exists('*g:JVidePreviewColorsEnabled')
    && exists('*g:VimrcTerminalPath') && CanExpand() && g:JVidePreviewColorsEnabled(buf)
  # Repainting an identical popup is the common case while typing (the cursor
  # stays pinned on the first result): same target, same line, same geometry,
  # same scroll.  Skip the stats, the slice and the popup calls in that case.
  var preview_key = join([path, lnum, get(s_preview_pick, 'lnum', 0), get(s_preview_pick, 'col', 0),
    s_file_target.suffix, string(DisplaySpans(item)), supplied ? ItemIdentity(item) : '',
    buf, buf > 0 ? getbufvar(buf, 'changedtick', 0) : 0, width, height, len(s_items),
    colors ? get(g:, 'jvide_color_0x_order', 'argb') : '', ''], "\n")
  if preview_key .. s_preview_scroll ==# s_preview_key && s_preview_winid > 0
      && !empty(popup_getpos(s_preview_winid))
    return
  endif
  s_preview_bounds = [0, 0]
  s_preview_slice = {}
  var lines: list<string> = []
  var hl_line = 0
  var syntax = ''
  var first = 1
  var total = 0
  # An unsaved buffer is read from memory, so its size on disk says nothing
  # about the cost of previewing it.
  var fsize = supplied || (buf > 0 && bufloaded(buf)) ? 0
    : remote_path ? 0 : getfsize(path)
  var max_bytes = ConfigNumber('preview_max_bytes', 2097152)
  if supplied
    # Literal snapshots are useful for diffs, deleted lines and command help.
    # Only the visible slice is materialised. Never execute provider text.
    total = len(item.preview_lines)
    first = PreviewFirst(0, total, height)
    lines = mapnew(item.preview_lines[first - 1 : first + height - 2], (_, text) => AsString(text))
    syntax = AsString(get(item, 'preview_syntax', '')) ==# 'diff' ? 'diff' : ''
  elseif remote_path && buf <= 0
    var preview = RemotePreview(path)
    lines = preview.lines
    if get(preview, 'ready', false)
      total = len(lines)
      first = PreviewFirst(min([lnum, total]), total, height)
      lines = lines[first - 1 : first + height - 2]
      syntax = PreviewFiletype(path, 0)
    endif
  elseif fsize < 0 || (max_bytes > 0 && fsize > max_bytes)
    lines = ['── file too large to preview ──']
    s_preview_scroll = 0
  else
    # Keep a reference to exactly the disk snapshot we displayed. For
    # loaded files use the live changedtick, including unsaved edits.
    # Keep the full preview's exact UTF-8 byte positions after CTRL-L.
    var returned = has_key(s_preview_pick, 'origin')
    var disk = buf > 0 ? [] : returned ? s_preview_pick.disk : CachedFileLines(path)
    total = buf > 0 ? getbufinfo(buf)[0].linecount : len(disk)
    first = PreviewFirst(min([get(s_preview_pick, 'origin', lnum), total]), total, height)
    lines = buf > 0 ? getbufline(buf, first, first + height - 1)
      : disk[first - 1 : first + height - 2]
    if empty(lines)
      lines = ['── empty file ──']
    else
      syntax = PreviewFiletype(path, buf)
      if FileSource() && !remote_path && !empty(path) && empty(s_remote_workspace)
          && ConfigFlag('terminal_ui', false) && (colors || exists('#SimpleFinderMouse#KeyInputPre'))
          && LocalSourceOwner() && EditorSplit(s_source_winid)
          && (buf > 0 ? LocalTextBuffer(buf) && BufferPath(buf) ==# path
            : fsize <= 2097152 && stridx(disk[0], 'VimCrypt~') != 0)
        s_preview_slice = {path: path, buf: buf, disk: disk, size: fsize,
          tick: buf > 0 ? getbufvar(buf, 'changedtick') : 0,
          first: first, width: width, rows: copy(lines), clipped: 0, offset: 0}
      endif
    endif
  endif
  var target = get(s_preview_pick, 'lnum', min([lnum, total]))
  if !supplied && target >= first && target <= total && target < first + len(lines)
    hl_line = target - first + 1
  endif
  # Resizing the panel can clamp the requested offset to a new boundary.
  s_preview_key = preview_key .. s_preview_scroll
  s_preview_frame += 1

  var label = supplied ? AsString(get(item, 'preview_title', '')) : ''
  if label ==# ''
    label = get(item, 'path', '')
    if label ==# '' && buf > 0
      label = bufname(buf)
    endif
  endif
  var address = s_file_target.suffix
  var focus = empty(s_preview_pick) ? view : s_preview_pick
  if !empty(focus)
    address = (empty(s_preview_pick) ? ' ' : ' 选中 ') .. printf('%d:%d', focus.lnum, focus.col)
      .. (get(item, 'modified', false) ? ' [+]' : '')
  elseif !empty(s_preview_slice) && s_file_target.lnum > 0
    focus = s_file_target
  endif
  if !empty(focus) && hl_line > 0
    item = extendnew(item, {col: FocusPreview(lines, hl_line, focus, width)})
  endif
  var title = ''
  if (total > height || !empty(s_preview_pick)) && ConfigFlag('terminal_ui', false)
    title = PreviewTitle(label, address, width, first, first + len(lines) - 1, total)
  elseif !empty(view)
    title = ' ' .. FitFileRow('', label, address, width - 4, {}) .. ' '
  else
    title = ' ' .. TruncDisplay(label, max([1, width - 4 - strlen(address)])) .. address .. ' '
  endif
  # Track the actual trailing button, never matching text in a filename.
  s_expand_start = -1
  if s_expand_key && !empty(s_preview_slice) && strwidth(title .. '  ' .. EXPAND_HINT .. ' ') <= width
    s_expand_start = strwidth(title) + 1
    title ..= ' ' .. EXPAND_HINT .. ' '
  endif
  if s_preview_winid <= 0 || empty(popup_getpos(s_preview_winid))
    s_preview_winid = popup_create(lines, {
      line: 2,
      col: col,
      minwidth: width,
      maxwidth: width,
      minheight: height,
      maxheight: height,
      border: [1, 1, 1, 1],
      borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
      borderhighlight: ['SFinderBorder'],
      title: title,
      wrap: false,
      zindex: 60,
    })
  else
    popup_settext(s_preview_winid, lines)
    popup_setoptions(s_preview_winid, {
      line: 2,
      col: col,
      minwidth: width,
      maxwidth: width,
      minheight: height,
      maxheight: height,
      title: title,
    })
  endif
  setwinvar(s_preview_winid, 'simplefinder_preview_owner', s_panel_winid)
  # Syntax is per window and survives popup_settext, so it is only worth
  # setting when it actually changes — highlighting a 40-line popup is cheap,
  # re-sourcing a syntax file on every <C-j> is not.
  if syntax !=# s_preview_syntax
    s_preview_syntax = syntax
    try
      win_execute(s_preview_winid, 'setlocal syntax=' .. (syntax ==# '' ? 'OFF' : syntax))
    catch
    endtry
  endif
  win_execute(s_preview_winid, 'call clearmatches()')
  var painted = colors && PreviewSwatches()
  if hl_line > 0
    var dest = winbufnr(s_preview_winid)
    var chips = painted ? prop_list(hl_line, {bufnr: dest}) : []
    if !empty(chips)
      # A whole-line match would cover the swatch background. Draw the
      # line below its swatches, keeping the picked character above both.
      if empty(prop_type_get('sf_preview_line', {bufnr: dest}))
        prop_type_add('sf_preview_line', {bufnr: dest, highlight: 'SFinderPreviewLine', combine: true})
      endif
      prop_add(hl_line, 1, {bufnr: dest, type: 'sf_preview_line', length: strlen(lines[hl_line - 1])})
    else
      matchaddpos('SFinderPreviewLine', [hl_line], 10, -1, {window: s_preview_winid})
    endif
    if hl_line <= len(lines) && get(item, 'col', 0) > 0 && lines[hl_line - 1] !=# ''
      var text = lines[hl_line - 1]
      var positions: list<list<number>> = []
      for span in DisplaySpans(item)
        var byte = min([span[0] - 1, strlen(text) - 1])
        var start = byteidx(text, charidx(text, byte))
        var length = max([strlen(matchstr(text, '.', start)), span[1] - start - 1])
        add(positions, [hl_line, start + 1, length])
      endfor
      # Inherit the chip's contrasting ink. Finder's ordinary orange
      # match foreground can disappear on a similarly colored swatch.
      var group = 'SFinderMatch'
      if len(positions) == 1 && indexof(chips, (_, chip) => chip.col <= positions[0][1]
          && positions[0][1] < chip.col + chip.length) >= 0
        highlight default SFinderSwatchPick gui=bold,underline cterm=bold,underline
        group = 'SFinderSwatchPick'
      endif
      matchaddpos(group, positions, 20, -1, {window: s_preview_winid})
    endif
  endif
enddef

def PanelHandleChar(code: number)
  PanelHandleKey(0, nr2char(code))
enddef

def RemoveSourceKeys()
  if s_panel_winid > 0 && winbufnr(s_panel_winid) == s_panel_bufnr
      && getbufvar(s_panel_bufnr, 'simplefinder_source_keys', false)
    win_execute(s_panel_winid, [
      'silent! nunmap <buffer> <S-Left>',
      'silent! nunmap <buffer> <S-Right>',
      'unlet! b:simplefinder_source_keys',
    ])
  endif
enddef

# A render changes the panel tick, invalidating a press even if a new
# result appears in exactly the same cell. Never queue a mouse action
# against a pending search or a pasted query that has yet to be read.
var s_press: list<number> = []
var s_click: list<number> = []
const PREVIEW_HEADER = -1
const PREVIEW_CODE = -2
const PREVIEW_EXPAND = -3

def PanelHit(): list<number>
  var point = getmousepos()
  if s_debounce_timer > 0 || s_error !=# '' || s_loading
      || s_panel_tick != getbufvar(s_panel_bufnr, 'changedtick')
    return []
  endif
  if point.winid == s_preview_winid && s_preview_winid > 0
    var pos = popup_getpos(s_preview_winid)
    if empty(pos) || point.screencol < pos.core_col || point.screencol >= pos.core_col + pos.core_width
      return []
    endif
    var cell = point.screencol - pos.core_col
    if point.screenrow == pos.line && s_expand_start >= 0
        && cell >= s_expand_start && cell < s_expand_start + strwidth(EXPAND_HINT)
      return [PREVIEW_EXPAND, point.screenrow, point.screencol, s_panel_tick, s_preview_frame]
    endif
    if point.screenrow == pos.line && (s_preview_scroll != 0 || !empty(s_preview_pick))
      return [PREVIEW_HEADER, point.screenrow, point.screencol, s_panel_tick, s_preview_frame]
    endif
    var slice = s_preview_slice
    if empty(slice) || point.line <= 0 || point.line > len(slice.rows) || point.column <= 0
        || point.screenrow != pos.core_line + point.line - pos.firstline
      return []
    endif
    # Vim resolves tabs, both cells of a wide glyph, and combining
    # characters to the same one-based byte column as the source.
    var clipped = point.line == slice.clipped
    var col = point.column + (clipped ? slice.offset : 0)
    var row = slice.rows[point.line - 1]
    if (clipped && point.column <= strlen('…')) || col > strlen(row) || stridx(row, "\n") >= 0
      return []
    endif
    # The last cell shows '>' instead of half a wide glyph. Keep the
    # right half of a fully visible glyph and a literal '>' clickable.
    if point.screencol == pos.core_col + pos.core_width - 1 && point.coladd == 0
        && strwidth(matchstr(row, '.', col - 1)) > 1
      return []
    endif
    return [PREVIEW_CODE, point.screenrow, point.screencol, s_panel_tick, s_preview_frame, point.line, col]
  endif
  var idx = s_scroll_off + point.line - 4
  if point.winid != s_panel_winid || point.line < 4 || point.line > len(s_panel_snapshot) - 1
      || idx >= len(s_items) || point.column < 1 || point.column > strlen(s_panel_snapshot[point.line - 1])
    return []
  endif
  return [idx, point.screenrow, point.screencol, s_panel_tick]
enddef

# Observe the first press before Vim changes windows. Native selection,
# dragging and release remain available for copying text from the panel.
def MouseKey()
  if v:char ==# "\<CursorHold>"
    return
  endif
  # A terminal can send motion in the initial press cell. Keep a
  # preview tap until it leaves that exact cell, even on a wide glyph.
  if !empty(s_press) && s_press[0] < 0 && (v:char ==# "\<LeftDrag>" || v:char ==# "\<2-LeftDrag>")
      && s_press == PanelHit()
    return
  endif
  if get(v:event, 'typed', false) && v:char ==# "\<LeftMouse>"
    s_pending_key = ''
    s_click = []
    s_press = getcharmod() == 0 ? PanelHit() : []
  elseif v:char ==# "\<LeftDrag>" || (get(v:event, 'typed', false) && v:char !=# "\<LeftRelease>")
    s_press = []
    s_click = []
  endif
enddef

export def PanelWheel(delta: number)
  if win_getid() == s_panel_winid && bufnr() == s_panel_bufnr && ConfigFlag('terminal_ui', false)
    var target = getmousepos().winid
    if s_preview_winid > 0 && target == s_preview_winid
      CancelPendingOpen()
      PreviewScroll(delta)
    elseif target == s_panel_winid
      PanelHandleKey(0, delta > 0 ? "\<Down>" : "\<Up>")
    endif
  endif
enddef

export def PanelRelease(second: bool = false)
  var pressed = s_press
  var repeated = !empty(s_click)
  s_press = []
  s_click = []
  if win_getid() != s_panel_winid || bufnr() != s_panel_bufnr
      || mode(1) !=# 'n' || !exists('#SimpleFinderMouse#KeyInputPre') || !ConfigFlag('terminal_ui', false)
    return
  endif
  if empty(pressed) || second != repeated || pressed != PanelHit()
    SyncCursorLine()
    return
  endif
  if pressed[0] == PREVIEW_EXPAND
    ExpandFile()
    return
  endif
  if pressed[0] == PREVIEW_HEADER
    RestorePreview()
    return
  endif
  if pressed[0] == PREVIEW_CODE && !second
    var slice = s_preview_slice
    var row = pressed[5]
    var origin = get(s_preview_pick, 'origin', 0)
    s_preview_pick = {path: slice.path, buf: slice.buf, tick: slice.tick,
      size: slice.size, disk: slice.disk,
      lnum: slice.first + row - 1, col: pressed[6], width: slice.width,
      anchor: row == slice.clipped ? slice.anchor : pressed[6]}
    s_source_missing = false
    if origin > 0
      s_preview_pick.origin = origin
    endif
    if origin == 0 && s_notice ==# ''
      PreviewUpdate()
    else
      s_notice = ''
      PanelRender()
    endif
    var hit = PanelHit()
    if !empty(hit) && hit[0] == PREVIEW_CODE && hit[5 :] == pressed[5 :]
      s_click = hit
    endif
    return
  endif
  if second
    PanelHandleKey(0, "\<CR>")
    return
  endif
  s_pending_key = ''
  s_source_missing = false
  var old = s_cursor_idx
  var notice = !empty(s_notice)
  s_notice = ''
  s_cursor_idx = pressed[0]
  PanelMoveCursor(old, s_cursor_idx, notice)
  s_click = PanelHit()
enddef

# Treat the second press as another native single press, so it cannot
# select a word or activate an item before the corresponding release.
export def SecondClick(down: bool): string
  var id = getmousepos().winid
  if (id != s_panel_winid && (s_preview_winid <= 0 || id != s_preview_winid || empty(s_preview_slice)))
      || !ConfigFlag('terminal_ui', false) || !g:VimrcFinderClicks()
    return down ? "\<2-LeftMouse>" : "\<2-LeftRelease>"
  endif
  if down
    s_press = s_click == PanelHit() ? s_click : []
    return "\<LeftMouse>"
  endif
  return "\<LeftRelease>\<Cmd>call simplefinder#PanelRelease(1)\<CR>"
enddef

def StopClicks()
  CancelPendingOpen()
  if exists('#SimpleFinderMouse#KeyInputPre')
    autocmd! SimpleFinderMouse
  endif
enddef

def SetupMouse()
  StopClicks()
  b:simplefinder_terminal_mouse = ConfigFlag('terminal_ui', false)
  # The scratch buffer is reused. Drop only our own mappings before
  # checking for user bindings or an opt-out on a later invocation.
  for [key, down] in [['<2-LeftMouse>', '1'], ['<2-LeftRelease>', '0']]
    var mapping = maparg(key, 'n', false, true)
    if get(mapping, 'buffer', 0) && mapping.rhs ==# 'simplefinder#SecondClick(' .. down .. ')'
      execute 'nunmap <buffer> ' .. key
    endif
  endfor
  if !b:simplefinder_terminal_mouse || !exists('*g:VimrcFinderClicks') || !g:VimrcFinderClicks()
      || !empty(mapcheck('<2-LeftMouse>', 'n')) || !empty(mapcheck('<2-LeftRelease>', 'n'))
    return
  endif
  nnoremap <silent><buffer><expr> <2-LeftMouse> simplefinder#SecondClick(1)
  nnoremap <silent><buffer><expr> <2-LeftRelease> simplefinder#SecondClick(0)
  augroup SimpleFinderMouse
    autocmd KeyInputPre n call MouseKey()
    autocmd FocusLost * call CancelPendingOpen()
    execute 'autocmd WinClosed ' .. s_panel_winid .. ' call StopClicks()'
  augroup END
enddef

def CanExpand(): bool
  return FileSource() && ConfigFlag('terminal_ui', false) && empty(s_remote_workspace)
    && LocalSourceOwner() && EditorSplit(s_source_winid)
    && exists('*g:VimrcShowTextPreview') && exists('*g:VimrcLocalTerminal') && g:VimrcLocalTerminal()
enddef

def SetupExpandKey()
  # A source cycle reuses the scratch buffer, even for non-file pickers.
  var mapping = maparg('<F4>', 'n', false, true)
  if get(mapping, 'buffer', 0) && mapping.rhs ==# '<Cmd>call simplefinder#ExpandFile()<CR>'
    nunmap <buffer> <F4>
  endif
  s_expand_key = CanExpand() && empty(mapcheck('<F4>', 'n'))
  if s_expand_key
    nnoremap <silent><buffer> <F4> <Cmd>call simplefinder#ExpandFile()<CR>
  endif
enddef

export def ExpandFile()
  if s_expand_key && win_getid() == s_panel_winid && bufnr() == s_panel_bufnr && CanExpand()
    PanelHandleKey(0, "\<F4>")
  endif
enddef

# The expanded popup owns its browsing index. The underlying finder keeps
# its selected result, marks, query and preview scroll position for Esc.
def ExpansionCurrent(frame: dict<any>): bool
  if win_getid() != s_panel_winid || frame.panel != s_panel_winid || bufnr() != s_panel_bufnr
      || !CanExpand() || s_panel_tick != b:changedtick || s_loading || s_debounce_timer > 0 || !empty(s_error)
      || frame.owner != [s_source_winid, s_source_bufnr, getbufvar(s_source_bufnr, 'changedtick')]
      || frame.mode !=# s_mode || frame.query !=# s_query || frame.start != s_cursor_idx
      || frame.items isnot s_items || frame.count != len(s_items)
      || frame.item isnot get(s_items, frame.at, {}) || frame.path !=# fnamemodify(ResolvePath(frame.item), ':p')
    g:VimrcWarn('文件列表已变化，请重新预览')
    return false
  endif
  return true
enddef

def AcceptExpanded(frame: dict<any>, split: string = '', Place: func = null_function)
  if !ExpansionCurrent(frame)
    return
  endif
  var mode = index(['vsplit', 'split', 'tabedit'], split) >= 0 ? split : 'edit'
  try
    var pick = frame.at == frame.start ? frame.pick : {}
    AcceptItem(mode, Located(frame.item), [], {pick: pick, Place: Place, owner: frame.owner})
  catch /^Vim\%((\a\+)\)\=:E36:/
    g:VimrcWarn('没有足够空间分屏')
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

# CTRL-L commits the displayed address to the picker only. The shared
# popup has just re-read this snapshot and compared all its lines.
def PickExpanded(frame: dict<any>, id: number, row: number, col: number, snapshot: dict<any>)
  if !getwinvar(id, 'vimrc_text_preview', false) || !ExpansionCurrent(frame)
    return
  endif
  if s_mode ==# 'buffers' && !BufferRowCurrent(frame.item)
    g:VimrcWarn('文件列表已变化，请重新预览')
    return
  endif
  popup_close(id)
  s_cursor_idx = frame.at
  s_source_missing = false
  s_preview_scroll = 0
  s_preview_key = ''
  s_preview_on = true
  if snapshot.buf == 0
    # Clicking reset or visiting another result must not resurrect an
    # earlier cached file with the same size and timestamp.
    filter(s_preview_cache, (_, cached) => stridx(cached.key, frame.path .. ':') != 0)
  endif
  s_preview_pick = {path: frame.path, lnum: row, col: col, origin: row,
    buf: snapshot.buf, tick: snapshot.buf > 0 ? getbufvar(snapshot.buf, 'changedtick') : 0,
    size: snapshot.buf > 0 ? 0 : getfsize(frame.path), disk: snapshot.buf > 0 ? [] : snapshot.lines}
  PanelRender()
enddef

def ExpandResult(at: number, previous: number = 0, saved: dict<any> = {}): number
  if at < 0 || at >= len(s_items) || !CanExpand()
    return 0
  endif
  var item = Located(s_items[at])
  if s_mode ==# 'buffers' && !BufferRowCurrent(item)
    if previous == 0
      g:VimrcWarn('文件列表已变化，请重新预览')
    endif
    return 0
  endif
  var raw = ResolvePath(item)
  if empty(raw) || raw =~# '^\a[[:alnum:]+.-]*://'
    if previous == 0
      g:VimrcWarn('仅支持本地文件预览')
    endif
    return 0
  endif
  var path = fnamemodify(raw, ':p')
  var position: dict<any> = {}
  # Narrowing the terminal can dismiss the side preview. The expanded
  # popup still shows the original byte, even after browsing away and back.
  var pick = previous > 0 ? saved : s_preview_pick
  if at == s_cursor_idx && !empty(pick)
    if !PreviewPickCurrent(pick, item)
      if previous == 0
        g:VimrcWarn('文件内容已变化，请重新预览')
      endif
      return 0
    endif
    position = pick
  elseif s_file_target.lnum == 0
    var target = LoadedBufferFor(path)
    if target > 0 && LocalTextBuffer(target)
      position = EditorPosition(target)
    endif
  endif
  var frame: dict<any> = {panel: s_panel_winid, mode: s_mode, query: s_query, start: s_cursor_idx,
    owner: [s_source_winid, s_source_bufnr, getbufvar(s_source_bufnr, 'changedtick')],
    items: s_items, count: len(s_items), at: at, item: s_items[at], path: path, pick: pick}
  var browse: dict<any> = frame.count > 1 ? {at: at + 1, count: frame.count,
    Move: function(MoveExpanded, [frame]), previous: previous, quiet: previous > 0} : {}
  browse.Pick = function(PickExpanded, [frame])
  var focus = empty(position) ? item : position
  return g:VimrcShowTextPreview(path, get(focus, 'lnum', 1), get(focus, 'col', 1),
    function(AcceptExpanded, [frame]), '文件列表', browse)
enddef

def MoveExpanded(frame: dict<any>, previous: number, delta: number)
  if !getwinvar(previous, 'vimrc_text_preview', false) || !ExpansionCurrent(frame)
    return
  endif
  # Never scan an entire result set of binary or oversized files.
  for step in range(1, min([4, frame.count - 1]))
    var at = (frame.at + step * delta + frame.count) % frame.count
    if ExpandResult(at, previous, frame.pick) > 0
      popup_close(previous)
      return
    endif
  endfor
  g:VimrcWarn('相邻文件无法预览')
enddef

def SetupMappings()
  SetupMouse()
  nnoremap <silent><buffer> <CR> <ScriptCmd>PanelHandleKey(0, '<lt>CR>')<CR>
  nnoremap <silent><buffer> <Esc> <ScriptCmd>PanelHandleKey(0, '<lt>Esc>')<CR>
  nnoremap <silent><buffer> <C-c> <ScriptCmd>PanelHandleKey(0, '<lt>C-c>')<CR>
  nnoremap <silent><buffer> <C-v> <ScriptCmd>PanelHandleKey(0, '<lt>C-v>')<CR>
  nnoremap <silent><buffer> <C-x> <ScriptCmd>PanelHandleKey(0, '<lt>C-x>')<CR>
  nnoremap <silent><buffer> <C-s> <ScriptCmd>PanelHandleKey(0, '<lt>C-s>')<CR>
  nnoremap <silent><buffer> <C-t> <ScriptCmd>PanelHandleKey(0, '<lt>C-t>')<CR>
  nnoremap <silent><buffer> <C-j> <ScriptCmd>PanelHandleKey(0, '<lt>C-j>')<CR>
  nnoremap <silent><buffer> <C-n> <ScriptCmd>PanelHandleKey(0, '<lt>C-n>')<CR>
  nnoremap <silent><buffer> <Down> <ScriptCmd>PanelHandleKey(0, '<lt>Down>')<CR>
  nnoremap <silent><buffer> <Tab> <ScriptCmd>PanelHandleKey(0, '<lt>Tab>')<CR>
  nnoremap <silent><buffer> <C-k> <ScriptCmd>PanelHandleKey(0, '<lt>C-k>')<CR>
  nnoremap <silent><buffer> <C-p> <ScriptCmd>PanelHandleKey(0, '<lt>C-p>')<CR>
  nnoremap <silent><buffer> <Up> <ScriptCmd>PanelHandleKey(0, '<lt>Up>')<CR>
  nnoremap <silent><buffer> <S-Tab> <ScriptCmd>PanelHandleKey(0, '<lt>S-Tab>')<CR>
  nnoremap <silent><buffer> <BS> <ScriptCmd>PanelHandleKey(0, '<lt>BS>')<CR>
  nnoremap <silent><buffer> <C-h> <ScriptCmd>PanelHandleKey(0, '<lt>C-h>')<CR>
  nnoremap <silent><buffer> <C-u> <ScriptCmd>PanelHandleKey(0, '<lt>C-u>')<CR>
  nnoremap <silent><buffer> <C-w> <ScriptCmd>PanelHandleKey(0, '<lt>C-w>')<CR>
  nnoremap <silent><buffer> <C-r> <ScriptCmd>PanelHandleKey(0, '<lt>C-r>')<CR>
  nnoremap <silent><buffer> <C-a> <ScriptCmd>PanelHandleKey(0, '<lt>C-a>')<CR>
  nnoremap <silent><buffer> <C-o> <ScriptCmd>PanelHandleKey(0, '<lt>C-o>')<CR>
  nnoremap <silent><buffer> <C-g> <ScriptCmd>PanelHandleKey(0, '<lt>C-g>')<CR>
  nnoremap <silent><buffer> <C-e> <ScriptCmd>PanelHandleKey(0, '<lt>C-e>')<CR>
  nnoremap <silent><buffer> <C-q> <ScriptCmd>PanelHandleKey(0, '<lt>C-q>')<CR>
  nnoremap <silent><buffer> <C-b> <ScriptCmd>PanelHandleKey(0, '<lt>C-b>')<CR>
  nnoremap <silent><buffer> <C-l> <ScriptCmd>PanelHandleKey(0, '<lt>C-l>')<CR>
  nnoremap <silent><buffer> <C-d> <ScriptCmd>PanelHandleKey(0, '<lt>C-d>')<CR>
  nnoremap <silent><buffer> <C-f> <ScriptCmd>PanelHandleKey(0, '<lt>C-f>')<CR>
  nnoremap <silent><buffer> <C-y> <ScriptCmd>PanelHandleKey(0, '<lt>C-y>')<CR>
  nnoremap <silent><buffer> <Left> <ScriptCmd>PanelHandleKey(0, '<lt>Left>')<CR>
  nnoremap <silent><buffer> <Right> <ScriptCmd>PanelHandleKey(0, '<lt>Right>')<CR>
  nnoremap <silent><buffer> <Home> <ScriptCmd>PanelHandleKey(0, '<lt>Home>')<CR>
  nnoremap <silent><buffer> <End> <ScriptCmd>PanelHandleKey(0, '<lt>End>')<CR>
  nnoremap <silent><buffer> <C-Up> <ScriptCmd>PanelHandleKey(0, '<lt>C-Up>')<CR>
  nnoremap <silent><buffer> <C-Down> <ScriptCmd>PanelHandleKey(0, '<lt>C-Down>')<CR>
  nnoremap <silent><buffer> <PageUp> <ScriptCmd>PanelHandleKey(0, '<lt>PageUp>')<CR>
  nnoremap <silent><buffer> <PageDown> <ScriptCmd>PanelHandleKey(0, '<lt>PageDown>')<CR>

  if s_source_index >= 0
    nnoremap <silent><buffer> <S-Left> <ScriptCmd>PanelHandleKey(0, '<lt>S-Left>')<CR>
    nnoremap <silent><buffer> <S-Right> <ScriptCmd>PanelHandleKey(0, '<lt>S-Right>')<CR>
    b:simplefinder_source_keys = true
  else
    RemoveSourceKeys()
  endif

  # Map the complete printable ASCII range, including regex punctuation.
  for code in range(32, 126)
    execute 'nnoremap <silent><buffer> <Char-' .. code .. '> <ScriptCmd>PanelHandleChar(' .. code .. ')<CR>'
  endfor
enddef

# ─────────────────── Panel key handling ───────────────────

export def CancelPendingOpen()
  s_pending_key = ''
  s_press = []
  s_click = []
enddef

def RunPendingKey()
  if s_pending_key ==# ''
    return
  endif
  var key = s_pending_key
  s_pending_key = ''
  if win_getid() == s_panel_winid && bufnr() == s_panel_bufnr
      && win_id2win(s_source_winid) > 0 && winbufnr(s_source_winid) == s_source_bufnr
      && s_debounce_timer == 0 && s_error ==# '' && !s_loading
      && index(['n', 'c', 'ce', 'cv'], mode(1)) >= 0 && getcmdtype() ==# ''
    PanelHandleKey(0, key)
  endif
enddef

def PanelHandleKey(winid: number, key: string): bool
  CancelPendingOpen()
  var lost_target = s_source_missing
  s_source_missing = false
  var had_notice = s_notice !=# ''
  s_notice = ''
  # TextChanged is normally delivered before the next key, but command
  # mappings can run first on some Vim builds.  Never let that key's render
  # overwrite a literal paste that is still sitting in the scratch buffer.
  if s_panel_bufnr > 0
      && getbufvar(s_panel_bufnr, 'changedtick', -1) != s_panel_tick
    OnPanelTextChanged()
  endif
  # :wincmd T recreates the window with a new ID while keeping this buffer and
  # its mappings. Rebind before rendering/closing so follow-up keys never act
  # through a stale panel handle.
  var active_winid = winid > 0 ? winid : win_getid()
  if s_panel_bufnr > 0 && winbufnr(active_winid) == s_panel_bufnr
    s_panel_winid = active_winid
  endif
  var k = key
  var special_keys = {
    '<Esc>': "\<Esc>",
    '<C-c>': "\<C-c>",
    '<CR>': "\<CR>",
    '<C-v>': "\<C-v>",
    '<C-x>': "\<C-x>",
    '<C-s>': "\<C-s>",
    '<C-t>': "\<C-t>",
    '<C-j>': "\<C-j>",
    '<C-n>': "\<C-n>",
    '<Down>': "\<Down>",
    '<Tab>': "\<Tab>",
    '<C-k>': "\<C-k>",
    '<C-p>': "\<C-p>",
    '<Up>': "\<Up>",
    '<S-Tab>': "\<S-Tab>",
    '<BS>': "\<BS>",
    '<C-h>': "\<C-h>",
    '<C-u>': "\<C-u>",
    '<C-w>': "\<C-w>",
    '<C-r>': "\<C-r>",
    '<C-a>': "\<C-a>",
    '<C-o>': "\<C-o>",
    '<C-g>': "\<C-g>",
    '<C-e>': "\<C-e>",
    '<C-q>': "\<C-q>",
    '<C-b>': "\<C-b>",
    '<C-l>': "\<C-l>",
    '<C-d>': "\<C-d>",
    '<C-f>': "\<C-f>",
    '<C-y>': "\<C-y>",
    '<Left>': "\<Left>",
    '<Right>': "\<Right>",
    '<Home>': "\<Home>",
    '<End>': "\<End>",
    '<C-Up>': "\<C-Up>",
    '<C-Down>': "\<C-Down>",
    '<S-Left>': "\<S-Left>",
    '<S-Right>': "\<S-Right>",
    '<PageUp>': "\<PageUp>",
    '<PageDown>': "\<PageDown>",
  }
  if has_key(special_keys, key)
    k = special_keys[key]
  endif

  if k ==# "\<Esc>" || k ==# "\<C-c>"
    PanelClose()
    return true
  endif

  if k ==# "\<S-Left>" || k ==# "\<S-Right>"
    CycleSource(k ==# "\<S-Right>" ? 1 : -1)
    return true
  endif

  var open = k ==# "\<CR>" ? 'edit' : k ==# "\<C-v>" ? 'vsplit'
    : k ==# "\<C-x>" || k ==# "\<C-s>" ? 'split' : k ==# "\<C-t>" ? 'tabedit' : ''
  var export_all = empty(s_mark_order) && (k ==# "\<C-q>" || k ==# "\<C-l>")
  var batch = k ==# "\<C-b>" && (s_mode ==# 'grep' || s_mode ==# 'igrep'
      || (s_mode ==# 'list' && !empty(s_list_all) && has_key(s_list_all[0], '_simplefinder_live_bytes')))
  var refine = s_mode ==# 'list' && has_key(s_list_hooks, '_result_source')
      && index(["\<C-a>", "\<C-d>", "\<C-r>"], k) >= 0
  var expand = k ==# "\<F4>" && s_expand_key
  if open !=# '' || expand || export_all || batch || refine || k ==# "\<Tab>" || k ==# "\<S-Tab>"
      || (k ==# "\<C-d>" && s_mode ==# 'buffers')
    # A quick Shift+Arrow followed by Enter (including an Enter queued
    # during a Files request) must never activate a replacement row.
    if lost_target
      s_notice = 'Confirm new selection'
      PanelRender()
      return true
    endif
    # A fast Enter can arrive before debounce, or while the old rows are
    # still visible. A partial batch is actionable only for its own request.
    if s_debounce_timer > 0
      DispatchSearch()
    endif
    var current_batch = s_current_id > 0 && s_stream_id == s_current_id && !empty(s_items)
    if s_error !=# '' || (s_loading && (!current_batch || export_all || expand))
      if s_loading && !s_remote_switching && s_error ==# '' && k !=# "\<C-d>"
        # Replay only the last explicit result action after the final batch.
        # Query edits, focus changes and Escape all cancel this intent.
        s_pending_key = k
      endif
      return true
    endif
  endif
  if expand
    ExpandResult(s_cursor_idx)
    return true
  endif
  if open !=# ''
    AcceptItem(open)
    return true
  endif
  if refine
    if CurrentResultSource()
      RefineResults(k)
    endif
    return true
  endif

  # File lists already map CTRL-R. Keep grep and result list actions
  # separate, and support terminals without KeyInputPre or click mappings.
  if k ==# "\<C-r>" && FileSource()
    if s_preview_scroll != 0 || !empty(s_preview_pick)
      RestorePreview()
    endif
    return true
  endif

  # Search option toggles
  if k ==# "\<C-r>" && (s_mode ==# 'grep' || s_mode ==# 'igrep')
    s_regex = !s_regex
    DispatchSearch()
    PanelRender()
    return true
  endif
  if k ==# "\<C-a>" && (s_mode ==# 'grep' || s_mode ==# 'igrep')
    # Cycle: smart -> ignore -> sensitive
    if s_case_mode ==# 'smart'
      s_case_mode = 'ignore'
    elseif s_case_mode ==# 'ignore'
      s_case_mode = 'sensitive'
    else
      s_case_mode = 'smart'
    endif
    DispatchSearch()
    PanelRender()
    return true
  endif
  if k ==# "\<C-o>"
    s_hidden = !s_hidden
    DispatchSearch()
    PanelRender()
    return true
  endif
  if k ==# "\<C-g>"
    s_no_ignore = !s_no_ignore
    DispatchSearch()
    PanelRender()
    return true
  endif
  if k ==# "\<C-e>"
    s_preview_on = !s_preview_on
    PreviewUpdate()
    return true
  endif
  if k ==# "\<PageDown>"
    PreviewScroll(max([1, s_eff_height / 2]))
    return true
  endif
  if k ==# "\<PageUp>"
    PreviewScroll(-max([1, s_eff_height / 2]))
    return true
  endif
  if k ==# "\<C-q>"
    SendToList(false)
    return true
  endif
  if k ==# "\<C-b>"
    if batch
      SelectGrepMatches()
    endif
    return true
  endif
  if k ==# "\<C-l>"
    SendToList(true)
    return true
  endif
  if k ==# "\<C-d>" && s_mode ==# 'buffers'
    DeleteCurrentBuffer()
    return true
  endif

  # Multi-select: mark and move
  if k ==# "\<Tab>"
    if !empty(s_items) && s_cursor_idx < len(s_items)
      ToggleMark(s_cursor_idx)
      if s_cursor_idx < len(s_items) - 1
        s_cursor_idx += 1
        PreviewReset()
      endif
      PanelRender()
    endif
    return true
  endif
  if k ==# "\<S-Tab>"
    if !empty(s_items) && s_cursor_idx < len(s_items)
      ToggleMark(s_cursor_idx)
      if s_cursor_idx > 0
        s_cursor_idx -= 1
        PreviewReset()
      endif
      PanelRender()
    endif
    return true
  endif

  # Navigation
  if k ==# "\<C-j>" || k ==# "\<C-n>" || k ==# "\<Down>"
    if s_cursor_idx < len(s_items) - 1
      var old = s_cursor_idx
      s_cursor_idx += 1
      PanelMoveCursor(old, s_cursor_idx, had_notice)
    endif
    return true
  endif
  if k ==# "\<C-k>" || k ==# "\<C-p>" || k ==# "\<Up>"
    if s_cursor_idx > 0
      var old = s_cursor_idx
      s_cursor_idx -= 1
      PanelMoveCursor(old, s_cursor_idx, had_notice)
    endif
    return true
  endif

  # Query cursor motion.  Nothing is searched again: the query has not changed,
  # only where the next character will land.
  if k ==# "\<Left>"
    MoveQueryCursor(-1)
    return true
  endif
  if k ==# "\<Right>"
    MoveQueryCursor(1)
    return true
  endif
  if k ==# "\<Home>"
    s_query_cursor = 0
    PanelRender()
    return true
  endif
  if k ==# "\<End>"
    s_query_cursor = strchars(s_query)
    PanelRender()
    return true
  endif

  # Query history, per source.
  if k ==# "\<C-Up>"
    RecallHistory(1)
    return true
  endif
  if k ==# "\<C-Down>"
    RecallHistory(-1)
    return true
  endif

  # Editing
  if k ==# "\<BS>" || k ==# "\<C-h>"
    if s_query_cursor > 0
      ReplaceQueryRange(s_query_cursor - 1, s_query_cursor, '')
    endif
    return true
  endif
  if k ==# "\<C-u>"
    ReplaceQueryRange(0, strchars(s_query), '')
    return true
  endif
  if k ==# "\<C-w>"
    # Delete the word before the cursor, leaving anything after it alone.
    var before = strcharpart(s_query, 0, s_query_cursor)
    var kept = substitute(before, '\S*\s*$', '', '')
    ReplaceQueryRange(strchars(kept), s_query_cursor, '')
    return true
  endif

  if k ==# "\<C-f>"
    EditQueryLine()
    return true
  endif
  if k ==# "\<C-y>"
    PasteRegister()
    return true
  endif

  # Printable text: one keystroke from the <Char-NN> mappings above, or a whole
  # string handed back by the command-line editor.
  if k !=# '' && char2nr(k) >= 32
    ReplaceQueryRange(s_query_cursor, s_query_cursor, k)
    return true
  endif

  # Consume all other keys
  return true
enddef

# ─────────────────── Query editing ───────────────────
#
# The query used to be append-only: every edit landed at the end, so a typo in
# the middle of a long pattern meant deleting everything after it.  It is now a
# real insertion point, kept in *characters* so a multi-byte query (which <C-f>
# and <C-y> can produce) cannot be cut through the middle of a character.

def MoveQueryCursor(delta: number)
  var moved = max([0, min([s_query_cursor + delta, strchars(s_query)])])
  if moved == s_query_cursor
    return
  endif
  s_query_cursor = moved
  PanelRender()
enddef

# A file query has two independent parts. Keep the exact prompt for history,
# but pass only the filename to fuzzy matchers. A trailing colon is also a
# valid intermediate state while typing a line or column.
def FileSource(): bool
  return index(['files', 'buffers', 'recent', 'gitfiles'], s_mode) >= 0
enddef

def FileTarget(text: string): dict<any>
  var plain = {query: text, suffix: '', lnum: 0, col: 0}
  if !FileSource() || stridx(text, ':') < 0
    return plain
  endif
  # Only unescaped colons can start a position. Decode a literal numeric
  # component afterwards, so notes::42:7 and notes::42:7:2 both find notes:42.
  var found = matchlist(text, ':\@<!:\(\d\+\)\%(:\(\d*\)\)\?$')
  var base = empty(found) ? substitute(text, ':$', '', '')
    : strpart(text, 0, strlen(text) - strlen(found[0]))
  base = substitute(base, '::\ze\d\+\%(:\|$\)', ':', 'g')
  if empty(found)
    plain.query = base
    return plain
  endif
  if found[1] !~# '^[1-9]\d\{0,8}$'
      || (found[2] !=# '' && found[2] !~# '^[1-9]\d\{0,8}$')
    return plain
  endif
  return {query: base, suffix: substitute(found[0], ':$', '', ''),
    lnum: str2nr(found[1]), col: max([1, str2nr(found[2])])}
enddef

# Keep the prompt, marks and history intact. Match pasted paths against the
# same filtered list as typing a relative name, without probing the filesystem.
def FileSearchQuery(): string
  var query = s_file_target.query
  if query =~# '^\./'
    return strpart(query, 2)
  endif
  if s_mode ==# 'buffers' || s_mode ==# 'recent'
    return query =~# '^/' ? fnamemodify(query, ':~:.') : query
  endif
  var root = s_mode ==# 'gitfiles' ? s_git_root : s_project_root
  if !empty(s_remote_workspace) && query =~# '^remote://'
    root = RemoteSearchRoot(s_remote_workspace)
    query = strpart(query, 9)
  endif
  var prefix = root ==# '/' ? '/' : root .. '/'
  return root !=# '' && stridx(query, prefix) == 0 ? strpart(query, strlen(prefix)) : query
enddef

# Do not mutate file caches or earlier mark snapshots on each digit.
def Located(item: dict<any>): dict<any>
  return s_file_target.lnum > 0
    ? extendnew(item, {lnum: s_file_target.lnum, col: s_file_target.col}) : item
enddef

def CurrentFileOnly(target: dict<any>): bool
  return s_mode ==# 'files' && target.query ==# '' && target.lnum > 0
enddef

# Set the whole query at once (command-line edit, history recall, resume).
def SetQuery(text: string)
  s_query = text
  s_query_cursor = strchars(text)
  s_file_target = FileTarget(text)
enddef

def QueryChanged(before: dict<any>)
  s_pending_key = ''
  s_source_views = {}
  PreviewReset()
  if FileSource() && before.query ==# s_file_target.query
      && CurrentFileOnly(before) == CurrentFileOnly(s_file_target)
    PanelRender()
    return
  endif
  s_cursor_idx = 0
  s_scroll_off = 0
  if CurrentFileOnly(s_file_target)
    DispatchSearch()
    return
  endif
  DebouncedSearch()
  PanelRender()
enddef

# The single place the query text changes while the panel is open: replaces the
# character range [from, to) with `text`, leaves the cursor after what was
# inserted, and re-searches.  Editing always leaves history recall, so <C-Up>
# starts again from the query now on screen rather than from where recall was.
def ReplaceQueryRange(from: number, to: number, text: string)
  var total = strchars(s_query)
  var lo = max([0, min([from, total])])
  var hi = max([lo, min([to, total])])
  if lo == hi && text ==# ''
    return
  endif
  var before = s_file_target
  SetQuery(strcharpart(s_query, 0, lo) .. text .. strcharpart(s_query, hi))
  s_query_cursor = lo + strchars(text)
  s_history_idx = -1
  QueryChanged(before)
enddef

# Splice a register into the query at the cursor.
#
# Registers are where paths, identifiers and error messages already are — the
# thing you want to search for is usually one yank away — and a register is
# also the shortest route to text no keyboard mapping can produce: the panel
# reads keystrokes with one mapping per printable ASCII character, so a yanked
# CJK identifier reaches the query this way when typing it cannot.
def PasteRegister()
  echo '"'
  var name: string
  try
    name = exists('*getcharstr') ? getcharstr() : nr2char(getchar())
  catch /^Vim:Interrupt$/
    return
  endtry
  redraw
  if name ==# '' || name ==# "\<Esc>" || name ==# "\<C-c>"
    return
  endif
  var text: string
  try
    text = getreg(name)
  catch
    # An unknown register name is a typo, not an error worth a panel line.
    return
  endtry
  if text ==# ''
    return
  endif
  # A linewise register ends in a newline and may hold several lines; a query
  # is one line, so join it the way the multi-line Visual selection does.
  text = substitute(text, '[\r\n]\+$', '', '')
  text = substitute(text, '[\r\n]\+', ' ', 'g')
  if text ==# ''
    return
  endif
  ReplaceQueryRange(s_query_cursor, s_query_cursor, text)
enddef

# ─────────────────── Query history ───────────────────
#
# Per source, because the queries are not interchangeable: a file path fragment
# is not a grep pattern, and cycling through the wrong kind is worse than
# having no history at all.  Kept in memory for the session only — writing a
# state file would need a documented location, a size policy and a story about
# concurrent Vim instances, none of which are needed to fix "I want the pattern
# I ran a minute ago".

var s_history: dict<list<string>> = {}
var s_history_idx: number = -1    # -1 = editing; 0.. = index into the list
var s_history_stash: string = ''  # the query recall started from

# grep and igrep are the same search with different entry points, so they share
# one list; everything else keeps its own.
def HistoryKey(mode: string): string
  return mode ==# 'igrep' ? 'grep' : mode
enddef

def RecordHistory()
  if s_mode ==# '' || s_query ==# ''
    return
  endif
  var key = HistoryKey(s_mode)
  var entries = get(s_history, key, [])
  filter(entries, (_, v) => v !=# s_query)
  insert(entries, s_query, 0)
  var mx = max([0, ConfigNumber('history_max', 50)])
  if len(entries) > mx
    entries = mx == 0 ? [] : entries[: mx - 1]
  endif
  s_history[key] = entries
enddef

# delta > 0 walks towards older queries, < 0 back towards the one being edited.
def RecallHistory(delta: number)
  var entries = get(s_history, HistoryKey(s_mode), [])
  if empty(entries)
    return
  endif
  if s_history_idx < 0
    if delta < 0
      return
    endif
    s_history_stash = s_query
  endif
  var idx = s_history_idx + delta
  if idx >= len(entries)
    return
  endif
  var before = s_file_target
  if idx < 0
    idx = -1
    SetQuery(s_history_stash)
  else
    SetQuery(entries[idx])
  endif
  s_history_idx = idx
  QueryChanged(before)
enddef

# Hand the query to Vim's command line for one edit.
#
# The panel reads keystrokes by mapping <Char-32> through <Char-126>, one
# mapping per character: that is the whole of printable ASCII and nothing else.
# A non-ASCII keystroke matches no mapping, lands in a nomodifiable nofile
# buffer in Normal mode and is dropped without a word -- so in a plugin whose
# own README is written in Chinese there was no way to grep a Chinese
# identifier from the panel at all.  input() borrows the real command line for
# one edit, which brings every input method with it, along with the two other
# things a one-mapping-per-character reader cannot offer: moving about inside
# the query, and pasting a register with CTRL-R.
def EditQueryLine()
  var edited: string
  try
    # The dict form of input() carries a cancelreturn, but Vim9's compiled
    # signature for input() in a 9.1 build only declares the string arguments,
    # so it is a type error here.  Without it <Esc> and an empty line are
    # indistinguishable, so treat both as "leave the query alone" -- the panel
    # already has CTRL-U for clearing it, and silently wiping a query someone
    # cancelled out of is the worse of the two failure modes.
    edited = input('> ', s_query)
  catch /^Vim:Interrupt$/
    return
  endtry
  redraw
  if edited ==# '' || edited ==# s_query
    return
  endif
  var before = s_file_target
  SetQuery(edited)
  s_history_idx = -1
  QueryChanged(before)
enddef

# ─────────────────── Debounced search ───────────────────

def DebouncedSearch()
  CancelTreeRefresh()
  if s_debounce_timer > 0
    timer_stop(s_debounce_timer)
  endif
  # A negative wait is honoured today only because timer_start() happens to
  # treat a due time in the past as due now; nothing documents that.  Clamping
  # is what makes "below 0 the search fires as soon as the timer can run" —
  # which the health report says out loud — true by construction.
  var ms = max([0, ConfigNumber('debounce_ms', 50)])
  s_debounce_timer = timer_start(ms, (id) => {
    s_debounce_timer = 0
    DispatchSearch()
  })
enddef

def DispatchSearch(may_start: bool = true)
  CancelTreeRefresh()
  if s_debounce_timer > 0
    timer_stop(s_debounce_timer)
    s_debounce_timer = 0
  endif
  if s_mode ==# 'files'
    if CurrentFileOnly(s_file_target)
      CancelActiveSearch()
      var path = bufname(s_source_bufnr)
      s_items = bufloaded(s_source_bufnr) ? [{bufnr: s_source_bufnr,
        path: path ==# '' ? '[No Name]' : path =~# '^remote://' ? path
          : fnamemodify(path, ':p')}] : []
      s_total = len(s_items)
      s_error = empty(s_items) ? 'source buffer unavailable' : ''
      s_loading = false
      s_capped = false
      s_elapsed_ms = 0
      ResetResultCursor()
      PanelRender()
    else
      SendFilesRequest(FileSearchQuery(), may_start)
    endif
  elseif s_mode ==# 'grep'
    SendGrepRequest(s_query, may_start)
  elseif s_mode ==# 'igrep'
    SendGrepRequest(s_query, may_start)
  elseif s_mode ==# 'symbols'
    SendSymbolRequest(s_query, may_start)
  elseif s_mode ==# 'buffers'
    FilterBuffers()
  elseif s_mode ==# 'recent'
    FilterRecentFiles()
  elseif s_mode ==# 'lines'
    FilterLines()
  elseif s_mode ==# 'help'
    FilterHelp()
  elseif s_mode ==# 'gitfiles'
    FilterGitFiles()
  elseif s_mode ==# 'list'
    FilterList()
  endif
enddef

# =============================================================
# Search functions — daemon-based
# =============================================================

# Worker threads for the daemon's walk and its scoring.  0 (the default) means
# one per core; the daemon clamps anything absurd.
def RequestThreads(): number
  var value = ConfigNumber('threads', 0)
  return type(value) == v:t_number && value > 0 ? value : 0
enddef

# Whether this grep may share the file finder's picture of the tree.
#
# Interactive grep sends a request per keystroke and each one re-walked the
# whole project — every .gitignore re-read, every directory stat-ed again —
# before a single file could be searched.  The daemon already keeps that list
# for the file finder, so grep can read it instead, and publish its own walk
# into it when it does have to walk.  The list is at most 30 seconds old, which
# is the trade: a file created mid-session is not searched until it expires.
# Off by default on the wire, so a daemon that never heard of the field cannot
# be assumed to honour it.
def RequestFileCache(): bool
  return ConfigFlag('grep_cache', true)
    && simplefinder#core#HasCap('grep_cache')
enddef

# ─────────────────── SimpleRemote transport ───────────────────

def ShellJoin(argv: list<string>): string
  return join(mapnew(argv, (_, value) => shellescape(value)), ' ')
enddef

# Vim channels cannot carry NUL bytes: even raw mode maps them to NL. Remote
# path producers therefore keep their NUL-safe protocol until `od` turns every
# byte into hex. `fold` bounds callback lines without splitting a byte pair;
# Vim decodes complete records after seeing their encoded 00 terminator.
def RemoteHexStream(command: string): string
  return '{ ' .. command
    .. '; status=$?; printf "SIMPLEFINDER_STATUS %s\n" "$status" >&2; }'
    .. " | od -An -v -tx1 | tr -d '[:space:]' | fold -w 4096"
enddef

# The argv that runs `script` in the workspace's search directory.
#
# SimpleRemote runs the script with the workspace root as its working
# directory; a detached tree root (see RemoteSearchSubdir) is entered first,
# so every path the script prints stays relative to the directory results are
# resolved against.
def RemoteShellCommand(script: string): list<string>
  if !RemoteTransportActive() || exists('*g:SimpleRemoteShellCommand') != 1
    return []
  endif
  var subdir = RemoteSearchSubdir(s_remote_workspace)
  var full = subdir ==# '' ? script
    : 'cd ' .. shellescape(subdir) .. ' && ' .. script
  var Wrapper = function('g:SimpleRemoteShellCommand')
  var command = call(Wrapper, [full])
  return type(command) == v:t_list ? command : []
enddef

def CancelRemoteRender()
  if s_remote_render_timer > 0
    timer_stop(s_remote_render_timer)
    s_remote_render_timer = 0
  endif
enddef

def CancelRemoteJob()
  CancelRemoteRender()
  var running = s_remote_job
  s_remote_job = null_job
  s_remote_job_id = 0
  s_remote_job_kind = ''
  s_remote_job_key = ''
  if running != null_job && job_status(running) ==# 'run'
    job_stop(running)
  endif
enddef

def RemotePathAllowed(path: string): bool
  if path ==# '' || path ==# '.' || path =~# '^/'
    return false
  endif
  if path ==# '.git' || path =~# '^\.git/'
    return false
  endif
  if !s_hidden && path =~# '\(^\|/\)\.[^/]'
    return false
  endif
  for glob in s_exclude_globs
    var pattern = glob2regpat(glob)
    if path =~# pattern || (glob !~# '/' && fnamemodify(path, ':t') =~# pattern)
      return false
    endif
  endfor
  if empty(s_include_globs)
    return true
  endif
  for glob in s_include_globs
    var pattern = glob2regpat(glob)
    if path =~# pattern || (glob !~# '/' && fnamemodify(path, ':t') =~# pattern)
      return true
    endif
  endfor
  return false
enddef

def RemoteFlags(argv: list<string>): list<string>
  var result = copy(argv)
  if s_hidden
    add(result, '--hidden')
  endif
  if s_no_ignore
    add(result, '--no-ignore')
  endif
  for glob in s_include_globs
    extend(result, ['--glob', glob])
  endfor
  for glob in s_exclude_globs
    extend(result, ['--glob', '!' .. glob])
  endfor
  return result
enddef

def RemoteFileCommand(): string
  var rg = ShellJoin(RemoteFlags(['rg', '--files', '--color', 'never', '--null']))
  var fallback = s_no_ignore
    ? 'find . -type f -print0'
    : 'if git rev-parse --is-inside-work-tree >/dev/null 2>&1; '
      .. 'then git ls-files -z --cached --others --exclude-standard; '
      .. 'else find . -type f -print0; fi'
  var producer = 'if command -v rg >/dev/null 2>&1; then ' .. rg
    .. '; status=$?; [ "$status" -le 1 ]; else ' .. fallback .. '; fi'
  return "printf '%s\n' SIMPLEFINDER_PATH_HEX; " .. RemoteHexStream(producer)
enddef

def RemoteGrepCommand(pattern: string, force_regex: bool = false,
    case_query: string = ''): string
  var rg = RemoteFlags(['rg', '--json', '--color', 'never', '--no-heading'])
  if !s_regex && !force_regex
    add(rg, '--fixed-strings')
  endif
  var ignore_case = s_case_mode ==# 'ignore'
    || (s_case_mode ==# 'smart'
      && (!force_regex || case_query !=# '')
      && match(force_regex ? case_query : pattern, '\u') < 0)
  add(rg, ignore_case ? '--ignore-case' : '--case-sensitive')
  extend(rg, ['--', pattern, '.'])

  # The fallback cannot rely on GNU grep's -Z/-R/-H/-I: BusyBox and BSD grep
  # do not share that option set.  POSIX find passes pathnames as argv, one
  # ordinary grep emits only `line:text`, and the wrapper prefixes every match
  # with `path\0`.  That is both portable and unambiguous for filenames with
  # newlines or `:digits:` segments.
  var grep = ['grep', '-n']
  add(grep, s_regex || force_regex ? '-E' : '-F')
  if ignore_case
    add(grep, '-i')
  endif
  extend(grep, ['-e', pattern])
  var grep_one = ShellJoin(grep) .. ' "$simplefinder_file"'
  var portable_grep =
    'simplefinder_tmp=$(mktemp "${TMPDIR:-/tmp}/simplefinder-grep.XXXXXX")'
      .. ' || { printf ''SIMPLEFINDER_STATUS 1\n'' >&2; exit 1; }; '
      .. 'trap ''rm -f "$simplefinder_tmp"'' 0 1 2 15; '
      .. 'simplefinder_failed=0; '
      .. 'for simplefinder_file do '
      .. ': >"$simplefinder_tmp" || { simplefinder_failed=1; break; }; '
      .. 'if ' .. grep_one .. ' >"$simplefinder_tmp"; then '
      .. 'while IFS= read -r simplefinder_match '
      .. '|| [ -n "$simplefinder_match" ]; do '
      .. 'printf ''%s\000%s\n'' "$simplefinder_file" "$simplefinder_match"; '
      .. 'done <"$simplefinder_tmp"; '
      .. 'else simplefinder_code=$?; '
      .. 'if [ "$simplefinder_code" -gt 1 ]; then '
      .. 'simplefinder_failed=1; break; fi; fi; done; '
      .. 'if [ "$simplefinder_failed" -ne 0 ]; then '
      .. 'printf ''SIMPLEFINDER_STATUS 1\n'' >&2; fi; '
      .. 'exit "$simplefinder_failed"'
  var find_grep = ShellJoin([
    'find', '.', '-path', './.git', '-prune', '-o', '-type', 'f',
    '-exec', 'sh', '-c', portable_grep, 'simplefinder-grep', '{}', '+',
  ])

  return "if command -v rg >/dev/null 2>&1; then printf '%s\\n' SIMPLEFINDER_RG_JSON; "
    .. ShellJoin(rg) .. '; status=$?; [ "$status" -le 1 ]; '
    .. "else printf '%s\\n' SIMPLEFINDER_GREP_HEX; "
    .. RemoteHexStream(find_grep) .. '; fi'
enddef

def RemoteFileKey(kind: string): string
  return json_encode({
    kind: kind,
    transport: get(s_remote_workspace, 'kind', ''),
    target: get(s_remote_workspace, 'target', ''),
    root: get(s_remote_workspace, 'root', ''),
    search_root: RemoteSearchRoot(s_remote_workspace),
    hidden: s_hidden,
    no_ignore: s_no_ignore,
    includes: s_include_globs,
    excludes: s_exclude_globs,
  })
enddef

def CompareRemoteLocation(left: dict<any>, right: dict<any>): number
  if left.path !=# right.path
    return left.path <# right.path ? -1 : 1
  endif
  var left_lnum = CoerceNumber(get(left, 'lnum', 0), 0)
  var right_lnum = CoerceNumber(get(right, 'lnum', 0), 0)
  if left_lnum != right_lnum
    return left_lnum - right_lnum
  endif
  return CoerceNumber(get(left, 'col', 0), 0) - CoerceNumber(get(right, 'col', 0), 0)
enddef

def RestoreRemoteCursor(anchor: string, anchor_row: number)
  s_cursor_idx = 0
  s_scroll_off = 0
  if anchor ==# ''
    return
  endif
  AssignItemIdentities(s_items)
  var found = indexof(s_items, (_, item) => ItemIdentity(item) ==# anchor)
  if found >= 0
    s_cursor_idx = found
    s_scroll_off = max([0, found - anchor_row])
  endif
enddef

def SnapshotRemoteCursor(): list<any>
  if s_cursor_idx < len(s_items) && (s_cursor_idx != 0 || s_scroll_off != 0)
    AssignItemIdentities(s_items)
    return [ItemIdentity(s_items[s_cursor_idx]), s_cursor_idx - s_scroll_off]
  endif
  return ['', 0]
enddef

def FinalizeRemoteGrep()
  var snap = SnapshotRemoteCursor()
  sort(s_items, CompareRemoteLocation)
  s_total = s_remote_match_count
  s_capped = s_total > len(s_items) || s_remote_cap_stopped
  s_total_exact = !s_remote_cap_stopped
  RestoreRemoteCursor(snap[0], snap[1])
enddef

def RenderRemoteGrep(id: number)
  if id != s_remote_job_id
    return
  endif
  FinalizeRemoteGrep()
  PanelRender()
enddef

def QueueRemoteGrepRender(id: number)
  if s_remote_render_timer > 0
    return
  endif
  s_remote_render_timer = timer_start(50, (_) => {
    s_remote_render_timer = 0
    RenderRemoteGrep(id)
  })
enddef

def AddRemoteGrepMatch(id: number, item: dict<any>)
  s_remote_match_count += 1
  var maximum = max([1, ConfigNumber('max_results', 200)])
  if len(s_items) < maximum
    add(s_items, item)
  endif
  if s_remote_match_count >= maximum * 50
    s_remote_cap_stopped = true
    if s_remote_job != null_job && job_status(s_remote_job) ==# 'run'
      job_stop(s_remote_job)
    endif
  endif
  QueueRemoteGrepRender(id)
enddef

def DecodeRemoteHex(field: string): string
  if field ==# ''
    return ''
  endif
  if field !~# '^\%([0-9A-Fa-f]\{2}\)\+$'
    throw 'invalid hex path field'
  endif
  # eval() is safe here because validation leaves only hex digits, and it is
  # the one Vim primitive that can rebuild the original UTF-8 bytes rather
  # than treating each byte value as a separate Unicode codepoint.
  var expression = '"'
  var offset = 0
  while offset < strlen(field)
    expression ..= '\x' .. strpart(field, offset, 2)
    offset += 2
  endwhile
  expression ..= '"'
  var decoded = eval(expression)
  return type(decoded) == v:t_string ? decoded : ''
enddef

def AppendRemoteHex(line: string): bool
  if line !~# '^\%([0-9A-Fa-f]\{2}\)*$'
    add(s_remote_stderr, 'invalid remote hex stream')
    return false
  endif
  s_remote_hex_pending ..= line
  return true
enddef

# Remove one field ending in the encoded byte `delimiter` (for example 00 or
# 0a). Search on byte-pair boundaries: a plain string search would mistake the
# middle two nibbles of `1001` for a NUL.
def PopRemoteHexField(delimiter: string): any
  var offset = 0
  while offset + 1 < strlen(s_remote_hex_pending)
    if strpart(s_remote_hex_pending, offset, 2) ==# delimiter
      var field = strpart(s_remote_hex_pending, 0, offset)
      s_remote_hex_pending = strpart(s_remote_hex_pending, offset + 2)
      return field
    endif
    offset += 2
  endwhile
  return v:null
enddef

def AddRemotePathField(field: string)
  try
    var path = substitute(DecodeRemoteHex(field), '^\./', '', '')
    if s_remote_job_kind ==# 'files'
      if RemotePathAllowed(path)
        add(s_remote_stdout, path)
      endif
    elseif path !=# '' && path !~# '^\.git/'
      add(s_remote_stdout, path)
    endif
  catch
    add(s_remote_stderr, 'invalid remote path encoding: ' .. v:exception)
  endtry
enddef

def ConsumeRemotePathHex(line: string)
  if !AppendRemoteHex(line)
    return
  endif
  while true
    var field = PopRemoteHexField('00')
    if type(field) == v:t_none
      return
    endif
    if field !=# ''
      AddRemotePathField(field)
    endif
  endwhile
enddef

def ConsumeRemoteGrepHex(id: number, line: string)
  if !AppendRemoteHex(line)
    return
  endif
  while true
    var field = PopRemoteHexField(s_remote_grep_hex_need_path ? '00' : '0a')
    if type(field) == v:t_none
      return
    endif
    if s_remote_grep_hex_need_path
      try
        s_remote_grep_hex_path = substitute(DecodeRemoteHex(field), '^\./', '', '')
        s_remote_grep_hex_need_path = false
      catch
        add(s_remote_stderr, 'invalid remote grep path encoding: ' .. v:exception)
        s_remote_grep_hex_path = ''
        s_remote_grep_hex_need_path = false
      endtry
      continue
    endif

    try
      var payload = substitute(DecodeRemoteHex(field), '\r$', '', '')
      var fields = matchlist(payload, '^\(\d\+\):\(.*\)$')
      if !empty(fields) && RemotePathAllowed(s_remote_grep_hex_path)
        AddRemoteGrepMatch(id, {
          path: s_remote_grep_hex_path,
          lnum: str2nr(fields[1]), col: 0, col_end: 0,
          text: fields[2],
        })
      endif
    catch
      add(s_remote_stderr, 'invalid remote grep encoding: ' .. v:exception)
    endtry
    s_remote_grep_hex_path = ''
    s_remote_grep_hex_need_path = true
  endwhile
enddef

def OnRemoteStdout(id: number, _channel: channel, line: string)
  if id != s_remote_job_id || line ==# ''
    return
  endif
  if index(['files', 'gitfiles'], s_remote_job_kind) >= 0
    if line ==# 'SIMPLEFINDER_PATH_HEX'
      s_remote_path_format = 'hex'
      return
    elseif s_remote_path_format ==# 'hex'
      ConsumeRemotePathHex(line)
      return
    endif
  endif
  if s_remote_job_kind ==# 'files'
    var path = substitute(line, '^\./', '', '')
    if RemotePathAllowed(path)
      add(s_remote_stdout, path)
    endif
    return
  endif
  if s_remote_job_kind ==# 'gitfiles'
    var path = substitute(line, '^\./', '', '')
    if path !=# '' && path !~# '^\.git/'
      add(s_remote_stdout, path)
    endif
    return
  endif
  if s_remote_job_kind !=# 'grep'
    return
  endif
  if line ==# 'SIMPLEFINDER_RG_JSON'
    s_remote_grep_format = 'json'
    return
  elseif line ==# 'SIMPLEFINDER_GREP_HEX'
    s_remote_grep_format = 'grep_hex'
    return
  elseif line ==# 'SIMPLEFINDER_GREP'
    s_remote_grep_format = 'grep'
    return
  endif
  if s_remote_grep_format ==# 'grep_hex'
    ConsumeRemoteGrepHex(id, line)
    return
  endif
  if s_remote_grep_format ==# 'json'
    try
      var event = json_decode(line)
      if type(event) != v:t_dict || get(event, 'type', '') !=# 'match'
        return
      endif
      var data = get(event, 'data', {})
      var path = substitute(get(get(data, 'path', {}), 'text', ''), '^\./', '', '')
      if !RemotePathAllowed(path)
        return
      endif
      var text = substitute(get(get(data, 'lines', {}), 'text', ''), '\r\?\n$', '', '')
      var matches = get(data, 'submatches', [])
      var first = empty(matches) ? {} : matches[0]
      var spans = len(matches) > 64 || strlen(text) > 512 ? []
        : mapnew(matches, (_, m) => [m.start + 1, m.end + 1])
      AddRemoteGrepMatch(id, {
        path: path,
        lnum: CoerceNumber(get(data, 'line_number', 0), 0),
        col: CoerceNumber(get(first, 'start', 0), 0) + 1,
        col_end: CoerceNumber(get(first, 'end', 0), 0) + 1,
        spans: spans,
        text: text,
      })
    catch
      add(s_remote_stderr, 'invalid remote rg output: ' .. v:exception)
    endtry
    return
  endif
  var fields = matchlist(line, '^\(.\{-}\):\(\d\+\):\(.*\)$')
  if !empty(fields)
    var path = substitute(fields[1], '^\./', '', '')
    if RemotePathAllowed(path)
      AddRemoteGrepMatch(id, {
        path: path, lnum: str2nr(fields[2]), col: 0, col_end: 0,
        text: fields[3],
      })
    endif
  endif
enddef

def OnRemoteStderr(id: number, _channel: channel, line: string)
  if id == s_remote_job_id && line !=# ''
    var status = matchlist(line, '^SIMPLEFINDER_STATUS \(\d\+\)$')
    if !empty(status)
      var code = str2nr(status[1])
      # The portable grep wrapper may report an error from one find batch
      # before the outer hex pipeline exits successfully.  A later zero must
      # never erase that earlier failure.
      if s_remote_command_status < 0 || code != 0
        s_remote_command_status = code
      endif
      return
    endif
    add(s_remote_stderr, line)
    if len(s_remote_stderr) > 20
      remove(s_remote_stderr, 0)
    endif
  endif
enddef

def FilterRemoteFiles(query: string)
  var snap = SnapshotRemoteCursor()
  var matched = FuzzyFilterLocal(s_remote_file_cache.items, query)
  s_total = len(matched)
  var maximum = max([1, ConfigNumber('max_results', 200)])
  s_capped = len(matched) > maximum
  s_total_exact = true
  s_items = len(matched) > maximum ? matched[: maximum - 1] : matched
  s_loading = false
  s_error = ''
  s_current_id = 0
  RestoreRemoteCursor(snap[0], snap[1])
  PanelRender()
  RunPendingKey()
enddef

def FinishRemoteFiles(id: number, key: string)
  var seen: dict<bool> = {}
  var items: list<dict<any>> = []
  for path in sort(s_remote_stdout)
    if !has_key(seen, path)
      seen[path] = true
      add(items, {path: path})
    endif
  endfor
  s_remote_file_cache = {key: key, items: items}
  FilterRemoteFiles(FileSearchQuery())
enddef

def FinishRemoteGitFiles()
  var seen: dict<bool> = {}
  s_all_gitfiles = []
  for path in sort(s_remote_stdout)
    if !has_key(seen, path)
      seen[path] = true
      add(s_all_gitfiles, {path: path})
    endif
  endfor
  AssignItemIdentities(s_all_gitfiles)
  s_loading = false
  s_error = ''
  s_current_id = 0
  FilterGitFiles()
  RunPendingKey()
enddef

def OnRemoteExit(id: number, _job: job, status: number)
  if id != s_remote_job_id
    return
  endif
  CancelRemoteRender()
  var kind = s_remote_job_kind
  var key = s_remote_job_key
  var effective_status = status != 0 ? status
    : s_remote_command_status >= 0 ? s_remote_command_status : 0
  if !s_remote_cap_stopped
      && (s_remote_hex_pending !=# ''
        || (s_remote_grep_format ==# 'grep_hex' && !s_remote_grep_hex_need_path))
    add(s_remote_stderr, 'truncated remote encoded output')
    effective_status = effective_status == 0 ? 1 : effective_status
  endif
  s_remote_job = null_job
  s_remote_job_id = 0
  s_remote_job_kind = ''
  s_remote_job_key = ''
  s_elapsed_ms = empty(s_remote_started) ? 0
    : float2nr(reltimefloat(reltime(s_remote_started)) * 1000.0)
  if effective_status != 0 && !s_remote_cap_stopped
    s_pending_key = ''
    s_loading = false
    s_current_id = 0
    s_error = empty(s_remote_stderr)
      ? printf('remote %s exited with code %d', kind, effective_status)
      : s_remote_stderr[-1]
    PanelRender()
    return
  endif
  if kind ==# 'files'
    FinishRemoteFiles(id, key)
  elseif kind ==# 'gitfiles'
    FinishRemoteGitFiles()
  elseif kind ==# 'grep'
    FinalizeRemoteGrep()
    s_loading = false
    s_error = ''
    s_current_id = 0
    s_stream_id = 0
    PanelRender()
    RunPendingKey()
  endif
enddef

# A process may exit while stdout still has one final buffered line.  The hex
# encoder commonly emits exactly one line at EOF, so finishing from exit_cb
# alone can publish an empty cache and then discard that late line.  Vim's
# close_cb is ordered after all channel callbacks; wait for both signals.
def MaybeFinishRemoteJob(id: number)
  if id == s_remote_job_id && s_remote_exit_status >= 0 && s_remote_channel_closed
    OnRemoteExit(id, s_remote_job, s_remote_exit_status)
  endif
enddef

def OnRemoteProcessExit(id: number, _job: job, status: number)
  if id != s_remote_job_id
    return
  endif
  s_remote_exit_status = status
  MaybeFinishRemoteJob(id)
enddef

def OnRemoteChannelClosed(id: number, _channel: channel)
  if id != s_remote_job_id
    return
  endif
  s_remote_channel_closed = true
  MaybeFinishRemoteJob(id)
enddef

def StartRemoteJob(kind: string, id: number, key: string, script: string): bool
  var command = RemoteShellCommand(script)
  if empty(command)
    if RemoteSwitchInProgress()
      # SimpleRemote is between two connections and answers with no argv until
      # the next one is ready.  The search is not lost: SimpleRemoteConnected
      # re-dispatches whatever the panel is showing, so keep it on
      # `searching…` rather than flash an error the user cannot act on.
      s_loading = true
      s_error = ''
      PanelRender()
      return false
    endif
    if !empty(s_remote_workspace) && empty(ActiveRemoteWorkspace())
      # The switch this panel was following was abandoned or the workspace is
      # gone (see RemoteSwitchPending): there is no connection left to search
      # and none coming.  Drop the dead snapshot so the panel says so once and
      # the next search runs locally instead of waiting for ever.
      ClearRemoteCaches()
      s_remote_workspace = {}
      s_project_root = FindProjectRoot()
      s_loading = false
      s_current_id = 0
      s_error = 'remote workspace disconnected'
      PanelRender()
      return false
    endif
    s_loading = false
    s_current_id = 0
    s_error = 'SimpleRemote transport is unavailable'
    PanelRender()
    return false
  endif
  CancelRemoteJob()
  s_remote_job_id = id
  s_remote_job_kind = kind
  s_remote_job_key = key
  s_remote_stdout = []
  s_remote_stderr = []
  s_remote_started = reltime()
  s_remote_path_format = ''
  s_remote_grep_format = ''
  s_remote_hex_pending = ''
  s_remote_grep_hex_path = ''
  s_remote_grep_hex_need_path = true
  s_remote_command_status = -1
  s_remote_exit_status = -1
  s_remote_channel_closed = false
  s_remote_match_count = 0
  s_remote_cap_stopped = false
  s_remote_job = job_start(command, {
    in_io: 'null', out_io: 'pipe', err_io: 'pipe',
    out_mode: 'nl', err_mode: 'nl',
    out_cb: (channel, line) => OnRemoteStdout(id, channel, line),
    err_cb: (channel, line) => OnRemoteStderr(id, channel, line),
    exit_cb: (job, status) => OnRemoteProcessExit(id, job, status),
    close_cb: (channel) => OnRemoteChannelClosed(id, channel),
  })
  if job_status(s_remote_job) ==# 'fail'
    s_remote_job = null_job
    s_remote_job_id = 0
    s_remote_job_kind = ''
    s_loading = false
    s_current_id = 0
    s_error = 'could not start SimpleRemote search transport'
    PanelRender()
    return false
  endif
  return true
enddef

def SendRemoteFilesRequest(query: string)
  var key = RemoteFileKey('files')
  if get(s_remote_file_cache, 'key', '') ==# key
    if s_remote_job_id > 0
      CancelRemoteJob()
    endif
    FilterRemoteFiles(query)
    return
  endif
  if s_remote_job_id > 0 && s_remote_job_kind ==# 'files'
      && s_remote_job_key ==# key
    s_loading = true
    PanelRender()
    return
  endif
  var id = NextId()
  s_current_id = id
  s_loading = true
  s_error = ''
  PanelRender()
  StartRemoteJob('files', id, key, RemoteFileCommand())
enddef

def SendRemoteGrepRequest(pattern: string, force_regex: bool = false,
    case_query: string = '')
  if s_remote_job_id > 0
    CancelRemoteJob()
  endif
  var id = NextId()
  s_current_id = id
  s_stream_id = id
  s_items = []
  s_total = 0
  s_loading = true
  s_error = ''
  s_capped = false
  s_total_exact = true
  PanelRender()
  StartRemoteJob('grep', id, '',
    RemoteGrepCommand(pattern, force_regex, case_query))
enddef

def SendFilesRequest(query: string, may_start: bool = true)
  if !PathGlobsReady()
    return
  endif
  if RemoteTransportActive()
    SendRemoteFilesRequest(query)
    return
  endif
  if may_start ? !EnsureBackend() : !simplefinder#core#Ready()
    if !may_start
      s_loading = false
      s_error = 'local backend stopped before the refreshed search'
      PanelRender()
    endif
    return
  endif
  if AwaitNegotiation()
    return
  endif
  # Cancel previous
  if s_current_id > 0
    Send({type: 'cancel', id: s_current_id})
  endif
  var id = NextId()
  s_current_id = id
  s_local_search_root = resolve(s_project_root)
  s_loading = true
  s_error = ''
  PanelRender()
  Send({
    type: 'files',
    id: id,
    root: s_project_root,
    query: query,
    max: ConfigNumber('max_results', 200),
    hidden: s_hidden,
    no_ignore: s_no_ignore,
    include_globs: s_include_globs,
    exclude_globs: s_exclude_globs,
    threads: RequestThreads(),
  })
enddef

def SendGrepRequest(pattern: string, may_start: bool = true)
  if !PathGlobsReady()
    return
  endif
  if pattern ==# ''
    if RemoteTransportActive() && s_remote_job_id > 0
      CancelRemoteJob()
    elseif s_current_id > 0
      Send({type: 'cancel', id: s_current_id})
    endif
    s_current_id = 0
    s_items = []
    s_total = 0
    s_loading = false
    s_error = ''
    s_capped = false
    s_total_exact = true
    s_stream_id = 0
    s_elapsed_ms = 0
    PanelRender()
    return
  endif
  if RemoteTransportActive()
    SendRemoteGrepRequest(pattern)
    return
  endif
  if may_start ? !EnsureBackend() : !simplefinder#core#Ready()
    if !may_start
      s_loading = false
      s_error = 'local backend stopped before the refreshed search'
      PanelRender()
    endif
    return
  endif
  if AwaitNegotiation()
    return
  endif
  # Cancel previous
  if s_current_id > 0
    Send({type: 'cancel', id: s_current_id})
  endif
  var id = NextId()
  s_current_id = id
  s_local_search_root = resolve(s_project_root)
  s_loading = true
  s_error = ''
  PanelRender()
  # smart: case-insensitive unless the pattern contains an uppercase letter
  var eff_ignore_case = s_case_mode ==# 'ignore'
    || (s_case_mode ==# 'smart' && match(pattern, '\u') < 0)
  Send({
    type: 'grep',
    id: id,
    root: s_project_root,
    pattern: pattern,
    regex: s_regex,
    ignore_case: eff_ignore_case,
    max: ConfigNumber('max_results', 200),
    hidden: s_hidden,
    no_ignore: s_no_ignore,
    include_globs: s_include_globs,
    exclude_globs: s_exclude_globs,
    # Opting in per request rather than unconditionally keeps a daemon that
    # predates streaming on its single-reply path instead of relying on it to
    # ignore a field it has never heard of.
    stream: simplefinder#core#HasCap('stream'),
    file_cache: RequestFileCache(),
    threads: RequestThreads(),
  })
enddef

# =============================================================
# Multi-select & quickfix/location lists
# =============================================================

def ToggleMark(idx: number)
  if idx < 0 || idx >= len(s_items)
    return
  endif
  if s_mode !=# 'list'
    AssignItemIdentities(s_items)
  endif
  var item = s_items[idx]
  var key = ItemIdentity(item)
  if key ==# ''
    return
  endif
  if has_key(s_marked, key)
    remove(s_marked, key)
    if has_key(s_marked_items, key)
      remove(s_marked_items, key)
    endif
    filter(s_mark_order, (_, identity) => identity !=# key)
  else
    s_marked[key] = true
    s_marked_items[key] = deepcopy(Located(item))
    add(s_mark_order, key)
  endif
enddef

# Pick gives each list row a unique key before filtering. Even duplicates
# can be omitted independently without touching the source list or history.
def RefineResults(key: string)
  if key ==# "\<C-r>"
    if !empty(s_omit_history)
      var saved = remove(s_omit_history, -1)
      remove(s_omitted, saved.id)
      if saved.position >= 0
        s_marked[saved.id] = true
        s_marked_items[saved.id] = saved.item
        insert(s_mark_order, saved.id, min([len(s_mark_order), saved.position]))
      endif
      FilterList(saved.id)
    endif
    return
  endif
  if empty(s_items)
    return
  endif
  if key ==# "\<C-d>"
    var id = ItemIdentity(s_items[s_cursor_idx])
    var pos = index(s_mark_order, id)
    add(s_omit_history, {id: id, position: pos, item: get(s_marked_items, id, {})})
    if pos >= 0
      remove(s_mark_order, pos)
      remove(s_marked, id)
      remove(s_marked_items, id)
    endif
    s_omitted[id] = true
    remove(s_items, s_cursor_idx)
    s_total = len(s_items)
    s_cursor_idx = max([0, min([s_cursor_idx, s_total - 1])])
    s_preview_scroll = 0
  else
    # Toggle the entire filtered set in linear time. Preserve marks hidden
    # by other queries and the original order of already marked rows.
    var added = false
    for item in s_items
      var id = ItemIdentity(item)
      if !has_key(s_marked, id)
        s_marked[id] = true
        s_marked_items[id] = item
        add(s_mark_order, id)
        added = true
      endif
    endfor
    if !added
      for item in s_items
        var id = ItemIdentity(item)
        remove(s_marked, id)
        remove(s_marked_items, id)
      endfor
      filter(s_mark_order, (_, id) => has_key(s_marked, id))
    endif
  endif
  PanelRender()
enddef

# Resolve an item's path against the project root when relative.
def ResolvePath(item: dict<any>): string
  var path = get(item, 'path', '')
  if s_mode ==# 'buffers' || s_mode ==# 'recent'
    return get(item, 'full_path', path)
  endif
  if RemoteTransportActive()
      && index(['files', 'gitfiles', 'grep', 'igrep', 'symbols'], s_mode) >= 0
    if path =~# '^remote://'
      return path
    endif
    # Transport results are relative to the search directory.  A virtual
    # workspace opens them as remote:// buffers; a projection (sshfs) has the
    # same files under local_root, so they open as ordinary local files.
    if !empty(get(s_remote_workspace, 'local_root', ''))
      if path =~# '^/'
        return path
      endif
      return ProjectedSearchRoot(s_remote_workspace) .. '/' .. path
    endif
    var root = RemoteSearchRoot(s_remote_workspace)
    var absolute = path =~# '^/' ? path
      : (root ==# '/' ? '/' : root .. '/') .. substitute(path, '^/', '', '')
    return 'remote://' .. absolute
  endif
  if s_mode ==# 'gitfiles' && s_git_root !=# ''
    if path !=# '' && path[0] !=# '/' && path[0] !=# '~'
      return s_git_root .. '/' .. path
    endif
    return path
  endif
  if (s_mode ==# 'files' || s_mode ==# 'grep' || s_mode ==# 'igrep'
      || s_mode ==# 'symbols') && s_project_root !=# ''
    if path !=# '' && path[0] !=# '/' && path[0] !=# '~'
      return s_project_root .. '/' .. path
    endif
  endif
  return path
enddef

def SelectedRows(): list<dict<any>>
  var selected: list<dict<any>> = []
  if !empty(s_mark_order)
    for key in s_mark_order
      if has_key(s_marked_items, key)
        add(selected, s_marked_items[key])
      endif
    endfor
  else
    selected = s_items
  endif
  return selected
enddef

# A :badd result may still be unloaded. Check the listed buffer itself,
# including renames and further edits to an already modified buffer.
def BufferRowCurrent(item: dict<any>): bool
  var info = getbufinfo(item.bufnr)
  return !empty(info) && info[0].listed && info[0].name ==# item.full_path
    && info[0].changed == item.modified && info[0].changedtick == item.changedtick
    && getbufvar(item.bufnr, '&buftype') ==# (item.remote ? 'acwrite' : '')
enddef

# Providers with revision-sensitive positions (e.g. syntax trees) opt in by
# attaching the originating buffer's tick. This applies to saved marks and
# resumed pickers too, even if a different split edited the source meanwhile.
def PickLocationValid(item: dict<any>): bool
  if s_mode ==# 'buffers' && !BufferRowCurrent(item)
    s_notice = 'Buffer changed. Reopen the picker to refresh.'
    PanelRender()
    return false
  endif
  if s_mode !=# 'list'
    return true
  endif
  if has_key(s_list_hooks, 'Validate')
    var Validate = s_list_hooks.Validate
    var ok = false
    try
      ok = !!Validate(item)
    catch
      # A provider may have unloaded since the last picker session.
    endtry
    if !ok
      s_notice = 'Result expired. Reopen the picker to refresh.'
      PanelRender()
      return false
    endif
  endif
  if !has_key(item, 'changedtick')
    return true
  endif
  var buf = get(item, 'bufnr', 0)
  if type(buf) == v:t_number && buf > 0 && bufloaded(buf)
      && type(item.changedtick) == v:t_number && item.changedtick == getbufvar(buf, 'changedtick')
    return true
  endif
  s_notice = 'Buffer changed. Reopen the picker to refresh.'
  PanelRender()
  return false
enddef

# A resumed result picker can outlive the source list or its owning split.
# Compare only list metadata once per action, never once per selected item.
def CurrentResultSource(): bool
  if s_mode !=# 'list' || !has_key(s_list_hooks, '_result_source')
    return true
  endif
  var source = s_list_hooks._result_source
  if get(source, 'windows', false)
    if LocalProject() && win_id2win(source.owner) > 0 && winbufnr(source.owner) == source.buf
      return true
    endif
    s_notice = 'Source window changed. Reopen the picker to refresh.'
    PanelRender()
    return false
  endif
  if has_key(source, 'local_root')
    if CurrentLocalSource(source)
      return true
    endif
    s_notice = 'Project or source changed. Reopen the picker to refresh.'
    PanelRender()
    return false
  endif
  var fields = {id: 0, changedtick: 0}
  var active = source.owner > 0 ? getloclist(source.owner, fields) : getqflist(fields)
  if (source.owner == 0 || (source.owner == s_source_winid
      && win_id2win(source.owner) > 0 && winbufnr(source.owner) == source.buf))
      && source.state ==# active
    return true
  endif
  s_notice = 'Source list or window changed. Reopen the picker to refresh.'
  PanelRender()
  return false
enddef

# Keep one row per matching line. SimpleMulti understands the same zero-based
# byte spans as VimrcGrep and rechecks the complete line before selecting it.
# Rows with an incomplete search or ranges stay usable for navigation only.
def AddGrepRanges(entry: dict<any>, item: dict<any>)
  var spans: any = get(item, 'spans', [])
  if type(spans) != v:t_list || empty(spans) || len(spans) > 64
      || (empty(s_mark_order) && (s_capped || !s_total_exact))
    return
  endif
  var bytes = get(item, '_simplefinder_live_bytes', strlen(entry.text))
  if bytes > 4096
    return
  endif
  # Live buffer results carry an excerpt, sometimes with a leading ellipsis.
  # PickLocationValid already checked the buffer and changedtick.
  var text = has_key(item, '_simplefinder_live_bytes')
    ? get(getbufline(item.bufnr, item.lnum), 0, '') : entry.text
  if strlen(text) != bytes
    return
  endif
  var matches: list<list<number>> = []
  var previous = 1
  for span in spans
    if type(span) != v:t_list || len(span) != 2
        || type(span[0]) != v:t_number || type(span[1]) != v:t_number
        || span[0] < previous || span[0] >= span[1] || span[1] > bytes + 1
        || (empty(matches) && span[0] != entry.col)
      return
    endif
    add(matches, [span[0] - 1, span[1] - 1])
    previous = span[1]
  endfor
  entry.text = text
  entry.end_lnum = entry.lnum
  entry.end_col = matches[0][1] + 1
  entry.user_data = {vimrc_grep: true, line: text, matches: matches}
enddef

# Send marked items (or all items when none are marked) to quickfix, or to the
# location list owned by the exact window+buffer that launched the panel.
def SendToList(location: bool)
  if !CurrentResultSource()
    return
  endif
  var selected = SelectedRows()
  var selected_index = 1
  var qf: list<dict<any>> = []
  # Resolve conflicting names once, even for thousands of grep results.
  var conflicts: dict<bool> = {}
  if RemoteTransportActive() && empty(get(s_remote_workspace, 'local_root', ''))
    for info in getbufinfo({bufloaded: 1})
      if RemoteBufferConflict(info.bufnr, info.name)
        conflicts[info.name] = true
      endif
    endfor
  endif
  for original in selected
    var item = empty(s_mark_order) ? Located(original) : original
    if !PickLocationValid(item)
      return
    endif
    if !empty(conflicts) && has_key(conflicts, ResolvePath(item))
      s_notice = 'Remote file changed connection or path. List not updated.'
      PanelRender()
      return
    endif
    # Re-export diagnostic fields such as severity, end positions, module
    # and user_data verbatim. The display string is deliberately trimmed.
    if s_mode ==# 'list' && has_key(item, '_simplefinder_qf')
      if item._simplefinder_qf.bufnr > 0 && !bufexists(item._simplefinder_qf.bufnr)
        s_notice = 'Source buffer no longer exists. List not updated.'
        PanelRender()
        return
      endif
      if get(item, '_simplefinder_current', false)
        selected_index = len(qf) + 1
      endif
      add(qf, item._simplefinder_qf)
      continue
    endif
    if s_mode ==# 'list' && get(item, 'bufnr', 0) <= 0 && get(item, 'path', '') ==# ''
      s_notice = 'The selection contains actions without file locations.'
      PanelRender()
      return
    endif
    # Prefer the buffer number when the source recorded one.  An unnamed
    # buffer has no path at all, so a filename-only entry becomes bufnr 0 and
    # neither :cc nor <CR> in the list goes anywhere; AcceptItem already
    # resolves items this way round for exactly the same reason.
    var entry: dict<any> = {}
    var src_bufnr = get(item, 'bufnr', -1)
    if src_bufnr > 0 && bufexists(src_bufnr)
      entry.bufnr = src_bufnr
    else
      entry.filename = ResolvePath(item)
    endif
    if get(item, 'lnum', 0) > 0
      entry.lnum = item.lnum
      entry.col = max([1, get(item, 'col', 1)])
      entry.text = get(item, 'text', '')
      if s_mode ==# 'grep' || s_mode ==# 'igrep' || has_key(item, '_simplefinder_live_bytes')
        AddGrepRanges(entry, item)
      elseif s_mode ==# 'list'
        for field in ['type', 'nr', 'module', 'end_lnum', 'end_col', 'user_data']
          if has_key(item, field)
            entry[field] = field ==# 'user_data' ? deepcopy(item[field]) : item[field]
          endif
        endfor
      endif
    endif
    add(qf, entry)
  endfor
  if empty(qf)
    return
  endif

  var source = s_mode ==# 'list' ? get(s_list_hooks, '_result_source', {}) : {}
  var title = 'SimpleFinder ' .. (empty(source) ? s_mode : strtrans(strcharpart(s_list_title, 0, 160)))
    .. (s_query ==# '' ? '' : ': ' .. s_query)
  var spec: dict<any> = {nr: '$', title: title, items: qf}
  if !empty(source)
    spec.context = source.context
    spec.idx = selected_index
    # Vim keeps references to user_data and context. Copy the selected
    # graph together so later edits cannot mutate a resumed picker.
    spec = deepcopy(spec)
  endif
  var owner = s_source_winid
  var owner_buf = s_source_bufnr
  if location
    var source_info = getwininfo(s_source_winid)
    if len(source_info) != 1 || get(source_info[0], 'bufnr', -1) != s_source_bufnr
      s_notice = 'source window changed buffer; location list not updated'
      PanelRender()
      return
    endif
    if get(source_info[0], 'tabnr', -1) != tabpagenr()
      s_notice = 'source window is in another tab; location list not updated'
      PanelRender()
      return
    endif
    # setloclist() accepts a stable window ID, so no temporary win_gotoid()
    # can leak events or edit the wrong split.
    if setloclist(owner, [], ' ', spec) != 0
      s_notice = 'could not update source location list'
      PanelRender()
      return
    endif
  else
    if setqflist([], ' ', spec) != 0
      s_notice = 'could not update quickfix'
      PanelRender()
      return
    endif
  endif
  var fields = {id: 0, changedtick: 0}
  var published = location ? getloclist(owner, fields) : getqflist(fields)
  PanelClose()
  if exists('#User#SimpleResultsChanged')
    try
      silent doautocmd <nomodeline> User SimpleResultsChanged
    catch
      # The list is already published. A failing listener must not abort the export.
    endtry
  endif
  # A close hook or listener can change focus or publish a newer list.
  # Do not open an unrelated list in whichever window it left current.
  if location
    if win_getid() == owner && bufnr() == owner_buf && getloclist(owner, fields) ==# published
      lopen
    endif
  elseif getqflist(fields) ==# published
    copen
  endif
enddef

def BatchNotice(message: string)
  echohl WarningMsg
  echomsg '[SimpleFinder] ' .. message
  echohl None
enddef

# The transport result is a snapshot, not an instruction to edit the file.
# Validate all lines again after BufReadCmd, modelines and user autocmds.
def MatchesCurrent(rows: list<dict<any>>, buf: number): bool
  if !bufloaded(buf) || getbufvar(buf, '&readonly') || !getbufvar(buf, '&modifiable')
    return false
  endif
  # Live rows store excerpts. Recheck the buffer and revision, including
  # changes from BufEnter while opening the selection in its source split.
  if has_key(rows[0], '_simplefinder_live_bytes')
    return rows[0].bufnr == buf && getbufvar(buf, '&buftype') ==# ''
      && getbufvar(buf, 'changedtick') == rows[0].changedtick
  endif
  for row in rows
    if getbufline(buf, row.lnum) !=# [row.text]
      return false
    endif
  endfor
  return true
enddef

def ApplyGrepSelection(rows: list<dict<any>>, path: string)
  if (!has_key(rows[0], '_simplefinder_live_bytes') && LoadedBufferFor(path) != bufnr())
      || RemoteBufferConflict(bufnr(), path)
      || !MatchesCurrent(rows, bufnr())
    BatchNotice('Buffer changed or unavailable. Search again before selecting.')
    return
  endif
  var ranges: list<dict<any>> = []
  var seen: dict<bool> = {}
  for row in rows
    for [start, stop] in row.spans
      var key = $'{row.lnum}:{start}:{stop}'
      if !has_key(seen, key)
        ranges->add({lnum: row.lnum, col: start, length: stop - start})
        seen[key] = true
      endif
    endfor
  endfor
  if !simplemulti#SelectRanges(ranges)
    BatchNotice('Selection refused. Check for overlaps or the SimpleMulti limit.')
  else
    echo $'[SimpleFinder] Selected {len(ranges)} matches · :SimpleMultiReplace to edit'
  endif
enddef

def SelectGrepMatches()
  if !exists('*simplemulti#SelectRanges')
    BatchNotice('Install SimpleMulti with SelectRanges() to select matches.')
    return
  endif
  if s_debounce_timer > 0 || s_loading || s_error !=# ''
    BatchNotice('Wait for a completed search before selecting matches.')
    return
  endif
  var rows = SelectedRows()
  if empty(rows)
    return
  endif
  var marked = !empty(s_mark_order)
  if !marked && (s_capped || !s_total_exact)
    BatchNotice('Results are incomplete. Refine the search or mark specific rows.')
    return
  endif
  var target = marked ? rows[0] : s_items[s_cursor_idx]
  var live = has_key(target, '_simplefinder_live_bytes')
  var identity = live ? 'bufnr' : 'path'
  if !marked
    rows = filter(copy(rows), (_, row) => row[identity] ==# target[identity])
  endif
  for row in rows
    if row[identity] !=# target[identity]
      BatchNotice('Mark rows in one file at a time.')
      return
    endif
    if empty(get(row, 'spans', [])) || row.lnum < 1
      BatchNotice(live ? 'Cannot select empty matches or more than 64 matches per line.'
        : 'No complete ranges. Check long or empty matches, daemon version and remote rg.')
      return
    endif
    var line_bytes = get(row, '_simplefinder_live_bytes', strlen(row.text))
    for span in row.spans
      if type(span) != v:t_list || len(span) != 2 || type(span[0]) != v:t_number
          || type(span[1]) != v:t_number || span[0] < 1 || span[1] <= span[0]
          || span[1] > line_bytes + 1
        BatchNotice('Cannot select a missing or empty match.')
        return
      endif
    endfor
  endfor
  var buf = live ? target.bufnr : LoadedBufferFor(ResolvePath(target))
  if buf > 0 && !MatchesCurrent(rows, buf)
    BatchNotice('Buffer changed or unavailable. Search again before selecting.')
    return
  endif
  if win_id2win(s_source_winid) <= 0 || winbufnr(s_source_winid) != s_source_bufnr
    BatchNotice('Source window changed. Reopen the search.')
    return
  endif
  var split = !&hidden && buf != s_source_bufnr && getbufvar(s_source_bufnr, '&modified')
  AcceptItem(split ? 'split' : 'edit', buf > 0 ? extendnew(target, {bufnr: buf}) : target, rows)
enddef

def DeleteCurrentBuffer()
  if empty(s_items) || s_cursor_idx >= len(s_items)
    return
  endif
  var item = s_items[s_cursor_idx]
  if !PickLocationValid(item)
    return
  endif
  var bufnr = item.bufnr
  if item.modified
    s_notice = 'Unsaved changes. Save before deleting.'
    PanelRender()
    return
  endif
  try
    if ConfigFlag('terminal_ui', false) && exists('*g:VimrcCloseBuffer')
      var source = s_source_bufnr == bufnr && winbufnr(s_source_winid) == bufnr
      g:VimrcCloseBuffer(bufnr)
      # The source split survives a JVide close with a replacement buffer.
      if source && win_id2win(s_source_winid) > 0
        s_source_bufnr = winbufnr(s_source_winid)
      endif
    else
      execute 'bdelete ' .. bufnr
    endif
  catch /^Remote write pending/
    s_notice = 'Remote write pending. Close after acknowledgement.'
    PanelRender()
    return
  catch
    s_notice = 'Cannot delete buffer ' .. bufnr .. ' (unsaved changes?)'
    PanelRender()
    return
  endtry
  s_error = ''
  filter(s_all_buffers, (_, v) => v.bufnr != bufnr)
  FilterBuffers()
enddef

# =============================================================
# Mode entry points
# =============================================================

export def Files(query: string = '')
  PanelOpen('files', query)
  DispatchSearch()
enddef

export def Grep(pattern: string = '')
  var p = pattern
  if p ==# ''
    p = input('Grep: ')
    if p ==# ''
      return
    endif
  endif
  PanelOpen('grep', p)
  SendGrepRequest(p)
enddef

export def IGrep(initial: string = '')
  PanelOpen('igrep', initial)
  if initial !=# ''
    SendGrepRequest(initial)
  endif
enddef

export def GrepWord()
  var word = expand('<cword>')
  if word !=# ''
    PanelOpen('igrep', word)
    SendGrepRequest(word)
  endif
enddef

# Exclusive byte offset at which an inclusive selection ending on byte `col`
# stops.  `$` reports one past the last byte, and with 'selection' inclusive
# `col` addresses the *first* byte of the character under the cursor, so a
# naive `strpart(line, 0, col)` cuts multi-byte characters in half.
def SelectionEnd(line: string, col: number): number
  if &selection ==# 'exclusive'
    return col - 1
  endif
  if col > len(line)
    return len(line)
  endif
  return col - 1 + strlen(matchstr(line, '.', col - 1))
enddef

# Text of the region a Visual-mode invocation is really about.
#
# A `<Cmd>` mapping — the form the README and the help teach — runs while
# Visual mode is still active, and Vim only writes the '< and '> marks when
# the selection *ends*.  Inside the mapping those marks therefore still
# describe the previous selection (:help <Cmd>), which is why every grep
# searched one selection behind and the first of a session searched nothing.
# `v` (the anchor) and `.` (the cursor) hold the live region, so read those
# whenever a Visual (or Select) mode is actually current, and fall back to the
# marks for `:'<,'>SimpleFinderGrepVisual`, where no Visual mode is left.
def VisualRegionText(): string
  # mode() spells Select mode with s/S/<C-s>; the geometry is identical.
  var live = strpart(mode(), 0, 1)
  var kind = {s: 'v', S: 'V', ["\<C-s>"]: "\<C-v>"}->get(live, live)
  var start: list<number>
  var finish: list<number>
  if kind ==# 'v' || kind ==# 'V' || kind ==# "\<C-v>"
    start = getpos('v')
    finish = getpos('.')
  else
    kind = visualmode()
    start = getpos("'<")
    finish = getpos("'>")
  endif
  if start[1] <= 0 || finish[1] <= 0
    return ''
  endif
  # The cursor may sit at either end of the selection.
  if start[1] > finish[1] || (start[1] == finish[1] && start[2] > finish[2])
    [start, finish] = [finish, start]
  endif

  var lines = getline(start[1], finish[1])
  if empty(lines)
    return ''
  endif
  if kind ==# 'V'
    # Linewise: whole lines, whatever the columns happen to say.
  elseif kind ==# "\<C-v>"
    var left = min([start[2], finish[2]])
    var right = max([start[2], finish[2]])
    map(lines, (_, l) => strpart(l, left - 1, SelectionEnd(l, right) - left + 1))
  elseif len(lines) == 1
    lines[0] = strpart(lines[0], start[2] - 1,
      SelectionEnd(lines[0], finish[2]) - start[2] + 1)
  else
    lines[0] = strpart(lines[0], start[2] - 1)
    lines[-1] = strpart(lines[-1], 0, SelectionEnd(lines[-1], finish[2]))
  endif
  return join(lines, ' ')
enddef

export def GrepVisual()
  var text = VisualRegionText()
  if text !=# ''
    PanelOpen('igrep', text)
    SendGrepRequest(text)
  endif
enddef

# Re-open the panel exactly as it was last closed (mode, query, options).
export def Resume()
  if !s_has_session || s_mode ==# ''
    Files('')
    return
  endif
  var mode = s_mode
  var query = s_query
  if mode ==# 'buffers'
    Buffers(query)
    return
  endif
  if mode ==# 'recent'
    RecentFiles(query)
    return
  endif
  if mode ==# 'lines'
    Lines()
    SetQuery(query)
    FilterLines()
    return
  endif
  if mode ==# 'help'
    HelpTags()
    SetQuery(query)
    FilterHelp()
    return
  endif
  if mode ==# 'gitfiles'
    GitFiles(query)
    return
  endif
  if mode ==# 'list'
    var source = get(s_list_hooks, '_result_source', {})
    if get(source, 'windows', false)
      Windows(query)
      return
    endif
    if has_key(source, 'local_root')
      # Never resurrect a different project's locations or old source text.
      if get(source, 'related', false)
        Related(query, source)
      else
        Changes(query, source.local_root)
      endif
      return
    endif
    # A picker's rows were collected once by whoever called Pick(); resuming
    # re-opens that same collection rather than guessing how to gather it again.
    Pick(extendnew({title: s_list_title, items: s_list_all, key: s_list_key, query: query},
      s_list_hooks))
    return
  endif
  PanelOpen(mode, query, true)
  if mode ==# 'files' || mode ==# 'symbols' || query !=# ''
    DispatchSearch()
  endif
enddef

export def ProjectRoot(path: string = '')
  if path ==# ''
    echom '[SimpleFinder] root: ' .. FindProjectRoot()
    return
  endif
  var remote = ActiveRemoteWorkspace()
  if empty(remote) && RemoteSwitchInProgress()
    # Between two connections there is no workspace to re-root and no local
    # project either; pinning a local root now would outlive the switch.
    echohl WarningMsg
    echom '[SimpleFinder] SimpleRemote is switching workspaces; try again when it is connected'
    echohl None
    return
  endif
  if !empty(remote)
    var requested = substitute(path, '^remote://', '', '')
    var local_root = get(remote, 'local_root', '')
    if !empty(local_root) && exists('*g:SimpleRemoteRemotePath') == 1
      var Mapper = function('g:SimpleRemoteRemotePath')
      var mapped = call(Mapper, [fnamemodify(requested, ':p')])
      if !empty(mapped)
        requested = mapped
      endif
    endif
    if requested !~# '^/'
      requested = substitute(remote.root, '/\+$', '', '') .. '/'
        .. substitute(requested, '^/', '', '')
    endif
    if exists('*g:SimpleRemoteTreeSetRoot') != 1
      echohl ErrorMsg
      echom '[SimpleFinder] SimpleRemote root API is unavailable'
      echohl None
      return
    endif
    var SetRoot = function('g:SimpleRemoteTreeSetRoot')
    if call(SetRoot, [requested])
      if get(g:, 'simpleremote_sync_tree_root', 1) != 0
        # The workspace itself moves: SimpleRemote reconnects there and the
        # Connected event brings the finder along.
        echom '[SimpleFinder] remote root: ' .. requested
      else
        # Tree-root sync is off, so the workspace root stays where it is and
        # only the tree's view root moved.  Searches follow the view root as
        # long as it is inside the workspace, and say so, because "root: X"
        # would promise a workspace that was never asked for.
        var workspace = ActiveRemoteWorkspace()
        var search_root = RemoteSearchRoot(workspace)
        var wanted = substitute(simplify(requested), '/\+$', '', '')
        if search_root ==# (wanted ==# '' ? '/' : wanted)
          echom printf('[SimpleFinder] remote search root: %s (workspace root %s)',
            search_root, CleanRemoteRoot(workspace))
        else
          echohl WarningMsg
          echom printf('[SimpleFinder] %s is outside the workspace root %s; '
            .. 'searches stay in %s', requested, CleanRemoteRoot(workspace),
            search_root)
          echohl None
        endif
      endif
    endif
    return
  endif
  var root = fnamemodify(path, ':p')
  if !isdirectory(root)
    echohl ErrorMsg
    echom '[SimpleFinder] not a directory: ' .. path
    echohl None
    return
  endif
  g:simplefinder_root = substitute(root, '/$', '', '')
  echom '[SimpleFinder] root: ' .. g:simplefinder_root
enddef

# =============================================================
# Buffers (pure Vim9)
# =============================================================

var s_all_buffers: list<dict<any>> = []

# A SimpleRemote virtual file: the buffer is named by its remote:// URI and
# saves through a BufWriteCmd, which is what 'buftype' acwrite means.  Every
# other non-empty 'buftype' -- terminals, quickfix, scratch, prompts -- is
# not a file the finder can offer.
def IsRemoteFileBuffer(bufnr: number, name: string): bool
  return name =~# '^remote://' && getbufvar(bufnr, '&buftype') ==# 'acwrite'
enddef

export def Buffers(query: string = '')
  s_all_buffers = []
  for info in getbufinfo({buflisted: 1})
    if info.name ==# ''
      continue
    endif
    var remote = IsRemoteFileBuffer(info.bufnr, info.name)
    if !remote && getbufvar(info.bufnr, '&buftype') !=# ''
      continue
    endif
    add(s_all_buffers, {
      # A remote:// name is kept verbatim: it is not relative to anything
      # local, and it is what <CR> has to open.
      path: remote ? info.name : fnamemodify(info.name, ':~:.'),
      full_path: info.name,
      bufnr: info.bufnr,
      modified: info.changed,
      changedtick: info.changedtick,
      lastused: info.lastused,
      remote: remote,
    })
  endfor
  sort(s_all_buffers, (a, b) => b.lastused - a.lastused)
  AssignItemIdentities(s_all_buffers)
  PanelOpen('buffers', query)
  FilterBuffers()
enddef

def FilterBuffers()
  s_items = FuzzyFilterLocal(s_all_buffers, FileSearchQuery())
  s_total = len(s_items)
  ResetResultCursor()
  PanelRender()
enddef

# =============================================================
# Buffer lines (pure Vim9)
# =============================================================

var s_all_lines: list<dict<any>> = []

export def Lines()
  var src_buf = bufnr('%')
  var src_name = fnamemodify(bufname(src_buf), ':~:.')
  var mx = ConfigNumber('lines_max', 50000)
  s_all_lines = []
  var ln = 0
  for text in getline(1, '$')
    ln += 1
    if trim(text) ==# ''
      continue
    endif
    add(s_all_lines, {path: src_name, bufnr: src_buf, lnum: ln, text: text})
    if len(s_all_lines) >= mx
      break
    endif
  endfor
  AssignItemIdentities(s_all_lines)
  PanelOpen('lines')
  s_items = copy(s_all_lines)
  s_total = len(s_items)
  PanelRender()
enddef

def FilterLines()
  s_items = FuzzyFilterLocal(s_all_lines, s_query, 'text')
  s_total = len(s_items)
  s_cursor_idx = 0
  s_scroll_off = 0
  PanelRender()
enddef

# =============================================================
# Help tags (pure Vim9)
# =============================================================

var s_all_help: list<dict<any>> = []

export def HelpTags()
  s_all_help = []
  var seen: dict<bool> = {}
  for tagfile in globpath(&runtimepath, 'doc/tags', 0, 1)
    var lines: list<string> = []
    try
      lines = readfile(tagfile)
    catch
      continue
    endtry
    for tagline in lines
      var parts = split(tagline, "\t")
      if len(parts) >= 2 && !has_key(seen, parts[0])
        seen[parts[0]] = true
        add(s_all_help, {path: parts[0]})
      endif
    endfor
  endfor
  sort(s_all_help, (a, b) => a.path <# b.path ? -1 : a.path ==# b.path ? 0 : 1)
  AssignItemIdentities(s_all_help)
  PanelOpen('help')
  s_items = copy(s_all_help)
  s_total = len(s_items)
  PanelRender()
enddef

def FilterHelp()
  s_items = FuzzyFilterLocal(s_all_help, s_query)
  s_total = len(s_items)
  s_cursor_idx = 0
  s_scroll_off = 0
  PanelRender()
enddef

# Fuzzy-filter a local item list on `key`, attaching match positions
# (char indices) as `indices` for highlighting.
def FuzzyFilterLocal(all: list<dict<any>>, query: string, key = 'path'): list<dict<any>>
  if query ==# ''
    return FileSource() ? copy(all) : mapnew(all, (_, v) => extendnew(v, {indices: []}))
  endif
  var res = matchfuzzypos(all, query, {key: key})
  var out: list<dict<any>> = []
  var files = FileSource() && key ==# 'path'
  for pi in range(len(res[0]))
    var item = extendnew(res[0][pi], {indices: res[1][pi]})
    if files && item.path ==# query
      insert(out, item)
    else
      add(out, item)
    endif
  endfor
  return out
enddef

# =============================================================
# Symbols
#
# Project-wide definition search built on the grep the daemon already does.
# This deliberately has no language server or tags file behind it: SimpleFinder
# installs on its own, and a symbol search that only works once some other
# plugin is present is worse than one that always works. Matching definition
# lines by keyword is coarser than a real index, but it needs no setup, stays
# current with the file on disk, and searches 19k files in single-digit
# milliseconds.
# =============================================================

# filetype -> definition-introducing keywords. The regex is assembled from
# these, so adding a language is one entry.
var s_symbol_keywords: dict<list<string>> = {
  rust:       ['fn', 'struct', 'enum', 'trait', 'impl', 'type', 'const', 'static', 'macro_rules!', 'mod'],
  python:     ['def', 'class', 'async def'],
  javascript: ['function', 'class', 'const', 'let', 'var'],
  typescript: ['function', 'class', 'const', 'let', 'var', 'interface', 'type', 'enum'],
  javascriptreact: ['function', 'class', 'const', 'let', 'var'],
  typescriptreact: ['function', 'class', 'const', 'let', 'var', 'interface', 'type', 'enum'],
  go:         ['func', 'type', 'var', 'const'],
  c:          ['struct', 'enum', 'union', 'typedef', 'static', 'void', 'int', 'char', 'define'],
  cpp:        ['class', 'struct', 'enum', 'union', 'typedef', 'namespace', 'template', 'void', 'int', 'auto'],
  java:       ['class', 'interface', 'enum', 'void', 'public', 'private', 'protected', 'static'],
  ruby:       ['def', 'class', 'module'],
  lua:        ['function', 'local'],
  vim:        ['function', 'def', 'command', 'let', 'var', 'const'],
  sh:         ['function'],
  bash:       ['function'],
  zsh:        ['function'],
  haskell:    ['data', 'newtype', 'type', 'class', 'instance'],
  julia:      ['function', 'struct', 'macro', 'module', 'const'],
  php:        ['function', 'class', 'interface', 'trait'],
  cs:         ['class', 'interface', 'struct', 'enum', 'void', 'public', 'private'],
  kotlin:     ['fun', 'class', 'object', 'interface', 'val', 'var'],
  swift:      ['func', 'class', 'struct', 'enum', 'protocol', 'extension', 'let', 'var'],
  scala:      ['def', 'class', 'object', 'trait', 'val', 'var', 'type'],
}

# Used when the filetype is unknown, or deliberately, to search every language
# at once -- which is usually what you want in a polyglot repository.
def AllSymbolKeywords(): list<string>
  var seen: dict<bool> = {}
  var out: list<string> = []
  for [ft, words] in items(s_symbol_keywords)
    for w in words
      if !has_key(seen, w)
        seen[w] = true
        add(out, w)
      endif
    endfor
  endfor
  return out
enddef

# Resolved once, from the source buffer, before the panel opens. Reading
# &filetype later would see the panel's own buffer and silently fall back to
# every language at once.
var s_symbol_words: list<string> = []

def SymbolKeywordsFor(ft: string): list<string>
  var custom = get(g:, 'simplefinder_symbol_keywords', {})
  if type(custom) == v:t_dict && has_key(custom, ft) && type(custom[ft]) == v:t_list
    var valid = true
    for keyword in custom[ft]
      if type(keyword) != v:t_string || keyword ==# ''
        valid = false
        break
      endif
    endfor
    if valid
      return copy(custom[ft])
    endif
  endif
  if ConfigFlag('symbol_all_languages', false) || ft ==# ''
    return AllSymbolKeywords()
  endif
  return get(s_symbol_keywords, ft, AllSymbolKeywords())
enddef

# Escape the parts of a query that would otherwise be read as regex syntax.
# The keyword alternation around it is ours, so only the user's text is quoted.
def EscapeRegexLiteral(text: string): string
  return substitute(text, '[\\^$.*+?()\[\]{}|/]', '\\&', 'g')
enddef

def SymbolPattern(query: string): string
  var words = s_symbol_words
  if empty(words)
    return ''
  endif
  var alternation = join(mapnew(words, (_, w) => EscapeRegexLiteral(w)), '|')
  # A definition line: keyword, whitespace, then a name containing the query.
  # Leading (^|\s) keeps `fn` from matching inside another identifier.
  var name = query ==# '' ? '[A-Za-z_]' : '[A-Za-z0-9_]*' .. EscapeRegexLiteral(query)
  return '(^|[^A-Za-z0-9_])(' .. alternation .. ')[ \t]+[A-Za-z0-9_*&]*' .. name
enddef

def SendSymbolRequest(query: string, may_start: bool = true)
  if !PathGlobsReady()
    return
  endif
  var pattern = SymbolPattern(query)
  if pattern ==# ''
    s_error = 'no symbol keywords for this filetype'
    s_loading = false
    PanelRender()
    return
  endif
  if RemoteTransportActive()
    SendRemoteGrepRequest(pattern, true, query)
    return
  endif
  if may_start ? !EnsureBackend() : !simplefinder#core#Ready()
    if !may_start
      s_loading = false
      s_error = 'local backend stopped before the refreshed search'
      PanelRender()
    endif
    return
  endif
  if AwaitNegotiation()
    return
  endif
  if s_current_id > 0
    Send({type: 'cancel', id: s_current_id})
  endif
  var id = NextId()
  s_current_id = id
  s_local_search_root = resolve(s_project_root)
  s_loading = true
  s_error = ''
  PanelRender()
  # Always a regex, and always case-sensitive on the keyword half; smart-case
  # still applies to what the user typed.
  var eff_ignore_case = s_case_mode ==# 'ignore'
    || (s_case_mode ==# 'smart' && match(query, '\u') < 0 && query !=# '')
  Send({
    type: 'grep',
    id: id,
    root: s_project_root,
    pattern: pattern,
    regex: true,
    ignore_case: eff_ignore_case,
    max: ConfigNumber('max_results', 200),
    hidden: s_hidden,
    no_ignore: s_no_ignore,
    include_globs: s_include_globs,
    exclude_globs: s_exclude_globs,
    # A symbol search is a grep over the whole project, so it benefits from
    # partial batches — and from not re-walking the tree — exactly as much as
    # one the user typed.
    stream: simplefinder#core#HasCap('stream'),
    file_cache: RequestFileCache(),
    threads: RequestThreads(),
  })
enddef

export def Symbols(query: string = '')
  s_symbol_words = SymbolKeywordsFor(&filetype)
  PanelOpen('symbols', query)
  SendSymbolRequest(query)
enddef

# =============================================================
# Git files
#
# `git ls-files` is the fastest way to enumerate a large repository: it reads
# the index instead of walking the tree, and it already honours .gitignore,
# sparse checkouts and skip-worktree.  Untracked-but-not-ignored files are
# included so a newly created file is findable before it is staged.
# =============================================================

var s_all_gitfiles: list<dict<any>> = []
var s_git_root: string = ''

def GitRootFor(dir: string): string
  if !executable('git')
    return ''
  endif
  var out = systemlist(ShellJoin(['git', '-C', dir, 'rev-parse', '--show-toplevel']))
  if v:shell_error != 0 || empty(out)
    return ''
  endif
  return substitute(out[0], '[\r\n]\+$', '', '')
enddef

export def GitFiles(query: string = '')
  var remote = CurrentRemoteWorkspace()
  if RemoteTransportFor(remote)
    PanelOpen('gitfiles', query)
    s_git_root = RemoteSearchRoot(remote)
    var id = NextId()
    s_current_id = id
    s_loading = true
    s_error = ''
    PanelRender()
    StartRemoteJob('gitfiles', id, RemoteFileKey('gitfiles'),
      "printf '%s\n' SIMPLEFINDER_PATH_HEX; "
        .. RemoteHexStream('git ls-files -z --cached --others '
          .. '--exclude-standard --deduplicate'))
    return
  endif
  var start = expand('%:p:h')
  if start ==# '' || !isdirectory(start)
    start = getcwd()
  endif
  var root = GitRootFor(start)
  if root ==# ''
    echohl WarningMsg
    echom executable('git')
      ? '[SimpleFinder] not inside a git repository'
      : '[SimpleFinder] git is not installed'
    echohl None
    return
  endif
  s_git_root = root

  # -c core.quotepath=false keeps non-ASCII names readable instead of
  # \303\251-style escapes.  --exclude-standard applies the usual ignore
  # rules to the untracked half, and --deduplicate keeps merge conflicts from
  # listing the same path three times.
  var out = systemlist(ShellJoin([
    'git', '-c', 'core.quotepath=false', '-C', root,
    'ls-files', '--cached', '--others', '--exclude-standard', '--deduplicate',
  ]))
  if v:shell_error != 0
    echohl ErrorMsg
    echom '[SimpleFinder] git ls-files failed: ' .. join(out[0 : 2], ' ')
    echohl None
    return
  endif

  s_all_gitfiles = []
  for f in out
    if f !=# ''
      add(s_all_gitfiles, {path: f})
    endif
  endfor
  AssignItemIdentities(s_all_gitfiles)
  PanelOpen('gitfiles', query)
  FilterGitFiles()
enddef

def FilterGitFiles()
  s_items = FuzzyFilterLocal(s_all_gitfiles, FileSearchQuery())
  s_total = len(s_items)
  s_cursor_idx = 0
  s_scroll_off = 0
  PanelRender()
enddef

# =============================================================
# Recent files (pure Vim9)
# =============================================================

var s_all_recent: list<dict<any>> = []

export def RecentFiles(query: string = '')
  var combined: list<string> = copy(s_recent_files)
  for f in v:oldfiles
    # A remote:// entry has no local file to check; whether it is still there
    # is a question for the workspace it belongs to, answered when it opens.
    var fp = f =~# '^remote://' ? f : fnamemodify(f, ':p')
    if index(combined, fp) < 0 && (fp =~# '^remote://' || filereadable(fp))
      add(combined, fp)
    endif
  endfor
  # In a workspace, the files of that workspace are the ones being worked on:
  # they lead, in their own recency order, ahead of everything else.
  var remote = ActiveRemoteWorkspace()
  if !empty(remote)
    var root = CleanRemoteRoot(remote)
    var prefix = 'remote://' .. (root ==# '/' ? '/' : root .. '/')
    var inside = filter(copy(combined), (_, f) => stridx(f, prefix) == 0)
    if !empty(inside)
      combined = inside + filter(combined, (_, f) => stridx(f, prefix) != 0)
    endif
  endif
  var mx = ConfigNumber('recent_files_max', 100)
  # `list[: mx - 1]` is a Vim slice, not a Python one: at mx = 0 the end index
  # is -1, the *last* entry, so it keeps everything, and at mx = -1 it is -2,
  # which quietly drops the oldest entry every time.  A value below the floor
  # means "not trimmed", which is what the health report promises for it.
  if mx > 0 && len(combined) > mx
    combined = combined[: mx - 1]
  endif
  s_all_recent = mapnew(combined, (_, f) => ({path: fnamemodify(f, ':~:.'), full_path: f}))
  AssignItemIdentities(s_all_recent)
  PanelOpen('recent', query)
  FilterRecentFiles()
enddef

def FilterRecentFiles()
  s_items = FuzzyFilterLocal(s_all_recent, FileSearchQuery())
  s_total = len(s_items)
  ResetResultCursor()
  PanelRender()
enddef

def RecordRecentFile(f: string)
  filter(s_recent_files, (_, v) => v !=# f)
  insert(s_recent_files, f, 0)
  var mx = ConfigNumber('recent_files_max', 100)
  # Same slice, same reason as in RecentFiles(): below the floor the list is
  # kept whole rather than losing an entry per file visited.
  if mx > 0 && len(s_recent_files) > mx
    s_recent_files = s_recent_files[: mx - 1]
  endif
enddef

export def TrackRecentFile()
  var f = expand('%:p')
  if f ==# ''
    return
  endif
  if IsRemoteFileBuffer(bufnr('%'), f)
    RecordRecentFile(f)
    return
  endif
  if !filereadable(f) || &buftype !=# ''
    return
  endif
  RecordRecentFile(f)
enddef

# A remote:// buffer is filled asynchronously by SimpleRemote's BufReadCmd, so
# at its first BufEnter it is still an empty buffer with no 'buftype' and
# TrackRecentFile() passes it over.  SimpleRemote says when the fill landed;
# that is the moment the file was really visited.
def JumpToResult(lnum: number, col: number)
  cursor(lnum, max([1, col]))
  normal! zvzz
enddef

# A pending result is scoped to the destination window and is canceled if
# the user leaves it, even if they return before the file is ready.
export def CancelRemoteResultJump()
  unlet! w:simplefinder_remote_result_jump
enddef

def FinishRemoteResultJump(event: dict<any>)
  var jump = get(w:, 'simplefinder_remote_result_jump', {})
  if empty(jump) || get(event, 'bufnr', 0) != jump.buf
      || get(event, 'path', '') !=# strpart(jump.uri, 9)
    return
  endif
  CancelRemoteResultJump()
  var read_workspace = get(event, 'workspace', {})
  if bufnr() == jump.buf && bufname() ==# jump.uri
      && !&modified && getcurpos()[1 : 3] == jump.cursor
      && type(read_workspace) == v:t_dict
      && SameRemoteConnection(jump.workspace, read_workspace)
      && SameRemoteConnection(jump.workspace, ActiveRemoteWorkspace())
    JumpToResult(jump.lnum, jump.col)
    if !empty(get(jump, 'matches', []))
      ApplyGrepSelection(jump.matches, jump.uri)
    endif
  endif
enddef

export def OnRemoteBufferRead()
  var event = get(g:, 'simpleremote_event', {})
  if type(event) != v:t_dict
    return
  endif
  var buf = get(event, 'bufnr', 0)
  var name = type(buf) == v:t_number && buf > 0 && bufexists(buf) ? bufname(buf) : ''
  if name !~# '^remote://'
    var path = get(event, 'path', '')
    name = type(path) == v:t_string && path =~# '^/' ? 'remote://' .. path : ''
  endif
  if name ==# ''
    return
  endif
  FinishRemoteResultJump(event)
  RecordRecentFile(name)
enddef

# =============================================================
# Picker API and list sources
#
# Nine sources hardcoded into a nine-way switch is a plugin; one entry point
# that any of them could have been written against is something other people
# can build on.  A list source is a list of dicts: `display` is the row, and
# the field the fuzzy filter matches; the usual `path` / `bufnr` / `lnum` /
# `col` / `text` fields make that row a *location*, which is all that <CR>,
# the preview popup and the quickfix export need in order to work with no
# per-source code at all.  A source whose rows are not locations supplies its
# own Accept instead.
#
# The built-in marks, jumplist and quickfix sources below are written against
# this API rather than beside it, so it cannot quietly rot: they are as much a
# test of it as the tests are.
# =============================================================

var s_list_all: list<dict<any>> = []
var s_list_title: string = 'List'
var s_list_key: string = 'display'
# Vim reserves capital-initial names for funcref variables, which no `s_`
# prefix can satisfy, so the picker's callbacks live in a dict instead.
var s_list_hooks: dict<any> = {}

def AsString(value: any): string
  return type(value) == v:t_string ? value : ''
enddef

# spec:
#   title   string                 panel title                (default 'List')
#   items   list<dict<any>>        rows; see above
#   key     string                 which field to match on    (default 'display')
#   exact_key string               field of aliases to prefer on a full match
#   query   string                 initial filter             (default '')
#   initial_preview bool           start with preview open    (default: config)
#   hint    string                 optional one-line footer for picker keys
#   Accept  func(item, openmode)   what <CR> and friends do   (default: jump to
#                                  the item's location)
export def Pick(spec: dict<any>)
  var raw = get(spec, 'items', [])
  if type(raw) != v:t_list
    echohl ErrorMsg
    echom '[SimpleFinder] Pick(): items must be a list of dictionaries'
    echohl None
    return
  endif
  var exact_key = AsString(get(spec, 'exact_key', ''))
  var items: list<dict<any>> = []
  for entry in raw
    if type(entry) != v:t_dict
      continue
    endif
    var item: dict<any> = copy(entry)
    # `display` is optional for the common case where the row is a path or a
    # line of text and repeating it would be noise.
    var display = AsString(get(item, 'display', ''))
    if display ==# ''
      display = AsString(get(item, 'text', ''))
    endif
    if display ==# ''
      display = AsString(get(item, 'path', ''))
    endif
    item.display = display
    if type(get(item, 'preview_lines', 0)) == v:t_list
      item.preview_lines = copy(item.preview_lines)
    endif
    if exact_key !=# '' && type(get(item, exact_key, 0)) == v:t_list
      item[exact_key] = copy(item[exact_key])
    endif
    # A picker has one immutable collection per session. Its original index
    # follows the item through every fuzzy reorder, even for duplicate rows.
    # No need to serialize every path and long piece of text to build an id.
    item._simplefinder_mark_id = 'list/' .. len(items)
    add(items, item)
  endfor

  var title = AsString(get(spec, 'title', ''))
  s_list_title = title ==# '' ? 'List' : title
  var key = AsString(get(spec, 'key', ''))
  s_list_key = key ==# '' ? 'display' : key
  s_list_hooks = {}
  if has_key(spec, '_result_source')
    s_list_hooks._result_source = spec._result_source
  endif
  if exact_key !=# ''
    s_list_hooks.exact_key = exact_key
  endif
  if type(get(spec, 'initial_preview', 0)) == v:t_bool
    s_list_hooks.initial_preview = spec.initial_preview
  endif
  var hint = AsString(get(spec, 'hint', ''))
  if hint !=# ''
    s_list_hooks.hint = strtrans(hint)
  endif
  var Validate = get(spec, 'Validate', null_function)
  if type(Validate) == v:t_func && Validate != null_function
    s_list_hooks.Validate = Validate
  endif
  var Accept = get(spec, 'Accept', null_function)
  if type(Accept) == v:t_func && Accept != null_function
    s_list_hooks.Accept = Accept
  endif
  s_list_all = items

  PanelOpen('list', AsString(get(spec, 'query', '')))
  FilterList()
enddef

def FilterList(restore: string = '')
  s_items = s_query ==# '' ? copy(s_list_all) : FuzzyFilterLocal(s_list_all, s_query, s_list_key)
  if !empty(s_omitted)
    filter(s_items, (_, item) => !has_key(s_omitted, ItemIdentity(item)))
  endif
  # Keep Vim's scores and highlighted character offsets within both groups.
  # An exact action name wins even if a shorter binding or description
  # happens to contain that name earlier in its search field.
  if s_query !=# '' && has_key(s_list_hooks, 'exact_key')
    var exact: list<dict<any>> = []
    var rest: list<dict<any>> = []
    for item in s_items
      var names = get(item, s_list_hooks.exact_key, 0)
      if type(names) == v:t_list && index(names, s_query) >= 0
        add(exact, item)
      else
        add(rest, item)
      endif
    endfor
    s_items = extend(exact, rest)
  endif
  s_total = len(s_items)
  ResetResultCursor()
  if restore !=# ''
    s_preview_scroll = 0
    for i in range(len(s_items))
      if ItemIdentity(s_items[i]) ==# restore
        s_cursor_idx = i
        break
      endif
    endfor
  endif
  PanelRender()
enddef

# The line a location points at, when it is cheap to know: only a loaded
# buffer is read, because a mark list spanning fifty files would otherwise
# open fifty files to draw one panel.
def LocationText(buf: number, lnum: number): string
  if buf <= 0 || lnum <= 0 || !bufloaded(buf)
    return ''
  endif
  return trim(get(getbufline(buf, lnum), 0, ''))
enddef

def LocationLabel(buf: number, path: string): string
  if path !=# ''
    return fnamemodify(path, ':~:.')
  endif
  if buf > 0 && bufname(buf) !=# ''
    return fnamemodify(bufname(buf), ':~:.')
  endif
  return buf > 0 ? printf('[buffer %d]', buf) : '[no file]'
enddef

# ─────────────────── Marks ───────────────────

export def Marks()
  if !exists('*getmarklist')
    echohl WarningMsg
    echom '[SimpleFinder] this Vim has no getmarklist()'
    echohl None
    return
  endif
  var src = bufnr('%')
  var items: list<dict<any>> = []
  # Buffer-local marks first: they are about where you are, and the file-wide
  # ones are a different kind of answer to the same question.
  for entry in getmarklist(src) + getmarklist()
    var name = substitute(AsString(get(entry, 'mark', '')), "^'", '', '')
    # '. '^ '" '[ '] '< '> are cursor bookkeeping, not places anyone set.
    if name !~# '^[A-Za-z0-9]$'
      continue
    endif
    var pos = get(entry, 'pos', [0, 0, 0, 0])
    if type(pos) != v:t_list || len(pos) < 3 || pos[1] <= 0
      continue
    endif
    var buf = pos[0]
    var file = AsString(get(entry, 'file', ''))
    # No expand() on a file name, for the same reason the preview does not use
    # one: it is a wildcard, environment-variable, %/#-special and backtick
    # expander, so a mark on a file called `lit$HOME.txt` resolved to a path
    # that does not exist. On ~/ paths even fnamemodify(':p') expands
    # environment variables, so resolve the home prefix before calling it.
    var path = file ==# '' ? '' : stridx(file, '~/') == 0 ? $HOME .. file[1 : ] : fnamemodify(file, ':p')
    if buf <= 0 && path !=# ''
      buf = bufnr(path)
    endif
    var item: dict<any> = {lnum: pos[1], col: max([1, pos[2]])}
    if buf > 0 && bufexists(buf)
      item.bufnr = buf
    endif
    if path !=# ''
      item.path = path
    elseif buf > 0
      item.path = fnamemodify(bufname(buf), ':p')
    endif
    var text = LocationText(buf, pos[1])
    item.text = text
    item.display = printf('%-2s %s:%d  %s', name,
      LocationLabel(buf, AsString(get(item, 'path', ''))), pos[1], text)
    add(items, item)
  endfor
  Pick({title: 'Marks', items: items})
enddef

# ─────────────────── Jump list ───────────────────

export def Jumps()
  var jumps = getjumplist()[0]
  var items: list<dict<any>> = []
  # Newest first: the jump you want back to is nearly always a recent one.
  for entry in reverse(copy(jumps))
    var buf = get(entry, 'bufnr', 0)
    if buf <= 0 || !bufexists(buf)
      continue
    endif
    var lnum = get(entry, 'lnum', 0)
    var text = LocationText(buf, lnum)
    var name = bufname(buf)
    add(items, {
      bufnr: buf,
      path: name ==# '' ? '' : fnamemodify(name, ':p'),
      lnum: lnum,
      col: max([1, get(entry, 'col', 0) + 1]),
      text: text,
      display: printf('%s:%d  %s', LocationLabel(buf, ''), lnum, text),
    })
  endfor
  Pick({title: 'Jumps', items: items})
enddef

# Keep the hit visible even when the source is a long line of multibyte text.
# The search result itself always carries the original 1-based byte column.
def BufferMatchExcerpt(text: string, at: number): string
  var start = 0
  if at > 32
    var pos = at == strlen(text) ? strchars(text, true) : charidx(text, at)
    start = pos > 32 ? pos - 8 : 0
  endif
  return (start > 0 ? '…' : '') .. strtrans(strcharpart(text, start, 512, true))
enddef

# ─────────────────── Local file sources ───────────────────

def LocalProject(): bool
  return empty(get(g:, 'simpleremote_workspace', {}))
    && empty(get(g:, 'vimrc_remote_workspace', {}))
    && get(g:, 'simpleremote_status', '') !~# '^connecting '
    && !RemoteSwitchInProgress()
enddef

def LocalTextBuffer(buf: number): bool
  return bufloaded(buf) && buflisted(buf) && getbufvar(buf, '&buftype') ==# ''
    && bufname(buf) !~# '^\a[[:alnum:]+.-]*://' && !getbufvar(buf, '&binary')
    && !getbufvar(buf, 'vimrc_large_file', 0)
    && empty(getbufvar(buf, 'simpleremote_workspace_id', 0))
    && empty(getbufvar(buf, 'simpleremote_path', ''))
    && empty(getbufvar(buf, 'vimrc_remote', {}))
    && empty(getbufvar(buf, 'vimrc_remote_read', {}))
    && empty(getbufvar(buf, 'vimrc_remote_deferred', {}))
enddef

def BufferPath(buf: number): string
  var name = bufname(buf)
  return empty(name) ? '' : fnamemodify(name, ':p')
enddef

def LocalPath(buf: number): string
  var path = LocalTextBuffer(buf) ? BufferPath(buf) : ''
  return empty(path) ? '' : resolve(path)
enddef

def IsLocalList(): bool
  var source = get(s_list_hooks, '_result_source', {})
  return s_mode ==# 'list' && (has_key(source, 'local_root') || get(source, 'windows', false))
enddef

def CurrentLocalSource(source: dict<any>): bool
  return LocalProject() && win_id2win(source.owner) > 0 && winbufnr(source.owner) == source.buf
    && getcwd(source.owner) ==# source.cwd && ConfigString('root', '') ==# source.pinned
    && LocalPath(source.buf) ==# source.origin
enddef

def ValidChange(item: dict<any>): bool
  return LocalProject() && getbufvar(item.bufnr, 'changedtick', -1) == item.changedtick
    && LocalPath(item.bufnr) ==# item.path
enddef

def OpenChange(source: dict<any>, item: dict<any>, mode: string)
  if win_getid() != source.owner || !CurrentLocalSource(source) || !ValidChange(item)
    echo '[SimpleFinder] Edit position expired. Reopen the picker.'
    return
  endif
  if mode !=# 'edit'
    execute mode
  elseif source.buf != item.bufnr && !&hidden && &modified
    # Preserve a modified origin even with :set nohidden.
    split
  endif
  if bufnr() != item.bufnr
    execute 'buffer ' .. item.bufnr
  endif
  # User BufEnter hooks can redirect or change the target.
  if bufnr() == item.bufnr && ValidChange(item)
    JumpToResult(item.lnum, item.col)
  endif
enddef

# ─────────────────── Windows across tab pages ───────────────────

# A window number can be reused when closing the panel itself. Identify each
# view by ID, not by a tab number, a filename or even a buffer number.
def ValidWindow(item: dict<any>): bool
  return LocalProject() && winbufnr(item.winid) == item.bufnr && win_gettype(item.winid) ==# ''
    && LocalTextBuffer(item.bufnr) && BufferPath(item.bufnr) ==# item.path
    && getbufvar(item.bufnr, 'changedtick') == item.changedtick
    && getcurpos(item.winid)[1 : 2] == [item.lnum, item.col]
enddef

def OpenWindow(source: dict<any>, item: dict<any>, mode: string)
  # Closing the picker fires user hooks. Recheck before acting on their result.
  if win_getid() != source.owner || bufnr() != source.buf || !ValidWindow(item)
    echo '[SimpleFinder] Window changed. Reopen the picker.'
    return
  endif
  if mode ==# 'edit'
    win_gotoid(item.winid)
    return
  endif
  # :sbuffer with 'switchbuf' can silently reuse a split. An explicit split
  # must open a new view and leave every other cursor untouched.
  var existing = map(getwininfo(), (_, w) => w.winid)
  execute mode ==# 'tabedit' ? 'tab split' : mode
  var created = win_getid()
  if index(existing, created) >= 0 || bufnr() != source.buf || !ValidWindow(item)
    return
  endif
  if bufnr() != item.bufnr
    execute 'buffer ' .. item.bufnr
  endif
  if win_getid() == created && bufnr() == item.bufnr && ValidWindow(item)
    JumpToResult(item.lnum, item.col)
  endif
enddef

export def Windows(query: string = '')
  if !LocalProject()
    echo '[SimpleFinder] Window search requires a local session'
    return
  endif
  var owner = win_getid() == s_panel_winid ? s_source_winid : win_getid()
  var source = {owner: owner, buf: winbufnr(owner), windows: true, context: {simplefinder: 'windows'}}
  var rows: list<dict<any>> = []
  for w in getwininfo()
    var buf = w.bufnr
    if win_gettype(w.winid) !=# '' || !LocalTextBuffer(buf)
      continue
    endif
    var pos = getcurpos(w.winid)
    if pos[1] < 1
      continue
    endif
    var path = BufferPath(buf)
    var text = BufferMatchExcerpt(get(getbufline(buf, pos[1]), 0, ''), pos[2] - 1)
    var label = strtrans(LocationLabel(buf, path))
    var marker = (owner == w.winid ? '%' : '') .. (getbufvar(buf, '&modified') ? '+' : '')
    var display = printf('T%d W%d %-2s %s:%d:%d  %s', w.tabnr, w.winnr, marker, label, pos[1], pos[2], text)
    add(rows, {winid: w.winid, bufnr: buf, path: path, changedtick: getbufvar(buf, 'changedtick'),
      lnum: pos[1], col: pos[2], text: text, display: display})
  endfor
  if empty(rows)
    echo '[SimpleFinder] No local editing windows'
    return
  endif
  Pick({title: 'Windows', items: rows, query: query, _result_source: source,
    Validate: ValidWindow, Accept: function(OpenWindow, [source]),
    hint: 'Enter focus · ^V/^X split · ^T tab · ^Q/^L export'})
enddef

# ─────────────────── Recent edit positions ───────────────────

# Vim exposes locations in file-local edit order only. Group buffers by
# their last observed change, falling back to visit order for older entries.
export def Changes(query: string = '', previous_root: string = '')
  var origin = LocalProject() ? LocalPath(bufnr()) : ''
  if empty(origin)
    echo '[SimpleFinder] Edit positions require a local project file'
    return
  endif
  var root = fnamemodify(resolve(FindProjectRoot()), ':p')
  if stridx(origin, root) != 0 || (!empty(previous_root) && root !=# previous_root)
    echo '[SimpleFinder] Project changed. Open :SimpleFinderChanges in a project file.'
    return
  endif
  var source = {owner: win_getid(), buf: bufnr(), origin: origin, local_root: root,
    pinned: ConfigString('root', ''), cwd: getcwd(), context: {simplefinder: 'changes', root: root}}
  var buffers = getbufinfo({bufloaded: 1, buflisted: 1})
  for info in buffers
    info.rank = get(info.variables, 'simplefinder_edit_order', 0)
  endfor
  sort(buffers, (a, b) => a.rank == b.rank ? b.lastused - a.lastused : b.rank - a.rank)
  var rows: list<dict<any>> = []
  const limit = 1000
  for info in buffers
    var buf = info.bufnr
    var changes = get(getchangelist(buf), 0, [])
    if empty(changes)
      continue
    endif
    var path = LocalPath(buf)
    if empty(path) || stridx(path, root) != 0
      continue
    endif
    var label = strtrans(strpart(path, strlen(root)))
    var seen: dict<bool> = {}
    for pos in reverse(changes)
      if pos.lnum < 1 || pos.lnum > info.linecount
        continue
      endif
      var line = get(getbufline(buf, pos.lnum), 0, '')
      # A deletion can leave a mark past EOL or inside the bytes of a
      # replacement character. Expose the same column that cursor() can use.
      var offset = min([max([0, pos.col]), strlen(line) - 1])
      var col = empty(line) ? 1 : byteidx(line, charidx(line, offset)) + 1
      var key = pos.lnum .. ':' .. col
      if has_key(seen, key)
        continue
      endif
      seen[key] = true
      var text = BufferMatchExcerpt(line, col - 1)
      add(rows, {bufnr: buf, path: path, changedtick: info.changedtick,
        lnum: pos.lnum, col: col, text: text,
        display: printf('%s:%d:%d  %s', label, pos.lnum, col, text)})
      if len(rows) == limit
        break
      endif
    endfor
    if len(rows) == limit
      break
    endif
  endfor
  if empty(rows)
    echo '[SimpleFinder] No edit positions in loaded project files'
    return
  endif
  Pick({title: len(rows) == limit ? 'Edits (first 1000)' : 'Edits', items: rows, query: query,
    _result_source: source, Validate: ValidChange, Accept: function(OpenChange, [source]),
    hint: 'Tab mark · ^A all · ^D omit · ^R restore · ^Q quickfix · ^L locations'})
enddef

# ─────────────────── Related project files ───────────────────

# Strip a single conventional test affix, never the "test" in "contest".
def Family(path: string): dict<any>
  var stem = fnamemodify(path, ':t:r')
  var name = substitute(stem, '\m\c^\%(test\|spec\)[_.-]\|[_.-]\%(tests\=\|spec\)$', '', '')
  if name ==# stem
    name = substitute(stem, '\m\C^Test\ze[A-Z]\|\%(.\)\@<=\%(Tests\=\|Spec\)$', '', '')
  endif
  return {stem: tolower(empty(name) ? stem : name), ext: tolower(fnamemodify(path, ':e')),
    test: name !=# stem || path =~? '\m\%(^\|/\)\%(tests\=\|spec\|__tests__\)/'}
enddef

def RelatedRank(base: dict<any>, target: dict<any>, same_dir: bool): number
  const headers = ['h', 'hh', 'hpp', 'hxx']
  const impl = ['c', 'cc', 'cpp', 'cxx', 'm', 'mm']
  var pair = (index(headers, base.ext) >= 0 && index(impl, target.ext) >= 0)
    || (index(headers, target.ext) >= 0 && index(impl, base.ext) >= 0)
  var rank = base.test != target.test ? (base.ext ==# target.ext ? 0 : 2)
    : pair ? 1 : 3
  return rank * 2 + (same_dir ? 0 : 1)
enddef

def ValidRelated(item: dict<any>): bool
  if !LocalProject()
    return false
  endif
  if item.bufnr > 0
    return ValidChange(item)
  endif
  return getftype(item.path) ==# 'file' && resolve(item.path) ==# item.path
    && getfsize(item.path) == item.size && getftime(item.path) == item.mtime
    && !bufloaded(item.path) && filereadable(item.path)
enddef

def OpenRelated(source: dict<any>, item: dict<any>, mode: string)
  if win_getid() != source.owner || !CurrentLocalSource(source) || !ValidRelated(item)
    echo '[SimpleFinder] Related file expired. Reopen the picker.'
    return
  endif
  if mode !=# 'edit'
    execute mode
  elseif index(['', 'hide'], &bufhidden) < 0
    split
  endif
  if item.bufnr > 0
    execute 'hide buffer ' .. item.bufnr
  else
    execute 'hide edit ' .. fnameescape(item.path)
  endif
enddef

def AddRelated(scan: dict<any>, path: string, buf: number)
  var source = scan.source
  var root = source.local_root
  if stridx(path, root) != 0 || has_key(scan.seen, path) || path =~# '[[:cntrl:]]'
      || stridx(tolower(fnamemodify(path, ':t')), scan.base.stem) < 0
    return
  endif
  var rel = strpart(path, strlen(root))
  var other = Family(rel)
  if other.stem !=# scan.base.stem || resolve(path) !=# path
    return
  endif
  scan.seen[path] = true
  var item: dict<any> = {path: path, bufnr: buf, lnum: 1, col: 1, text: rel,
    display: rel, rank: RelatedRank(scan.base, other, fnamemodify(path, ':h') ==# scan.dir)}
  if buf > 0
    if LocalPath(buf) !=# path
      return
    endif
    item.changedtick = getbufvar(buf, 'changedtick')
  else
    item.size = getfsize(path)
    item.mtime = getftime(path)
    if !ValidRelated(item)
      return
    endif
  endif
  add(scan.rows, item)
enddef

# Only one local enumeration may own the panel. Cancel before signalling the
# child, since checking its status can deliver an exit callback synchronously.
var s_related: dict<any> = {}

def CancelRelated()
  if empty(s_related)
    return
  endif
  var scan = s_related
  s_related = {}
  s_loading = false
  if scan.timer >= 0
    timer_stop(scan.timer)
  endif
  if type(scan.job) == v:t_job && job_status(scan.job) ==# 'run'
    job_stop(scan.job, 'kill')
  endif
enddef

def FinishRelated(scan: dict<any>, reason: string = '')
  if scan isnot s_related || (empty(reason) && (!scan.closed || !has_key(scan, 'code')))
    return
  endif
  CancelRelated()
  if s_mode !=# 'list' || winbufnr(s_panel_winid) != s_panel_bufnr
      || get(s_list_hooks, '_result_source', {}) isnot scan.source
    return
  endif
  if !CurrentLocalSource(scan.source)
    s_pending_key = ''
    s_error = 'Project or source changed. Reopen the picker.'
    PanelRender()
    return
  endif
  if reason !=# '' || scan.code != 0
    s_list_title = 'Related (' .. (empty(reason) ? 'scan failed' : reason) .. ')'
    s_pending_key = ''
  endif
  sort(scan.rows, (a, b) => a.rank != b.rank ? a.rank - b.rank
    : a.path ==# b.path ? 0 : a.path <# b.path ? -1 : 1)
  for [i, item] in items(scan.rows)
    item._simplefinder_mark_id = 'list/' .. i
  endfor
  s_list_all = scan.rows
  FilterList()
  RunPendingKey()
enddef

# Join the incomplete tail across arbitrary UTF-8 chunk boundaries. Reject a
# whole block in one literal check before allocating thousands of path rows.
def CollectRelated(scan: dict<any>, chunk: string)
  if scan isnot s_related
    return
  endif
  scan.bytes += strlen(chunk)
  if scan.bytes > 4 * 1024 * 1024
    FinishRelated(scan, 'limited')
    return
  endif
  var data = scan.tail .. chunk
  var end = strridx(data, "\n") + 1
  scan.tail = strpart(data, end)
  if strlen(scan.tail) > 16384
    FinishRelated(scan, 'invalid path')
    return
  endif
  var block = strpart(data, 0, end)
  if stridx(tolower(block), scan.base.stem) < 0
    return
  endif
  for line in split(block, "\n")
    if stridx(tolower(line), scan.base.stem) < 0
      continue
    endif
    # rg with the explicit "." root prints ./relative paths. Git quotes
    # unusual names. Never interpret a line as a command, glob or absolute path.
    if scan.rg && stridx(line, './') != 0
      continue
    endif
    var rel = scan.rg ? strpart(line, 2) : line
    if !empty(rel) && rel[0] !=# '"' && rel[0] !=# '/' && index(split(rel, '/'), '..') < 0
      AddRelated(scan, scan.source.local_root .. rel, 0)
      if len(scan.rows) >= 256
        FinishRelated(scan, 'limited')
        return
      endif
    endif
  endfor
enddef

export def Related(query: string = '', previous: dict<any> = {})
  var origin = LocalProject() ? LocalPath(bufnr()) : ''
  if empty(origin)
    echo '[SimpleFinder] Related files require a local project file'
    return
  endif
  var root = fnamemodify(resolve(FindProjectRoot()), ':p')
  if root ==# '/' || stridx(origin, root) != 0
      || (!empty(previous) && (origin !=# previous.origin || root !=# previous.local_root))
    echo '[SimpleFinder] Project or file changed. Reopen :SimpleFinderRelated.'
    return
  endif
  var source = {owner: win_getid(), buf: bufnr(), origin: origin, local_root: root, related: true,
    pinned: ConfigString('root', ''), cwd: getcwd(), context: {simplefinder: 'related', root: root, origin: origin}}
  var scan: dict<any> = {source: source, dir: fnamemodify(origin, ':h'),
    base: Family(strpart(origin, strlen(root))), rows: [], seen: {}, bytes: 0,
    timer: -1, job: v:null, closed: false, tail: '', rg: executable('rg')}
  scan.seen[origin] = true
  for info in getbufinfo({bufloaded: 1})
    if !empty(info.name)
      AddRelated(scan, info.name, info.bufnr)
    endif
    if len(scan.rows) >= 256
      break
    endif
  endfor
  Pick({title: 'Related', items: [], query: query, _result_source: source,
    Validate: ValidRelated, Accept: function(OpenRelated, [source]),
    hint: 'Tab mark · ^A all · ^D omit · ^R restore · ^Q quickfix · ^L locations'})
  s_related = scan
  s_loading = true
  PanelRender()
  var argv = scan.rg ? ['rg', '--no-config', '--files', '--sort', 'path', '--', '.']
    : executable('git') ? ['git', '-c', 'core.quotepath=false', 'ls-files', '--cached', '--others', '--exclude-standard'] : []
  if len(scan.rows) >= 256 || empty(argv)
    FinishRelated(scan, empty(argv) ? 'loaded only' : 'limited')
    return
  endif
  scan.job = job_start(argv, {cwd: root, in_io: 'null', err_io: 'null', out_mode: 'raw',
    out_cb: (_, chunk) => CollectRelated(scan, chunk),
    close_cb: (_) => {
      scan.closed = true
      FinishRelated(scan)
    },
    exit_cb: (_, code) => {
      scan.code = code
      FinishRelated(scan)
    }})
  if job_status(scan.job) ==# 'fail'
    FinishRelated(scan, 'loaded only')
  elseif scan is s_related
    scan.timer = timer_start(5000, (_) => FinishRelated(scan, 'timeout'))
  endif
enddef

# Capture byte ranges while the original regex options and source window
# are active. A zero-width or overly dense row remains navigable, but cannot
# silently contribute an incomplete set of edits.
def BufferSpans(text: string, pattern: string, literal: bool): list<list<number>>
  var spans: list<list<number>> = []
  var offset = 0
  while offset <= strlen(text)
    var start: number
    var stop: number
    if literal
      start = stridx(text, pattern, offset)
      stop = start + strlen(pattern)
    else
      # Explicit count keeps ^ anchored to the original line on later hits.
      var hit = matchstrpos(text, pattern, offset, 1)
      start = hit[1]
      stop = hit[2]
    endif
    if start < 0
      break
    endif
    if start < offset || stop <= start || len(spans) >= 64
      return []
    endif
    add(spans, [start + 1, stop + 1])
    offset = stop
  endwhile
  return spans
enddef

# Read bounded batches of live text, including unnamed and unsaved buffers.
# No file I/O, daemon request or search-history mutation.
export def GrepBuffers(pattern: string, literal: bool = false)
  var rows: list<dict<any>> = []
  var scanned = 0
  try
    for info in getbufinfo({bufloaded: 1, buflisted: 1})
      var buf = info.bufnr
      if !buflisted(buf) || !bufloaded(buf) || getbufvar(buf, '&buftype') !=# ''
        continue
      endif
      var label = strtrans(LocationLabel(buf, ''))
      var first = 1
      while first <= info.linecount
        var lines = getbufline(buf, first, min([first + 255, info.linecount]))
        if empty(lines)
          break
        endif
        for text in lines
          scanned += strlen(text) + 1
          if scanned > 16 * 1024 * 1024 || first > 500000
            echo '[SimpleFinder] Buffer search too large. Use project grep or close buffers.'
            return
          endif
          var at = literal ? stridx(text, pattern) : match(text, pattern)
          if at >= 0
            if len(rows) >= 2000
              echo '[SimpleFinder] Over 2000 matching lines. Narrow the pattern.'
              return
            endif
            var excerpt = BufferMatchExcerpt(text, at)
            add(rows, {bufnr: buf, changedtick: info.changedtick, lnum: first, col: at + 1,
              _simplefinder_live_bytes: strlen(text), spans: BufferSpans(text, pattern, literal),
              text: excerpt, display: printf('%s:%d  %s', label, first, excerpt)})
          endif
          first += 1
        endfor
      endwhile
    endfor
  catch /^Vim/
    echo '[SimpleFinder] ' .. v:exception
    return
  endtry
  if empty(rows)
    echo '[SimpleFinder] No matching lines in loaded buffers'
    return
  endif
  Pick({title: 'Buffer matches', items: rows,
    hint: 'Tab mark · Ctrl-B select matches · Ctrl-Q quickfix · Ctrl-L locations'})
enddef

# ─────────────────── Quickfix and location lists ───────────────────

# Fuzzy-find inside a list you already have.  A 400-entry quickfix list from a
# project-wide grep is exactly the thing :cnext is bad at.
export def QuickfixList(location: bool = false, query: string = '')
  var win = win_getid() == s_panel_winid ? s_source_winid : win_getid()
  var fields = {items: 0, title: 0, id: 0, changedtick: 0, idx: 0, context: 0}
  # Nested metadata may change in place without advancing changedtick.
  var what = deepcopy(location ? getloclist(win, fields) : getqflist(fields))
  var items: list<dict<any>> = []
  for entry in get(what, 'items', [])
    var buf = get(entry, 'bufnr', 0)
    var lnum = get(entry, 'lnum', 0)
    var text = trim(AsString(get(entry, 'text', '')))
    var kind = toupper(entry.type)
    var labels = [get({E: 'error', W: 'warning', I: 'info', N: 'note', H: 'hint'}, kind, kind),
      entry.nr > 0 ? string(entry.nr) : '', entry.module]
    var tags = join(filter(labels, (_, field) => field !=# ''), ' ')
    var summary = strtrans((tags ==# '' ? '' : '[' .. tags .. '] ') .. text)
    var name = buf > 0 && bufexists(buf) ? bufname(buf) : ''
    var item: dict<any> = {
      lnum: lnum,
      col: max([1, get(entry, 'col', 0)]),
      text: text,
      _simplefinder_qf: entry,
      _simplefinder_current: len(items) + 1 == what.idx,
      display: lnum > 0
        ? printf('%s:%d  %s', strtrans(LocationLabel(buf, '')), lnum, summary)
        : summary,
    }
    if buf > 0 && bufexists(buf)
      item.bufnr = buf
    endif
    if name !=# ''
      item.path = fnamemodify(name, ':p')
    endif
    add(items, item)
  endfor
  var title = AsString(get(what, 'title', ''))
  Pick({
    title: (location ? 'Location list' : 'Quickfix') .. (title ==# '' ? '' : ': ' .. title),
    items: items, query: query,
    _result_source: {owner: location ? win : 0, buf: winbufnr(win),
      context: get(what, 'context', ''),
      state: {id: get(what, 'id', 0), changedtick: get(what, 'changedtick', 0)}},
    hint: 'Tab mark  ^A all  ^D hide  ^R undo  ^Q qf  ^L loc',
  })
enddef

# ─────────────────── SimpleRemote workspaces ───────────────────

# What one entry looks like in a workspace's own words: kind:target root,
# optionally its name, its projection and whether it is a profile.
def RemoteWorkspaceLabel(workspace: dict<any>, connected: bool): string
  var name = get(workspace, 'name', '')
  var root = get(workspace, 'root', '')
  var local_root = get(workspace, 'local_root', '')
  var label = (connected ? '* ' : '  ')
    .. (type(name) == v:t_string && name !=# '' ? name .. '  ' : '')
    .. get(workspace, 'kind', '?') .. ':' .. get(workspace, 'target', '?')
    .. ' ' .. (type(root) == v:t_string && root !=# '' ? root : '(choose a root)')
  if type(local_root) == v:t_string && local_root !=# ''
    label ..= ' -> ' .. local_root
  endif
  if get(workspace, 'source', '') ==# 'profile'
    label ..= ' (profile)'
  endif
  return label
enddef

def RemoteWorkspaceKey(workspace: dict<any>): string
  return json_encode([get(workspace, 'kind', ''), get(workspace, 'target', ''),
    substitute(get(workspace, 'root', ''), '/\+$', '', '')])
enddef

def AcceptRemoteWorkspace(item: dict<any>, _mode: string)
  if exists('*g:SimpleRemoteOpenWorkspace') != 1
    echohl WarningMsg
    echom '[SimpleFinder] SimpleRemote cannot open workspaces (g:SimpleRemoteOpenWorkspace missing)'
    echohl None
    return
  endif
  var Open = function('g:SimpleRemoteOpenWorkspace')
  call(Open, [get(item, 'workspace', {})])
enddef

# Recent SimpleRemote workspaces, then the configured profiles that are not
# already among them; <CR> connects.  The one connected now is marked, so the
# list doubles as "where am I".  Nothing here needs a workspace to be open --
# it is how you get to one.
export def RemoteWorkspaces()
  if exists('*g:SimpleRemoteRecentWorkspaces') != 1
      && exists('*g:SimpleRemoteProfiles') != 1
    echohl WarningMsg
    echom '[SimpleFinder] SimpleRemote is not installed (no workspace API)'
    echohl None
    return
  endif
  var candidates: list<dict<any>> = []
  if exists('*g:SimpleRemoteRecentWorkspaces') == 1
    var Recent = function('g:SimpleRemoteRecentWorkspaces')
    var recent = call(Recent, [])
    if type(recent) == v:t_list
      extend(candidates, recent)
    endif
  endif
  if exists('*g:SimpleRemoteProfiles') == 1
    var Profiles = function('g:SimpleRemoteProfiles')
    var profiles = call(Profiles, [])
    if type(profiles) == v:t_list
      extend(candidates, profiles)
    endif
  endif
  # The connection itself, not ActiveRemoteWorkspace(): the marker says what
  # SimpleRemote is connected to, whether or not the finder follows it.
  var active = get(g:, 'simpleremote_workspace', {})
  var active_key = type(active) == v:t_dict && !empty(active)
    ? RemoteWorkspaceKey(active) : ''
  var seen: dict<bool> = {}
  var items: list<dict<any>> = []
  for workspace in candidates
    if type(workspace) != v:t_dict || empty(get(workspace, 'kind', ''))
        || empty(get(workspace, 'target', ''))
      continue
    endif
    var key = RemoteWorkspaceKey(workspace)
    if has_key(seen, key)
      continue
    endif
    seen[key] = true
    var connected = active_key !=# '' && key ==# active_key
    add(items, {
      display: RemoteWorkspaceLabel(workspace, connected),
      workspace: workspace,
      connected: connected,
    })
  endfor
  if empty(items)
    echohl WarningMsg
    echom '[SimpleFinder] no recent SimpleRemote workspaces or profiles'
    echohl None
    return
  endif
  Pick({title: 'Remote workspaces', items: items, Accept: AcceptRemoteWorkspace})
enddef

# =============================================================
# Open item
# =============================================================

def EditorSplit(id: number): bool
  return win_id2win(id) > 0 && empty(win_gettype(id)) && !getwinvar(id, '&previewwindow')
    && !getwinvar(id, '&diff') && !getwinvar(id, '&cursorbind') && !getwinvar(id, '&scrollbind')
enddef

# Resolve the same visible window for the preview and for a normal open.
# Two splits of the same file can have completely different cursor rows.
def EditorFor(target: number): number
  if target == s_source_bufnr
    return s_source_winid
  endif
  for id in win_findbuf(target)
    if EditorSplit(id)
      return id
    endif
  endfor
  return 0
enddef

def BufferView(item: dict<any>): dict<number>
  if s_file_target.lnum > 0 || item.remote || !ConfigFlag('terminal_ui', false)
      || !LocalTextBuffer(item.bufnr) || !LocalSourceOwner() || !EditorSplit(s_source_winid)
      || !BufferRowCurrent(item)
    return {}
  endif
  return EditorPosition(item.bufnr)
enddef

def EditorPosition(target: number): dict<number>
  var id = EditorFor(target)
  if id > 0
    var pos = getcurpos(id)
    return {lnum: pos[1], col: pos[2]}
  endif
  if exists('*g:VimrcSavedBufferView')
    var view = g:VimrcSavedBufferView(s_source_winid, target)
    if !empty(view)
      return {lnum: view.lnum, col: view.col + 1}
    endif
  endif
  return {}
enddef

# An unqualified file pick follows the terminal file bar. Leave live views
# alone and only restore a saved view after actually replacing a buffer.
def SwitchBuffer(target: number, located: bool)
  var reuse = !located && FileSource() && ConfigFlag('terminal_ui', false)
    && win_getid() == s_source_winid && LocalSourceOwner() && EditorSplit(s_source_winid)
    && LocalTextBuffer(target)
  if reuse
    var id = EditorFor(target)
    if id > 0
      win_gotoid(id)
      return
    endif
  endif
  execute 'buffer ' .. target
  if reuse && win_getid() == s_source_winid && bufnr() == target && exists('*g:VimrcRestoreBufferView')
    g:VimrcRestoreBufferView()
  endif
enddef

def PreviewPickCurrent(pick: dict<any>, item: dict<any>): bool
  if !LocalSourceOwner() || !EditorSplit(s_source_winid) || !FileSource()
      || !empty(s_remote_workspace) || fnamemodify(ResolvePath(item), ':p') !=# pick.path
      || LoadedBufferFor(pick.path) != pick.buf
    return false
  endif
  if pick.buf > 0
    return LocalTextBuffer(pick.buf) && getbufvar(pick.buf, 'changedtick') == pick.tick
  endif
  if has_key(pick, 'origin')
    # The full preview normalizes empty files and preserves interior BOMs.
    return g:VimrcPreviewText(pick.path).lines ==# pick.disk
  endif
  # A same-size rewrite can leave the coarse disk-cache stamp intact.
  try
    return PreviewDiskFile(pick.path) && getfsize(pick.path) == pick.size
      && readfile(pick.path) ==# pick.disk
  catch
    return false
  endtry
enddef

def PreviewOpened(pick: dict<any>): bool
  if expand('%:p') !=# pick.path || !LocalTextBuffer(bufnr())
    return false
  endif
  # A BufEnter hook may change context while leaving the picked line intact.
  return pick.buf > 0 ? bufnr() == pick.buf && b:changedtick == pick.tick
    : line('$') == len(pick.disk) && getline(1, '$') ==# pick.disk
enddef

def AcceptItem(mode: string, chosen: dict<any> = {}, matches: list<dict<any>> = [],
    expanded: dict<any> = {})
  if empty(chosen) && (len(s_items) == 0 || s_cursor_idx >= len(s_items))
    return
  endif
  var item = empty(chosen) ? Located(s_items[s_cursor_idx]) : chosen
  var from_buffers = s_mode ==# 'buffers'
  if !CurrentResultSource() || !PickLocationValid(item)
    return
  endif

  var Place = get(expanded, 'Place', null_function)
  var pick = empty(chosen) ? s_preview_pick : get(expanded, 'pick', {})
  if !empty(pick)
    if !PreviewPickCurrent(pick, item)
      PreviewReset()
      s_preview_key = ''
      s_preview_cache = []
      s_notice = '文件已变化，请重新预览'
      PanelRender()
      return
    endif
    item = extendnew(item, {lnum: pick.lnum, col: pick.col})
  endif

  # Help tags open with :help instead of :edit.
  if s_mode ==# 'help'
    var tag = get(item, 'path', '')
    if ConfigFlag('close_on_select', true)
      PanelClose()
    elseif s_source_winid > 0 && win_id2win(s_source_winid) > 0
      win_gotoid(s_source_winid)
    endif
    try
      execute 'help ' .. fnameescape(tag)
    catch
      echohl WarningMsg | echomsg 'simplefinder: ' .. v:exception | echohl None
    endtry
    return
  endif

  var path = ResolvePath(item)
  var lnum = get(item, 'lnum', 0)
  var col = get(item, 'col', 0)
  if path =~# '^remote://' && RemoteBufferConflict(LoadedBufferFor(path), path)
    s_notice = 'Remote file changed connection or path. Check :SimpleRemoteBuffers.'
    PanelRender()
    return
  endif

  if ConfigFlag('close_on_select', true)
    PanelClose()
  elseif s_source_winid > 0 && win_id2win(s_source_winid) > 0
    win_gotoid(s_source_winid)
  endif

  # Restoring focus can run a BufEnter hook that invalidates this row.
  if !empty(expanded) && (!CanExpand() || expanded.owner != [win_getid(), bufnr(), b:changedtick]
      || (LoadedBufferFor(path) <= 0 && !PreviewDiskFile(path)))
    g:VimrcWarn('原窗口或文件已变化，请重新预览')
    return
  endif
  if (from_buffers && !BufferRowCurrent(item)) || (!empty(pick)
      && (win_getid() != s_source_winid || !PreviewPickCurrent(pick, item)))
    echohl WarningMsg | echomsg 'simplefinder: Buffer changed. Reopen the picker.' | echohl None
    return
  endif

  # A picker source may act on its own items -- that is what makes the API
  # worth having.  It runs after the panel has closed and focus is back in the
  # source window, so the callback sees the editing context the user chose from.
  if s_mode ==# 'list' && has_key(s_list_hooks, 'Accept')
    var Accept = s_list_hooks.Accept
    try
      Accept(item, mode)
    catch
      echohl WarningMsg | echomsg 'simplefinder: ' .. v:exception | echohl None
    endtry
    return
  endif
  if s_mode ==# 'list' && path ==# '' && get(item, 'bufnr', 0) <= 0
    # Nothing to open and nobody to tell: a display-only picker.
    return
  endif

  var remote = path =~# '^remote://' ? ActiveRemoteWorkspace() : {}
  # Open the same snapshot the preview used. In particular :edit on the
  # current file would reload it, dropping local options or refusing E37.
  var bufnr = get(item, 'bufnr', -1)
  if bufnr <= 0 && path !=# ''
    bufnr = LoadedBufferFor(path)
  endif
  if mode ==# 'tabedit' && (!empty(expanded) || !empty(pick)) && exists('*g:VimrcOpenFileTab')
    # TabEnter can hand control back to a different tab before :tabedit
    # loads the file. Never place a preview mark in an existing window.
    try
      g:VimrcOpenFileTab(fnamemodify(path, ':p'))
    catch
      g:VimrcWarn(v:exception)
      return
    endtry
  elseif bufnr > 0 && mode ==# 'edit'
    if bufnr != bufnr('%')
      SwitchBuffer(bufnr, lnum > 0 || Place != null_function)
    endif
  elseif bufnr > 0
    execute mode
    execute 'buffer ' .. bufnr
  else
    execute mode .. ' ' .. fnameescape(path)
  endif

  if !empty(pick) && !PreviewOpened(pick)
    echohl WarningMsg | echomsg 'simplefinder: 文件已变化，未移动光标' | echohl None
    return
  endif
  CancelRemoteResultJump()
  if Place != null_function
    Place()
  elseif lnum > 0
    if !empty(remote) && bufname() ==# path
        && !empty(get(b:, 'vimrc_remote_read', {}))
        && SameRemoteConnection(remote, ActiveRemoteWorkspace())
      w:simplefinder_remote_result_jump = {buf: bufnr(), uri: path,
        workspace: remote, cursor: getcurpos()[1 : 3], lnum: lnum, col: col, matches: matches}
    else
      JumpToResult(lnum, col)
      if !empty(matches)
        ApplyGrepSelection(matches, path)
      endif
    endif
  endif

  if s_panel_winid > 0 && win_id2win(s_panel_winid) > 0
    win_execute(s_panel_winid, 'normal! ' .. (s_cursor_idx - s_scroll_off + 4) .. 'G')
  endif
enddef

export def Reflow()
  if s_panel_winid > 0 && win_id2win(s_panel_winid) > 0
    PanelRender()
  endif
enddef

# The panel modes whose results come from the workspace, and so have to be
# re-fetched when it changes.  Buffers, recent files and the pickers read
# Vim's own state and are left alone.
const REMOTE_SEARCH_MODES: list<string> = ['files', 'grep', 'igrep', 'symbols', 'gitfiles']

def PanelSearchesRemote(): bool
  return s_panel_winid > 0 && !empty(getwininfo(s_panel_winid))
    && index(REMOTE_SEARCH_MODES, s_mode) >= 0
enddef

# Two snapshots of the same connection: same generation, same host, same
# root.  Everything cached from one is still true of the other.
#
# Workspace `id` is compared as text: SimpleRemote has used both a number and
# a quoted string for the same generation, and Vim9 `==` throws E1030 on
# that mix, which aborted OnRemoteWorkspace() mid-switch.
def SameRemoteId(left: dict<any>, right: dict<any>): bool
  if !has_key(left, 'id') || !has_key(right, 'id')
      || index([v:t_number, v:t_string], type(left.id)) < 0
      || index([v:t_number, v:t_string], type(right.id)) < 0
    return false
  endif
  var left_id = type(left.id) == v:t_string ? left.id : string(left.id)
  var right_id = type(right.id) == v:t_string ? right.id : string(right.id)
  return left_id ==# right_id
enddef

def SameRemoteConnection(left: dict<any>, right: dict<any>): bool
  return !empty(left) && !empty(right)
    && SameRemoteId(left, right)
    && get(left, 'kind', '') ==# get(right, 'kind', '')
    && get(left, 'target', '') ==# get(right, 'target', '')
    && CleanRemoteRoot(left) ==# CleanRemoteRoot(right)
enddef

def ClearRemoteCaches()
  s_remote_preview_epoch += 1
  s_remote_preview_path = ''
  s_remote_preview_cache = []
  s_remote_file_cache = {key: '', items: []}
enddef

def CancelActiveSearch()
  s_pending_key = ''
  CancelTreeRefresh()
  if s_remote_job_id > 0
    CancelRemoteJob()
  elseif s_current_id > 0 && simplefinder#core#IsRunning()
    Send({type: 'cancel', id: s_current_id})
  endif
  s_current_id = 0
enddef

# The Tree event describes a filesystem entry, not the target of a leaf
# symlink. For scope comparison resolve its parent, even after rename/delete.
def LocalMutationPath(value: any): string
  if type(value) != v:t_string || strlen(value) > 4096
    return ''
  endif
  var path: string = value
  if has('win32')
    path = substitute(path, '\\', '/', 'g')
  endif
  var components = split(path, '/')
  var absolute = has('win32') ? (path =~# '^\a:/' || path =~# '^//') : path =~# '^/'
  if !absolute || index(components, '.') >= 0 || index(components, '..') >= 0
      || path =~# '/$'
    return ''
  endif
  return path
enddef

def MutationComparisonPath(path: string): string
  var parent = resolve(fnamemodify(path, ':h'))
  return substitute(parent, '/\+$', '', '') .. '/' .. fnamemodify(path, ':t')
enddef

def PathsOverlap(left: string, right: string): bool
  var a = substitute(left, '/\+$', '', '')
  var b = substitute(right, '/\+$', '', '')
  if has('win32')
    a = tolower(substitute(a, '\\', '/', 'g'))
    b = tolower(substitute(b, '\\', '/', 'g'))
  endif
  return a ==# b || stridx(a, b .. '/') == 0 || stridx(b, a .. '/') == 0
enddef

def CancelTreeRefresh()
  if s_tree_refresh_timer > 0
    timer_stop(s_tree_refresh_timer)
    s_tree_refresh_timer = 0
  endif
enddef

def ScheduleTreeRefresh()
  if s_tree_refresh_timer > 0
    return
  endif
  var win = s_panel_winid
  var buf = s_panel_bufnr
  var root = s_project_root
  var mode = s_mode
  # Fixed window, not a trailing debounce. A slow async paste can still show
  # progress; steady transfer traffic cannot postpone refresh indefinitely.
  s_tree_refresh_timer = timer_start(30, (id) => {
    if s_tree_refresh_timer != id
      return
    endif
    s_tree_refresh_timer = 0
    if win == s_panel_winid && buf == s_panel_bufnr && winbufnr(win) == buf
        && root ==# s_project_root && mode ==# s_mode && empty(s_remote_workspace)
      DispatchSearch(false)
    endif
  })
  if s_tree_refresh_timer < 0
    s_tree_refresh_timer = 0
    DispatchSearch(false)
  endif
enddef

export def OnTreeMutation(event: string)
  # A notification is not authorization to start Finder or touch a remote
  # projection. An unnegotiated/older standalone daemon keeps its normal TTL.
  if !s_core_ready || !simplefinder#core#Negotiated()
      || !simplefinder#core#HasCap('invalidate_files')
      || !empty(s_remote_workspace)
    return
  endif
  var data: any = get(g:, 'simpletree_event', {})
  if type(data) != v:t_dict
    return
  endif
  var paths: list<string>
  if event ==# 'SimpleTreeFileRenamed'
    paths = [LocalMutationPath(get(data, 'old', '')), LocalMutationPath(get(data, 'new', ''))]
  elseif event ==# 'SimpleTreeFileCreated' || event ==# 'SimpleTreeFileDeleted'
    paths = [LocalMutationPath(get(data, 'path', ''))]
  elseif event ==# 'SimpleTreePathsChanged'
    # A transfer can change two entries without constituting a rename (for
    # example, when the destination is installed but source cleanup fails).
    # Keep the existing one-or-two-path wire contract, and reject the whole
    # event before sending anything if a member is invalid.
    var changed: any = get(data, 'paths', [])
    if type(changed) != v:t_list || empty(changed) || len(changed) > 2
      return
    endif
    paths = []
    for path in changed
      paths->add(LocalMutationPath(path))
    endfor
  else
    return
  endif
  if index(paths, '') >= 0
    return
  endif
  var publication: any = get(g:, 'simpleremote_workspace', {})
  if type(publication) != v:t_dict
    return
  endif
  var projected: any = get(publication, 'local_root', '')
  if type(projected) != v:t_string
      || (projected !=# '' && !empty(filter(copy(paths), (_, path) => PathsOverlap(projected, path))))
    return
  endif

  var comparisons = mapnew(paths, (_, path) => MutationComparisonPath(path))
  if projected !=# '' && event ==# 'SimpleTreePathsChanged'
      && !empty(filter(copy(comparisons), (_, path) => PathsOverlap(resolve(projected), path)))
    return
  endif
  var refresh = s_panel_winid > 0
    && winbufnr(s_panel_winid) == s_panel_bufnr
    && index(['files', 'grep', 'igrep', 'symbols'], s_mode) >= 0
    && s_project_root !=# ''
    && !empty(filter(comparisons, (_, path) =>
      PathsOverlap(s_project_root, path)
      || (s_local_search_root !=# '' && PathsOverlap(s_local_search_root, path))))
  if refresh
    RememberSourceView()
    # Retire the old local id before any I/O or rendering. Replies already
    # queued on the channel must not paint into the replacement search.
    var retired = s_current_id
    s_current_id = 0
    s_stream_id = 0
    if retired > 0
      Send({type: 'cancel', id: retired})
    endif
    if s_debounce_timer > 0
      timer_stop(s_debounce_timer)
      s_debounce_timer = 0
    endif
    s_items = []
    s_total = 0
    s_capped = false
    s_total_exact = true
    s_elapsed_ms = 0
    s_cursor_idx = 0
    s_scroll_off = 0
    s_loading = false
  endif
  # The daemon handles invalidation synchronously in the input loop. The
  # subsequent search on the same channel cannot run before that cache fence.
  var sent = Send({type: 'invalidate_files', id: NextId(), paths: paths})
  if refresh
    if sent
      if event ==# 'SimpleTreePathsChanged'
        ScheduleTreeRefresh()
      else
        DispatchSearch(false)
      endif
    else
      CancelTreeRefresh()
      s_error = 'local backend stopped before cache invalidation'
      PanelRender()
    endif
  endif
enddef

# Every SimpleRemote event the finder follows lands here; the event name in
# g:simpleremote_event says which.  Without it (an older SimpleRemote, or a
# test firing the autocommand by hand) the event is read as the plain
# connect/disconnect it used to be.
export def OnRemoteWorkspace()
  var payload = get(g:, 'simpleremote_event', {})
  if type(payload) != v:t_dict
    payload = {}
  endif
  var event = get(payload, 'event', '')
  # Local excerpts must disappear as soon as a remote session starts.
  if IsLocalList()
      && (event ==# 'SimpleRemoteConnecting' || event ==# 'SimpleRemoteConnected' || !LocalProject())
    if s_panel_winid > 0
      var focused = win_getid()
      if win_id2win(s_panel_winid) > 0 && winbufnr(s_panel_winid) != s_panel_bufnr
        s_panel_winid = 0  # The split now displays a different file.
      endif
      PanelClose()
      if win_id2win(focused) > 0
        win_gotoid(focused)
      endif
    endif
    # A hidden panel or a panel in another tab can still hold local excerpts.
    # Resume will gather fresh positions from the query and source metadata.
    s_list_all = []
    s_items = []
    if s_panel_bufnr > 0 && bufloaded(s_panel_bufnr) && getbufvar(s_panel_bufnr, '&buftype') ==# 'nofile'
      execute 'silent bwipeout ' .. s_panel_bufnr
      s_panel_bufnr = -1
    endif
  endif
  var previous = s_remote_workspace
  var current = ActiveRemoteWorkspace()
  if s_source_index >= 0 && !empty(current)
    # The remote transport may replace the project root. A disconnect must
    # never make that path available to a subsequent local Files search.
    s_source_index = -1
    s_source_views = {}
    RemoveSourceKeys()
    if s_panel_winid > 0 && winbufnr(s_panel_winid) == s_panel_bufnr && !PanelSearchesRemote()
      PanelRender()
    endif
  endif

  # A workspace switch is Disconnected(reason 'reconnect'), Connecting,
  # Connected, with g:simpleremote_workspace gone in between.  Read literally,
  # the first two say "no workspace" and the panel would announce a
  # disconnection that is really a root change in progress.  Keep the old
  # snapshot -- it still names the host, which is what the title shows -- and
  # keep the panel on `searching…` until Connected brings the new root.
  if event ==# 'SimpleRemoteConnecting'
      || (event ==# 'SimpleRemoteDisconnected'
        && get(payload, 'reason', '') ==# 'reconnect')
    if empty(previous) || !ConfigFlag('remote', true)
      # Nothing was being followed; a first connection is plain Connected.
      # And with the integration switched off at runtime, `previous` is a
      # snapshot from before it was switched off: following its replacement
      # would revive exactly the behaviour the user just turned off.
      return
    endif
    s_remote_switching = true
    ClearRemoteCaches()
    CancelActiveSearch()
    if PanelSearchesRemote()
      s_loading = true
      s_error = ''
      PanelRender()
    endif
    return
  endif
  s_remote_switching = false
  if empty(previous) && empty(current)
    # Nothing was followed and nothing is: an event about a workspace the
    # finder does not use (g:simplefinder_remote = 0, or a disconnect that
    # arrived twice) must not restart a local search.
    return
  endif

  # A projection coming up (mounting -> sshfs) or a view-only tree re-root
  # changes nothing a running search depends on: same host, same root, same
  # search directory, same engine.  Cancelling it only to start the very same
  # listing again would throw away the work in flight, so take the new
  # snapshot and let it finish; its paths are relative and resolve against
  # the new snapshot exactly as they would have against the old one.
  if SameRemoteConnection(previous, current)
      && RemoteSearchRoot(previous) ==# RemoteSearchRoot(current)
      && RemoteTransportFor(previous) == RemoteTransportFor(current)
    s_remote_workspace = current
    if PanelSearchesRemote()
      s_project_root = FindProjectRoot()
      PanelRender()
    endif
    return
  endif

  if !SameRemoteConnection(previous, current)
    ClearRemoteCaches()
  endif
  CancelActiveSearch()
  s_remote_workspace = current
  if !PanelSearchesRemote()
    return
  endif
  if empty(current) && !empty(previous)
    s_loading = false
    s_error = 'remote workspace disconnected'
    PanelRender()
    return
  endif
  s_project_root = FindProjectRoot()
  if s_mode ==# 'gitfiles'
    GitFiles(s_query)
  else
    DispatchSearch()
  endif
enddef
