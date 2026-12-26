vim9script

# ─────────────────────────────────────────────────────────
# simplecc autoload - Backend communication & LSP UI
# ─────────────────────────────────────────────────────────

# ═════════════════════════════════════════════════════════
# Backend (daemon) communication
#
# JVide supervises this service in autoload/jvide/core.vim with generation-guarded
# callbacks, exponential-backoff restarts, a crash-loop breaker and per-request
# timeouts.  This file keeps the LSP protocol and the UI.
# ═════════════════════════════════════════════════════════

var s_initialized: bool = false
var s_initializing: bool = false
var s_stopping: bool = false
var s_restart_pending: bool = false
var s_remote_restart_timer: number = 0
# The SimpleRemote workspace generation (g:simpleremote_workspace.id) the last
# `initialize` was sent for, or -1 for a local workspace.  SimpleRemote fires
# Connected/Disconnected around every workspace switch; this is what turns
# "an event arrived" into "the daemon is serving the wrong workspace" so the
# language servers are only restarted when that is actually the case.
var s_initialize_remote_id: number = -1
# The Python interpreter/LSP pair the last remote `initialize` was sent with.
# The runtime probe can finish after the daemon started; SimpleRemoteRuntimeReady
# only restarts anything when it would change this.
var s_initialize_python: dict<string> = {python: '', lsp: ''}
# Callbacks waiting for a remote:// buffer to be filled by SimpleRemote's
# asynchronous BufReadCmd:  bufnr (as string) -> [{Cb, timer}].  Dispatched by
# OnRemoteBufferRead() when User SimpleRemoteBufferRead names that buffer;
# the timer answers `false` when the read never completes, so a workspace edit
# waiting on it still replies to its server.
var s_remote_read_waiters: dict<list<dict<any>>> = {}
const REMOTE_READ_TIMEOUT_MS = 30000
var s_python_discovery_job: any = v:null
var s_python_discovery_lines: list<string> = []
var s_python_choices: list<dict<any>> = []
# Per-server crash-restart bookkeeping: name -> {count, last}
var s_server_restarts: dict<any> = {}
var s_initialize_id: number = 0
# Bumped every time a daemon becomes ready.  Deferred work scheduled against
# one daemon must not run against its replacement, which has already re-opened
# every buffer for itself.
var s_daemon_generation: number = 0
var s_next_id: number = 0
var s_root: string = ''
var s_julia_environment: string = ''
var s_log: list<string> = []
# Servers the user declined to install this session (avoids re-prompting)
var s_declined_installs: dict<bool> = {}
# What each running server advertised:  server -> feature -> bool.  Populated
# from the `serverStatus running` event; a daemon too old to send it leaves
# this empty, which ServerSupports() reads as "assume yes" so nothing that
# worked before starts refusing to run.
var s_server_caps: dict<dict<any>> = {}
# Which filetypes each running server was configured for:  server -> [ft].
# Populated from the same `serverStatus running` event.  This is what decides
# whether the buffer under the cursor has a server at all, which is a different
# question from what that server can do, and the one the native 'omnifunc' /
# 'tagfunc' / 'formatexpr' hooks have to answer before they claim a key.
var s_server_filetypes: dict<list<string>> = {}
var s_server_primary_filetypes: dict<list<string>> = {}
# Re-entrancy guard for the one synchronous wait in the plugin ('tagfunc').
var s_tagfunc_busy: bool = false
# This plugin's own directory, resolved while the script is sourced because
# <sfile> is not available inside a :def function.  :SimpleCCHealth compares
# the age of the daemon binary against the sources under it.
const s_plugin_root: string = expand('<sfile>:p:h:h:h')

# Diagnostics, keyed by resolved filesystem path and then by the server that
# published them:  path -> server -> items.
#
# Never key this by URI text.  Vim's PercentEncodePath() escapes everything
# outside A-Za-z0-9-._~/: while the daemon's `url` crate leaves
# @ ( ) + , ; = & ' ! $ * alone, so the two spellings of one file landed in two
# different buckets: signs still rendered (they resolve uri -> path -> bufnr)
# while every *query* answered "no diagnostics" for, say, any
# node_modules/@types/... file.
#
# The per-server level is what lets two servers for one filetype coexist.  A
# publishDiagnostics notification replaces that server's whole set for the
# file, so a flat list made the later publisher erase the earlier one.
var s_diagnostics: dict<dict<list<dict<any>>>> = {}
# Local project exports only include publications received while that
# particular buffer was loaded, at its current changedtick, per server.
var s_diag_published: dict<dict<dict<any>>> = {}
var s_diag_generation = 0
var s_diag_path_generation: dict<number> = {}
# Keep only the most recent bounded view; never retain one entry per buffer.
var s_diag_snapshot_key: list<any> = []
var s_diag_snapshot: dict<any> = {items: [], total: 0}
# Document versions
var s_doc_versions: dict<number> = {}
# Last Vim changedtick known to have been queued to the daemon
var s_doc_changedticks: dict<number> = {}
# Change timer for debouncing
# One document-change debounce timer per buffer.  A single global timer meant
# that switching buffers inside g:simplecc_change_delay cancelled the pending
# flush for the buffer being left and re-aimed it at the buffer being entered:
# the server kept answering from the pre-edit text of the file you had just
# typed in, until you edited it again.  bufnr -> timer id.
var s_change_timers: dict<number> = {}
# Completion timer
var s_comp_timer: number = 0
# Completion state
var s_comp_id: number = 0
var s_comp_generation: number = 0
var s_comp_requesting: bool = false
var s_comp_bufnr: number = -1
var s_comp_changedtick: number = -1
var s_comp_line: number = -1
var s_comp_col: number = -1
var s_comp_start_col: number = 0
var s_comp_original_line: string = ''
# Whether the last reply carried a `preselect` item, which decides whether the
# menu keeps `noselect`.
var s_comp_preselect: bool = false
# Only our own complete() session can opt into non-inserting navigation.
var s_comp_browse: bool = false
var s_comp_closed_at: list<number> = []
var s_comp_preview: dict<dict<any>> = {}
# complete()'s `equal` item field, without which an item whose filterText
# differs from its inserted word cannot survive Vim's own prefix filter.
var s_complete_has_equal: bool = has('patch-9.0.1051')
# Completion item resolve debounce / stale-response protection
var s_comp_resolve_timer: number = 0
# Resolve requests can finish in any order during pointer and wheel travel.
# Keep IDs within this menu only. A server may reuse item indices next time.
var s_comp_resolve_pending: dict<string> = {}
var s_comp_resolve_key: string = ''
var s_comp_resolve_requested: dict<bool> = {}
var s_comp_resolved_items: dict<dict<any>> = {}
# Signature help popup
var s_sig_popup: number = 0
# Hover popup
var s_hover_popup: number = 0
# Only the newest request of each kind is retained. Replies belong to the
# source snapshot, never to whichever window happens to be current later.
var s_popup_requests: dict<dict<any>> = {}
var s_closing_documentation_popup: bool = false
# Diagnostics float popup
var s_diag_popup: number = 0
# Progress tracking
var s_progress_tokens: dict<dict<any>> = {}
var s_spinner_timer: number = 0
var s_spinner_idx: number = 0
var s_spinner_frames: list<string> = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏']
# Semantic tokens auto state
var s_semtok_timer: number = 0
var s_semtok_has_full: dict<bool> = {}
var s_semtok_modifier_cache: dict<bool> = {}
# Workspace symbol live search state
var s_ws_input: string = ''
var s_ws_popup: number = 0
var s_ws_source: dict<any> = {}
var s_ws_id: number = 0
var s_ws_timer: number = 0
var s_ws_results: list<dict<any>> = []
var s_ws_selected: number = 0
# Code-lens indices belong to one daemon reply, never to the current buffer
# at execution time. Keep that reply's document and generation with its items.
var s_code_lens_cache: dict<any> = {}
# Snippet state
var s_snippet_active: bool = false
var s_snippet_tabstops: list<dict<any>> = []
var s_snippet_idx: number = -1
# Line and starting column of the active (single-line) snippet, used to detect
# when the cursor has wandered out of the snippet so it can be auto-finished.
var s_snippet_lnum: number = 0
var s_snippet_start_col: number = 0
# Incremental sync state
var s_pending_changes: dict<list<dict<any>>> = {}
var s_listener_ids: dict<number> = {}
# Pending request context for buffer-targeted async replies, keyed by request
# id.  {bufnr, changedtick} is recorded at send time so a reply that arrives
# after the user switched buffers (or kept editing) is never rendered into the
# wrong buffer. Inlay hints retain the newest request per buffer; features
# with a single daemon-side execution cache retain only their newest request.
var s_inlay_requests: dict<dict<any>> = {}
var s_semtok_requests: dict<dict<any>> = {}
var s_codelens_requests: dict<dict<any>> = {}
var s_codelens_executions: dict<dict<any>> = {}
const MAX_CODE_LENS_EXECUTIONS = 16
var s_dochl_requests: dict<dict<any>> = {}
var s_format_requests: dict<dict<any>> = {}
var s_action_requests: dict<dict<any>> = {}
var s_action_popup = 0
var s_save_pipeline = false
var s_action_identity = false
var s_file_rename = false
var s_action_executions: dict<dict<any>> = {}
# Window/buffer context for asynchronous location requests.  LSP replies can
# arrive after the user has moved to another split, so navigation must not use
# whichever window happens to be current when the reply is handled.
var s_navigation_contexts: dict<dict<any>> = {}
# Per-buffer keyword cache for buffer-word completion: bufnr (as string) ->
# {tick: changedtick at scan time, words: unique keyword list}
var s_bufword_cache: dict<dict<any>> = {}
# Signature help auto-trigger state
var s_sig_timer: number = 0
var s_sig_depth: number = 0

def NextId(): number
  s_next_id += 1
  return s_next_id
enddef

# g: options that are delays or counts.  A string, a bool or a float used to
# throw E1013/E1030 out of timer_start() / max() on the first keystroke; 0 is
# a legal delay ("next event loop") and must not fall through to the default.
def ConfNumber(name: string, default_val: number, minimum: number = 0): number
  var value = get(g:, name, default_val)
  if type(value) != v:t_number
    return default_val
  endif
  return max([minimum, value])
enddef

def Log(msg: string)
  add(s_log, strftime('%H:%M:%S') .. ' ' .. msg)
  if len(s_log) > 500
    s_log = s_log[-300 :]
  endif
enddef

export def ShowLog()
  new
  setlocal buftype=nofile bufhidden=wipe noswapfile
  setline(1, s_log)
  setlocal nomodifiable
  normal! G
enddef

# The supervisor owns process lookup and liveness.  Configure it lazily and
# exactly once per option read, so a g: value set after the plugin loaded still
# takes effect on the next start.
def SetupCore()
  simplecc#core#Setup({
    name: 'SimpleCC',
    path_var: 'simplecc_daemon_path',
    codec: 'json',
    auto_restart: get(g:, 'simplecc_auto_restart', 1) ? true : false,
    max_restarts: max([1, ConfNumber('simplecc_max_restarts', 5, 1)]),
    request_timeout_ms: ConfNumber('simplecc_request_timeout', 30000, 0),
    OnEvent: OnBackendEvent,
    OnStderr: (line: string) => Log('stderr: ' .. line),
    OnReady: OnDaemonReady,
    OnExit: OnDaemonExit,
  })
enddef

def FindBackend(): string
  SetupCore()
  return simplecc#core#FindExe()
enddef

def IsRunning(): bool
  return simplecc#core#IsRunning()
enddef

# Stop debounce/UI timers so no straggling callback fires against a dead
# daemon or a wiped buffer.  With closing_bufnr >= 0 only the timers whose
# pending callback targets that buffer (the debounced current-buffer work) are
# stopped; with the default -1 everything is stopped (daemon exit / Stop).
def StopFeatureTimers(closing_bufnr: number = -1)
  # Change timers are per buffer, so they are cancelled by buffer rather than
  # by "is this the current one".
  if closing_bufnr < 0
    for id in values(s_change_timers)
      timer_stop(id)
    endfor
    s_change_timers = {}
  else
    CancelChangeTimer(closing_bufnr)
  endif
  if closing_bufnr < 0 || closing_bufnr == bufnr('%')
    if s_inlay_timer > 0
      timer_stop(s_inlay_timer)
      s_inlay_timer = 0
    endif
    if s_semtok_timer > 0
      timer_stop(s_semtok_timer)
      s_semtok_timer = 0
    endif
    if s_sig_timer > 0
      timer_stop(s_sig_timer)
      s_sig_timer = 0
    endif
  endif
  if closing_bufnr < 0 || get(s_ws_source, 'bufnr', -1) == closing_bufnr
    CloseWsSearch()
  endif
  if closing_bufnr < 0
    if s_spinner_timer > 0
      timer_stop(s_spinner_timer)
      s_spinner_timer = 0
    endif
  endif
enddef

# The supervisor calls this for every daemon exit, expected or not, and tells
# us whether it has already scheduled a backoff restart.  Everything derived
# from the dead daemon has to go: an in-flight reply context now refers to a
# request nobody will ever answer.
def OnDaemonExit(code: number, restarting: bool)
  s_daemon_generation += 1
  var manual_restart = s_restart_pending
  s_restart_pending = false
  s_initialized = false
  s_initializing = false
  s_stopping = false
  s_initialize_id = 0
  s_navigation_contexts = {}
  s_server_caps = {}
  s_server_filetypes = {}
  s_server_primary_filetypes = {}
  s_popup_requests = {}
  s_inlay_requests = {}
  s_semtok_requests = {}
  s_codelens_requests = {}
  ClearDecorationCaches()
  s_dochl_requests = {}
  s_format_requests = {}
  s_action_requests = {}
  s_action_identity = false
  s_file_rename = false
  s_action_executions = {}
  CloseActionMenu()
  # The replacement daemon has no open documents; the replay in the
  # `initialized` handler is what re-opens them, and a stale pending delta is
  # expressed against a version no server ever saw.
  s_doc_versions = {}
  s_doc_changedticks = {}
  s_pending_changes = {}
  s_semtok_has_full = {}
  StopFeatureTimers()
  Log('daemon exited with code ' .. string(code))
  g:simplecc_status = restarting || manual_restart ? 'restarting' : ''
  if manual_restart
    # An explicit :SimpleCCRestart is the user saying "try again", so forgive
    # whatever the crash breaker has accumulated.
    simplecc#core#ClearBreaker()
    timer_start(0, (_) => Start())
  endif
enddef

# The daemon accepted the connection.  This runs on the first start *and* on
# every automatic restart, which is what makes crash recovery invisible: the
# LSP session is rebuilt from here without the user doing anything.
def OnDaemonReady(protocol: number, capabilities: dict<any>)
  s_daemon_generation += 1
  s_initialized = false
  s_initializing = false
  s_initialize_id = 0
  SendInitialize()
enddef

def EnsureBackend(): bool
  SetupCore()
  if simplecc#core#IsRunning()
    return true
  endif
  return simplecc#core#Ensure()
enddef

def Send(req: dict<any>)
  simplecc#core#Send(req)
enddef

# Send a request whose reply also has to reach one specific caller.  The
# supervisor correlates by id and expires the entry on timeout, so a wedged
# daemon can no longer strand the callback forever; the normal type dispatch
# still runs first, exactly as it does for an unsolicited event.
def SendWithCb(req: dict<any>, Cb: func)
  simplecc#core#Request(req, (ev: dict<any>) => {
    OnBackendEvent(ev)
    Cb(ev)
  })
enddef

def OnJuliaEnvironmentActivation(ev: dict<any>)
  if get(ev, 'type', '') !=# 'error'
    return
  endif
  echohl ErrorMsg
  echom '[SimpleCC] Failed to activate Julia environment: ' .. get(ev, 'message', 'unknown error')
  echohl None
enddef

def OnJuliaLanguageServerRefresh(ev: dict<any>)
  if get(ev, 'type', '') !=# 'error'
    return
  endif
  echohl ErrorMsg
  echom '[SimpleCC] Failed to refresh Julia language server: ' .. get(ev, 'message', 'unknown error')
  echohl None
enddef

def OnConfigurationReload(ev: dict<any>)
  if get(ev, 'type', '') !=# 'error'
    return
  endif
  echohl ErrorMsg
  echom '[SimpleCC] Failed to reload configuration: ' .. get(ev, 'message', 'unknown error')
  echohl None
enddef

# Decoded by the supervisor; this is the plugin's own event router.
def OnBackendEvent(ev: dict<any>)
  if !has_key(ev, 'type') || type(ev.type) != v:t_string
    return
  endif

  var id = get(ev, 'id', 0)

  if ev.type ==# 'initialized'
    s_project_trust_protocol = get(get(ev, 'capabilities', {}), 'project_trust', 0) == 1
    if s_requires_project_trust && !s_project_trust_protocol
      Stop()
      echohl ErrorMsg
      echom '[SimpleCC] Rebuild jvide-daemon: project trust protocol is required'
      echohl None
      return
    endif
    s_save_pipeline = get(get(ev, 'capabilities', {}), 'save_pipeline', false) == true
    s_action_identity = get(get(ev, 'capabilities', {}), 'code_action_identity', false) == true
    s_file_rename = get(get(ev, 'capabilities', {}), 'file_rename', false) == true
    s_initialized = true
    s_initializing = false
    s_initialize_id = 0
    g:simplecc_status = 'ready'
    Log('initialized')
    # Open all current buffers
    for b in getbufinfo({'buflisted': 1, 'bufloaded': 1})
      if b.name !=# '' && (filereadable(b.name) || IsRemoteWorkspacePath(b.name))
        SendDidOpen(b.bufnr)
      endif
    endfor

  elseif ev.type ==# 'completion'
    OnCompletion(ev)

  elseif ev.type ==# 'hover'
    OnHover(ev)

  elseif ev.type ==# 'definition'
    OnDefinition(ev)

  elseif ev.type ==# 'references'
    OnReferences(ev)

  elseif ev.type ==# 'codeAction'
    OnCodeAction(ev)

  elseif ev.type ==# 'formatting'
    OnFormatting(ev)

  elseif ev.type ==# 'rename' || ev.type ==# 'applyEdit'
    OnApplyEdit(ev)

  elseif ev.type ==# 'signatureHelp'
    OnSignatureHelp(ev)

  elseif ev.type ==# 'diagnostics'
    OnDiagnostics(ev)

  elseif ev.type ==# 'serverStatus'
    OnServerStatus(ev)

  elseif ev.type ==# 'implementation'
    OnImplementation(ev)

  elseif ev.type ==# 'typeDefinition'
    OnTypeDefinition(ev)

  elseif ev.type ==# 'documentSymbol'
    OnDocumentSymbol(ev)

  elseif ev.type ==# 'workspaceSymbol'
    OnWorkspaceSymbol(ev)

  elseif ev.type ==# 'documentHighlight' || ev.type ==# 'linkedEditingRange'
    OnDocumentHighlightResult(ev)

  elseif ev.type ==# 'inlayHint'
    OnInlayHints(ev)

  elseif ev.type ==# 'callHierarchyPrepare'
    OnCallHierarchyPrepare(ev)

  elseif ev.type ==# 'incomingCalls'
    OnIncomingCallsResult(ev)

  elseif ev.type ==# 'outgoingCalls'
    OnOutgoingCallsResult(ev)

  elseif ev.type ==# 'selectionRange'
    OnSelectionRange(ev)

  elseif ev.type ==# 'semanticTokens'
    OnSemanticTokens(ev)

  elseif ev.type ==# 'codeLens'
    OnCodeLens(ev)

  elseif ev.type ==# 'foldingRange'
    OnFoldingRange(ev)

  elseif ev.type ==# 'completionResolve'
    OnCompletionResolve(ev)

  elseif ev.type ==# 'codeLensExecute'
    OnCodeLensExecute(ev)

  elseif ev.type ==# 'typeHierarchyPrepare'
    OnTypeHierarchyPrepare(ev)

  elseif ev.type ==# 'supertypes'
    OnSupertypesResult(ev)

  elseif ev.type ==# 'subtypes'
    OnSubtypesResult(ev)

  elseif ev.type ==# 'progress'
    OnProgress(ev)

  elseif ev.type ==# 'installProgress'
    OnInstallProgress(ev)

  elseif ev.type ==# 'installResult'
    OnInstallResult(ev)

  elseif ev.type ==# 'installableServers'
    OnInstallableServers(ev)

  elseif ev.type ==# 'showMessage'
    var lvl = get(ev, 'level', 'info')
    var msg = get(ev, 'message', '')
    if lvl ==# 'error'
      echohl ErrorMsg | echom '[LSP] ' .. msg | echohl None
    else
      echo '[LSP] ' .. msg
    endif

  elseif ev.type ==# 'showMessageRequest'
    OnShowMessageRequest(ev)

  elseif ev.type ==# 'showDocument'
    OnShowDocument(ev)

  elseif ev.type ==# 'refresh'
    OnRefresh(ev)

  elseif ev.type ==# 'juliaEnvironment'
    s_julia_environment = get(ev, 'path', '')
    Log('Julia environment activated: ' .. s_julia_environment)
    echo '[SimpleCC] Julia environment: ' .. s_julia_environment

  elseif ev.type ==# 'juliaRefreshed'
    Log('Julia language server symbol-cache refresh requested')
    echo '[SimpleCC] Julia language server refresh requested'

  elseif ev.type ==# 'configurationReloaded'
    var count = get(ev, 'servers', 0)
    Log(printf('configuration reloaded for %d running server(s)', count))
    echo printf('[SimpleCC] Configuration reloaded (%d running server%s updated)',
        count, count == 1 ? '' : 's')

  elseif ev.type ==# 'log'
    Log('[' .. get(ev, 'server', '') .. '] ' .. get(ev, 'message', ''))

  elseif ev.type ==# 'executeAction'
    OnExecuteAction(ev)

  elseif ev.type ==# 'error'
    if id > 0 && id == s_ws_id
      s_ws_id = 0
      if s_ws_popup > 0 && WsSourceCurrent()
        popup_settext(s_ws_popup, ['> ' .. s_ws_input, '  Search failed. Ctrl-R to retry.'])
      else
        CloseWsSearch()
      endif
    endif
    var action_key = string(id)
    if has_key(s_action_executions, action_key)
      remove(s_action_executions, action_key)
    endif
    if has_key(s_action_requests, action_key)
      remove(s_action_requests, action_key)
    endif
    for kind in keys(s_popup_requests)
      if get(s_popup_requests[kind], 'id', 0) == id
        remove(s_popup_requests, kind)
      endif
    endfor
    if id > 0 && id == s_initialize_id
      s_initializing = false
      s_initialize_id = 0
      echohl ErrorMsg
      echom '[SimpleCC] initialization failed: ' .. get(ev, 'message', 'unknown error')
      echohl None
    endif
    if id > 0 && id == s_comp_id
      s_comp_requesting = false
    endif
    if has_key(s_comp_resolve_pending, string(id))
      var failed_item = remove(s_comp_resolve_pending, string(id))
      remove(s_comp_resolve_requested, failed_item)
    endif
    if id > 0 && has_key(s_navigation_contexts, string(id))
      remove(s_navigation_contexts, string(id))
    endif
    if has_key(s_dochl_requests, string(id))
      var request = remove(s_dochl_requests, string(id))
      if request.select !=# '' && CurrentHighlight(request)
        echom '[SimpleCC] Could not select references: ' .. get(ev, 'message', 'request failed')
      endif
    endif
    for contexts in [s_inlay_requests, s_codelens_requests, s_codelens_executions]
      if has_key(contexts, string(id))
        remove(contexts, string(id))
      endif
    endfor
    Log('error(id=' .. string(id) .. '): ' .. get(ev, 'message', ''))

  elseif ev.type ==# 'shutdown'
    Log('shutdown ack')
  endif
enddef

# ═════════════════════════════════════════════════════════
# Document sync
# ═════════════════════════════════════════════════════════

export def ByteOffsetToUtf16(text: string, byte_offset: number): number
  var target = max([0, min([byte_offset, strlen(text)])])
  # Count combining codepoints separately, as LSP does. Use the same
  # rounding as the fallback when the byte is inside a UTF-8 character.
  if exists('*utf16idx')
    return utf16idx(text, target, true)
  endif
  var byte_index = 0
  var char_index = 0
  var utf16_offset = 0
  var char_count = strchars(text)
  while char_index < char_count
    var char = strcharpart(text, char_index, 1)
    var char_bytes = strlen(char)
    if byte_index + char_bytes > target
      break
    endif
    utf16_offset += char2nr(char) >= 0x10000 ? 2 : 1
    byte_index += char_bytes
    char_index += 1
  endwhile
  return utf16_offset
enddef

export def Utf16ToByteOffset(text: string, utf16_offset: number): number
  var target = max([0, utf16_offset])
  if target >= strlen(text)
    return strlen(text)
  endif
  if exists('*utf16idx')
    var index = byteidxcomp(text, target, true)
    return index < 0 ? strlen(text) : index
  endif
  var byte_offset = 0
  var utf16_index = 0
  var char_index = 0
  var char_count = strchars(text)
  while char_index < char_count
    var char = strcharpart(text, char_index, 1)
    var char_units = char2nr(char) >= 0x10000 ? 2 : 1
    # A position in the middle of a surrogate pair is invalid LSP input. Clamp
    # it to the beginning of that codepoint instead of splitting UTF-8 bytes.
    if utf16_index + char_units > target
      break
    endif
    utf16_index += char_units
    byte_offset += strlen(char)
    char_index += 1
  endwhile
  return byte_offset
enddef

def PercentEncodePath(path: string): string
  var encoded = ''
  var i = 0
  # str2list() returns Unicode codepoints under UTF-8, while URI escaping is
  # defined over the encoded bytes.  Read one byte at a time with strpart().
  while i < strlen(path)
    var byte = char2nr(strpart(path, i, 1))
    if (byte >= char2nr('A') && byte <= char2nr('Z'))
          || (byte >= char2nr('a') && byte <= char2nr('z'))
          || (byte >= char2nr('0') && byte <= char2nr('9'))
          || byte == char2nr('-') || byte == char2nr('.')
          || byte == char2nr('_') || byte == char2nr('~')
          || byte == char2nr('/') || byte == char2nr(':')
      encoded ..= nr2char(byte)
    else
      encoded ..= printf('%%%02X', byte)
    endif
    i += 1
  endwhile
  return encoded
enddef

def HexNibble(byte: number): number
  if byte >= char2nr('0') && byte <= char2nr('9')
    return byte - char2nr('0')
  endif
  if byte >= char2nr('A') && byte <= char2nr('F')
    return byte - char2nr('A') + 10
  endif
  if byte >= char2nr('a') && byte <= char2nr('f')
    return byte - char2nr('a') + 10
  endif
  return -1
enddef

def DecodeUtf8Bytes(bytes: list<number>): string
  var decoded = ''
  var i = 0
  while i < len(bytes)
    var first = bytes[i]
    if first < 0x80
      decoded ..= nr2char(first)
      i += 1
      continue
    endif

    var width = 0
    var codepoint = 0
    var minimum = 0
    if first >= 0xC2 && first <= 0xDF
      width = 2
      codepoint = and(first, 0x1F)
      minimum = 0x80
    elseif first >= 0xE0 && first <= 0xEF
      width = 3
      codepoint = and(first, 0x0F)
      minimum = 0x800
    elseif first >= 0xF0 && first <= 0xF4
      width = 4
      codepoint = and(first, 0x07)
      minimum = 0x10000
    else
      decoded ..= nr2char(0xFFFD)
      i += 1
      continue
    endif

    if i + width > len(bytes)
      decoded ..= nr2char(0xFFFD)
      i += 1
      continue
    endif
    var valid = true
    for offset in range(1, width - 1)
      var continuation = bytes[i + offset]
      if continuation < 0x80 || continuation > 0xBF
        valid = false
        break
      endif
      codepoint = codepoint * 64 + and(continuation, 0x3F)
    endfor
    if !valid || codepoint < minimum || codepoint > 0x10FFFF
          || (codepoint >= 0xD800 && codepoint <= 0xDFFF)
      decoded ..= nr2char(0xFFFD)
      i += 1
      continue
    endif
    decoded ..= nr2char(codepoint)
    i += width
  endwhile
  return decoded
enddef

def PercentDecodePath(encoded: string): string
  var bytes: list<number> = []
  var i = 0
  while i < strlen(encoded)
    var byte = char2nr(strpart(encoded, i, 1))
    if byte == char2nr('%') && i + 2 < strlen(encoded)
      var high = HexNibble(char2nr(strpart(encoded, i + 1, 1)))
      var low = HexNibble(char2nr(strpart(encoded, i + 2, 1)))
      if high >= 0 && low >= 0
        add(bytes, high * 16 + low)
        i += 3
        continue
      endif
    endif
    add(bytes, byte)
    i += 1
  endwhile
  return DecodeUtf8Bytes(bytes)
enddef

def RemoteWorkspace(): dict<any>
  var workspace = get(g:, 'simpleremote_workspace', {})
  if type(workspace) != v:t_dict || empty(workspace)
    workspace = get(g:, 'vimrc_remote_workspace', {})
  endif
  if type(workspace) != v:t_dict
        || index(['ssh', 'docker'], get(workspace, 'kind', '')) < 0
        || empty(get(workspace, 'target', ''))
        || get(workspace, 'root', '') !~# '^/'
    return {}
  endif
  return workspace
enddef

def UnderPath(path: string, root: string): bool
  var normalized = substitute(root, '/\+$', '', '')
  return path ==# normalized || stridx(path, normalized .. '/') == 0
enddef

# The remote absolute path a Vim path stands for, or '' for a local file.
#
# A remote:// buffer name is a remote path whether or not a workspace is
# connected: the buffer keeps existing after a disconnect, and every URI the
# plugin derives from it (didClose, the diagnostics store) has to keep matching
# what was sent while it was connected.  Whether such a buffer may be *sent*
# anywhere is BufferServable()'s question, not this one's.
def RemotePath(path: string, workspace: dict<any> = {}): string
  if empty(path)
    return ''
  endif
  if path =~# '^remote://'
    return substitute(path, '^remote://', '', '')
  endif
  var remote = empty(workspace) ? RemoteWorkspace() : workspace
  if empty(remote)
    return ''
  endif
  var local_root = substitute(get(remote, 'local_root', ''), '/\+$', '', '')
  if empty(local_root)
    return ''
  endif
  var absolute = substitute(fnamemodify(path, ':p'), '/\+$', '', '')
  if !UnderPath(absolute, local_root)
    return ''
  endif
  var suffix = strpart(absolute, strlen(local_root))
  var root = substitute(get(remote, 'root', ''), '/\+$', '', '')
  return empty(root) ? (empty(suffix) ? '/' : suffix) : root .. suffix
enddef

def IsRemoteWorkspacePath(path: string): bool
  return !empty(RemotePath(path))
enddef

# `path` back when this editor is itself holding a buffer for that file, '' when
# it is not.
#
# While a workspace is connected the same absolute path can name two different
# files: one on the host, one here.  Which of them a file:// URI means is
# decided by where the URI came from, and not every URI comes from the host —
# the ones this editor sent for its own local buffers are echoed back verbatim,
# in a diagnostic, in the definition a server answers with, in a workspace
# edit.  A buffer open for exactly that path is the evidence that settles it:
# that file is here, so the URI names this buffer.
#
# Only a file buffer counts.  One that is listed but unloaded is still one of
# them — 'nohidden' unloads a file the moment another is edited — while a
# :bdelete'd buffer is not, and a scratch pane that merely wears a file's name
# never was.
def LocalBufferPath(path: string): string
  if path !~# '^/' || (!buflisted(path) && !bufloaded(path))
    return ''
  endif
  var nr = bufnr(path)
  # buflisted()/bufloaded() matched a buffer name exactly, so bufnr() answers
  # with that same buffer rather than falling back to pattern matching.
  if nr <= 0 || bufname(nr) =~# '^remote://'
    return ''
  endif
  var buftype = getbufvar(nr, '&buftype', '')
  return buftype ==# '' || buftype ==# 'acwrite' ? path : ''
enddef

# The Vim path to open for a remote absolute path.
#
# Inside the workspace root a projection (sshfs, docker-bind, local-map) maps
# it onto local_root; virtual mode opens it as a remote:// buffer.  Outside the
# root — the stdlib, site-packages, ~/.cargo/registry, wherever a definition
# lands — nothing is mounted even in projected modes, so the path is opened as
# a remote:// buffer too: SimpleRemote's BufReadCmd reads any absolute path the
# agent can read (only g:SimpleRemoteReadFile confines itself to the root),
# which is what turns "go to definition" into a readable file instead of a
# same-named local path that is empty or, worse, a different file.
#
# That rule is about the paths the *server* reports, though, and out-of-root is
# also where every ordinary local buffer lands: ~/scratch.py, a dotfile, a
# checkout of another project.  Sending those through it made a jump inside one
# of them open remote:///home/…/scratch.py — a file the host does not have —
# and filed their diagnostics under a key the buffer never looks up.  So the
# host's path wins unless this editor is holding the file itself, which is the
# one case where the URI provably did not come from the host.  Inside the root
# nothing is guessed: those paths are the workspace's, and the projection (or
# remote://) is what they mean even when a local file of the same name exists.
def LocalPath(path: string, workspace: dict<any>): string
  if path !~# '^/'
    # Not an absolute remote path — 'file://' with nothing after it, or a
    # payload that already carried a plain path.  Callers tell an
    # unresolvable URI from a resolvable one by the empty string, so this
    # must not become 'remote://'.
    return path
  endif
  var root = substitute(get(workspace, 'root', ''), '/\+$', '', '')
  if !UnderPath(path, empty(root) ? '/' : root)
    var held = LocalBufferPath(path)
    return held ==# '' ? 'remote://' .. path : held
  endif
  var local_root = substitute(get(workspace, 'local_root', ''), '/\+$', '', '')
  if empty(local_root)
    return 'remote://' .. path
  endif
  var suffix = strpart(path, strlen(root))
  return local_root .. suffix
enddef

# <root>/simplecc.json on the remote side, which is what SimpleRemote fetches
# into g:vimrc_remote_simplecc_config.
def RemoteConfigPath(workspace: dict<any>): string
  var root = substitute(get(workspace, 'root', ''), '/\+$', '', '')
  return root .. '/simplecc.json'
enddef

# Whether the buffer under the cursor is that remote configuration file: the
# remote:// buffer for it in virtual mode, or the projected local file
# (SimpleRemote stamps b:simpleremote_path on those on BufEnter).
def IsRemoteConfigBuffer(): bool
  var remote = RemoteWorkspace()
  if empty(remote)
    return false
  endif
  var info = get(b:, 'vimrc_remote', {})
  var path = type(info) == v:t_dict ? get(info, 'path', '') : ''
  if path ==# ''
    path = get(b:, 'simpleremote_path', '')
  endif
  return type(path) == v:t_string && path !=# ''
    && path ==# RemoteConfigPath(remote)
enddef

export def PathToUri(path: string): string
  if path ==# ''
    return 'file://'
  endif
  var remote_path = RemotePath(path)
  if !empty(remote_path)
    return 'file://' .. PercentEncodePath(remote_path)
  endif
  var absolute = fnamemodify(path, ':p')
  if has('win32') || has('win64')
    absolute = substitute(absolute, '\\', '/', 'g')
    if absolute =~# '^\a:/'
      absolute = '/' .. absolute
    endif
  endif
  if absolute =~# '\m^//[^/]'
    return 'file://' .. PercentEncodePath(strpart(absolute, 2))
  endif
  return 'file://' .. PercentEncodePath(absolute)
enddef

export def UriToPath(uri: string): string
  # Some daemon events intentionally carry an already-decoded filesystem path.
  if uri !~? '^file://'
    return uri
  endif
  var encoded = strpart(uri, strlen('file://'))
  if encoded =~? '^localhost/'
    encoded = strpart(encoded, strlen('localhost'))
  elseif encoded !=# '' && strpart(encoded, 0, 1) !=# '/'
    # Preserve a non-local URI authority as a UNC-style path.
    encoded = '//' .. encoded
  endif
  var path = PercentDecodePath(encoded)
  var remote = RemoteWorkspace()
  if !empty(remote)
    # Every file:// URI a remote server sends names a file on the remote
    # host, inside the workspace or not.
    return LocalPath(path, remote)
  endif
  if (has('win32') || has('win64')) && path =~# '^/\a:/'
    path = strpart(path, 1)
  endif
  return path
enddef

def BufUri(buffer: number = 0): string
  var nr = buffer == 0 ? bufnr('%') : buffer
  # SimpleRemote records the remote path a virtual buffer was read from in
  # b:vimrc_remote; it is the truth even while the buffer name lags behind a
  # rename made in the remote tree.
  var info = getbufvar(nr, 'vimrc_remote', {})
  if type(info) == v:t_dict && get(info, 'path', '') =~# '^/'
    return 'file://' .. PercentEncodePath(info.path)
  endif
  return PathToUri(bufname(nr))
enddef

# Whether the daemon may hear about this buffer at all.
#
# Special buffers (quickfix, terminals, prompts, help) never had a file behind
# them; 'acwrite' is allowed because that is what SimpleRemote's remote://
# buffers are.
#
# While a workspace is connected the daemon launches *every* language server
# on the host (`initialize` carries the remote block), so the only files any
# of them can see are the host's: a remote:// buffer of this connection, or,
# in a projected mode, a local file under local_root, which is the same file
# seen through the mount.  An ordinary local buffer — ~/scratch.py, a config
# file, another project — is none of those, and offering it does harm in both
# directions: its text goes to a server that cannot resolve it, and every URI
# that server echoes back names a path on the host, so a `gd` inside it, or a
# diagnostic on it, is read as a remote file and jumps into a remote:// buffer
# for a file that only exists here.  Such buffers are simply not offered while
# connected; the disconnect restarts the daemon, which replays them to the
# local servers.
#
# A remote:// buffer is only sent while a workspace is connected and while the
# buffer belongs to *that* connection: after a disconnect its URI would reach
# the local servers, and after a reconnect to another host a buffer still
# holding the previous host's file would be replayed to the new one.
# SimpleRemote stamps b:vimrc_remote.generation with the connection id when it
# fills the buffer, so a buffer whose read has not completed yet is skipped as
# well and picked up by OnRemoteBufferRead() when it has.
def BufferServable(buffer: number = 0): bool
  var nr = buffer == 0 ? bufnr('%') : buffer
  var buftype = getbufvar(nr, '&buftype', '')
  if buftype !=# '' && buftype !=# 'acwrite'
    return false
  endif
  var name = bufname(nr)
  var remote = RemoteWorkspace()
  if name !~# '^remote://'
    # A locally named buffer: served by the local daemon when nothing is
    # remote, and by the remote servers only when a projection makes it a
    # file on the host as well.
    return empty(remote) || !empty(RemotePath(name, remote))
  endif
  if empty(remote)
    return false
  endif
  var info = getbufvar(nr, 'vimrc_remote', {})
  return type(info) == v:t_dict
    && get(info, 'generation', -1) == get(remote, 'id', -2)
enddef

# A remote:// buffer whose contents SimpleRemote has not delivered yet: the
# read is in flight (b:vimrc_remote_read names the pending request), or the
# buffer was never filled at all.
def RemoteBufferUnread(bnr: number): bool
  if bufname(bnr) !~# '^remote://'
    return false
  endif
  var pending = getbufvar(bnr, 'vimrc_remote_read', {})
  if type(pending) == v:t_dict && !empty(pending)
    return true
  endif
  var info = getbufvar(bnr, 'vimrc_remote', {})
  return type(info) != v:t_dict || empty(info)
enddef

# A remote:// buffer whose read is in flight right now.
def RemoteReadPending(bnr: number): bool
  if bufname(bnr) !~# '^remote://'
    return false
  endif
  var pending = getbufvar(bnr, 'vimrc_remote_read', {})
  return type(pending) == v:t_dict && !empty(pending)
enddef

# Run Cb(true) once SimpleRemote reports the buffer filled (User
# SimpleRemoteBufferRead with this bufnr), or Cb(false) when that never comes.
def WaitRemoteBufferRead(bnr: number, Cb: func(bool))
  var key = string(bnr)
  if !has_key(s_remote_read_waiters, key)
    s_remote_read_waiters[key] = []
  endif
  var waiter = {Cb: Cb, timer: 0}
  waiter.timer = timer_start(REMOTE_READ_TIMEOUT_MS, (_) => {
    if has_key(s_remote_read_waiters, key)
      filter(s_remote_read_waiters[key], (_, w) => w isnot waiter)
      if empty(s_remote_read_waiters[key])
        remove(s_remote_read_waiters, key)
      endif
    endif
    Cb(false)
  })
  add(s_remote_read_waiters[key], waiter)
enddef

def DispatchRemoteBufferRead(bnr: number)
  var key = string(bnr)
  if !has_key(s_remote_read_waiters, key)
    return
  endif
  var waiters = remove(s_remote_read_waiters, key)
  for waiter in waiters
    if waiter.timer > 0
      timer_stop(waiter.timer)
    endif
    var Cb: func(bool) = waiter.Cb
    Cb(true)
  endfor
enddef

# Put the cursor at an LSP position in a remote:// buffer once its contents
# have arrived.  Returns false when the buffer is already readable (or is not
# a remote buffer), in which case the caller positions the cursor itself.
#
# Right after `:edit remote:///…` the buffer holds one empty line while
# SimpleRemote's BufReadCmd fetches the file, so cursor() would clamp every
# definition, reference and showDocument jump to 1:1.
def DeferRemoteCursor(bnr: number, lnum: number, character: number): bool
  if !RemoteBufferUnread(bnr)
    return false
  endif
  var winid = win_getid()
  WaitRemoteBufferRead(bnr, (ok: bool) => {
    if ok
      PlaceDeferredCursor(winid, bnr, lnum, character)
    endif
  })
  return true
enddef

def PlaceDeferredCursor(winid: number, bnr: number, lnum: number,
    character: number)
  var target = winid > 0 && winbufnr(winid) == bnr ? winid : bufwinid(bnr)
  if target <= 0
    return
  endif
  var col = Utf16LineColumn(get(getbufline(bnr, lnum), 0, ''), character)
  win_execute(target, printf('call cursor(%d, %d) | normal! zvzz', lnum, col))
enddef

def PythonStateFile(): string
  var configured = get(g:, 'simplecc_python_state_file', '')
  if !empty(configured)
    return fnamemodify(expand(configured), ':p')
  endif
  var context = get(g:, 'vimrc_context', {})
  var state = type(context) == v:t_dict
    ? get(context, 'vim_state', expand('~/.local/state/vim'))
    : expand('~/.local/state/vim')
  return state .. '/simplecc/python-environments.json'
enddef

def PythonWorkspaceKey(): string
  var remote = RemoteWorkspace()
  if !empty(remote)
    return printf('%s:%s:%s', remote.kind, remote.target, remote.root)
  endif
  return 'local:' .. fnamemodify(FindProjectRoot(), ':p')
enddef

def PythonSelections(): dict<any>
  var file = PythonStateFile()
  if !filereadable(file)
    return {}
  endif
  try
    var decoded = json_decode(join(readfile(file), "\n"))
    return type(decoded) == v:t_dict ? decoded : {}
  catch
    Log('invalid Python environment state: ' .. v:exception)
    return {}
  endtry
enddef

def PythonSelection(): dict<any>
  var selected = get(PythonSelections(), PythonWorkspaceKey(), {})
  if type(selected) == v:t_dict && !empty(selected)
    return {
      python: get(selected, 'python', ''),
      lsp: get(selected, 'lsp', ''),
    }
  endif
  return {
    python: get(g:, 'simplecc_python_path', ''),
    lsp: get(g:, 'simplecc_python_lsp_path', ''),
  }
enddef

# A runtime probe SimpleRemote has not answered yet.  It seeds the in-flight
# probe as {status: -1} the moment it starts the process, so an empty dict is
# only what a workspace without the Rust runtime ever has: both mean "no
# answer", and reporting either as "no python found" sends the reader after a
# PATH problem that does not exist.
def ProbePending(probe: dict<any>): bool
  return empty(probe) || (len(probe) <= 1 && get(probe, 'status', -1) == -1)
enddef

# One probe entry as a string, whatever it actually is.
def ProbeString(probe: dict<any>, key: string): string
  var value: any = get(probe, key, '')
  return type(value) == v:t_string ? value : ''
enddef

# What `initialize` sends as the Python interpreter and language server: the
# user's :SimpleCCPython choice, or, in a remote workspace that has none, what
# SimpleRemote's runtime probe found on the host — the interpreter and
# pyright/basedpyright that the same PATH prelude the language servers are
# launched with resolves to.  A probe that has not answered yet leaves both
# empty, and OnRemoteRuntimeReady() revisits the choice when it lands.
def EffectivePythonSelection(remote: dict<any>): dict<string>
  var selected = PythonSelection()
  var python: string = get(selected, 'python', '')
  var lsp: string = get(selected, 'lsp', '')
  if !empty(remote) && python ==# '' && lsp ==# ''
    var probe = get(remote, 'probe', {})
    if type(probe) == v:t_dict
      # ProbeString(), not get(): a probe entry is whatever the probe output
      # parsed to, and assigning it into a string variable before the type
      # check is the very failure the check is here to survive (E1012).
      python = ProbeString(probe, 'python')
      lsp = ProbeString(probe, 'python_lsp')
    endif
  endif
  return {python: python, lsp: lsp}
enddef

def SavePythonSelection(selection: dict<any>)
  var selections = PythonSelections()
  var key = PythonWorkspaceKey()
  if empty(get(selection, 'python', '')) && empty(get(selection, 'lsp', ''))
    if has_key(selections, key)
      remove(selections, key)
    endif
  else
    selections[key] = {
      python: get(selection, 'python', ''),
      lsp: get(selection, 'lsp', ''),
    }
  endif
  var file = PythonStateFile()
  var dir = fnamemodify(file, ':h')
  try
    mkdir(dir, 'p', 0o700)
    setfperm(dir, 'rwx------')
    writefile([json_encode(selections)], file)
    setfperm(file, 'rw-------')
  catch
    echohl ErrorMsg
    echom '[SimpleCC] cannot save Python environment: ' .. v:exception
    echohl None
    return
  endtry
  var label = empty(get(selection, 'python', ''))
    ? 'automatic environment detection'
    : get(selection, 'python', '')
  echom '[SimpleCC] Python environment: ' .. label
  Restart()
enddef

def PythonDiscoveryScript(root: string): string
  return 'cd ' .. shellescape(root) .. ' 2>/dev/null || exit 1; '
    .. 'global_lsp=""; '
    .. 'for n in pyright-langserver basedpyright-langserver; do '
    .. 'p=$(command -v "$n" 2>/dev/null); [ -n "$p" ] && global_lsp="$p" && break; done; '
    .. 'emit() { p="$1"; tag="$2"; [ -x "$p" ] || return; d=${p%/*}; l=""; '
    .. 'for n in pyright-langserver basedpyright-langserver; do '
    .. '[ -x "$d/$n" ] && l="$d/$n" && break; done; '
    .. '[ -z "$l" ] && l="$global_lsp"; '
    .. 'printf "%s\t%s\t%s\n" "$tag" "$p" "$l"; }; '
    .. 'emit "$PWD/.venv/bin/python" "project .venv"; '
    .. 'emit "$PWD/venv/bin/python" "project venv"; '
    .. 'emit "$PWD/.conda/bin/python" "project .conda"; '
    .. 'emit "$PWD/env/bin/python" "project env"; '
    .. '[ -n "$VIRTUAL_ENV" ] && emit "$VIRTUAL_ENV/bin/python" "active venv"; '
    .. '[ -n "$CONDA_PREFIX" ] && emit "$CONDA_PREFIX/bin/python" "active conda"; '
    .. 'if command -v conda >/dev/null 2>&1; then '
    .. 'conda env list 2>/dev/null | awk ''NF && $1 !~ /^#/ {print $NF}'' | '
    .. 'while IFS= read -r e; do emit "$e/bin/python" "conda:${e##*/}"; done; fi; '
    .. 'for n in python3 python; do p=$(command -v "$n" 2>/dev/null); '
    .. '[ -n "$p" ] && emit "$p" "system"; done'
enddef

def PythonDiscoveryOutput(_channel: any, message: string)
  if !empty(message)
    add(s_python_discovery_lines, message)
  endif
enddef

def ChoosePythonEnvironment(_popup: number, result: number)
  if result <= 0 || result > len(s_python_choices)
    return
  endif
  SavePythonSelection(s_python_choices[result - 1])
enddef

def ShowPythonEnvironments(status: number)
  var selected = PythonSelection()
  var seen: dict<bool> = {}
  s_python_choices = [{python: '', lsp: ''}]
  var labels = [empty(selected.python) && empty(selected.lsp)
    ? '* automatic (project/PATH)'
    : '  automatic (project/PATH)']
  for line in s_python_discovery_lines
    var fields = split(line, "\t", 1)
    if len(fields) < 2 || empty(fields[1]) || has_key(seen, fields[1])
      continue
    endif
    seen[fields[1]] = true
    var choice = {
      python: fields[1],
      lsp: len(fields) > 2 ? fields[2] : '',
    }
    add(s_python_choices, choice)
    var active = choice.python ==# selected.python && choice.lsp ==# selected.lsp
    var lsp = empty(choice.lsp) ? 'LSP: configured PATH' : fnamemodify(choice.lsp, ':t')
    add(labels, printf('%s %-16s %s  [%s]', active ? '*' : ' ',
      fields[0], choice.python, lsp))
  endfor
  if len(labels) == 1 && status != 0
    add(labels, '  discovery failed; use :SimpleCCPython {python} [{lsp}]')
    add(s_python_choices, {python: '', lsp: ''})
  endif
  popup_menu(labels, {
    title: ' SimpleCC Python environment ',
    callback: ChoosePythonEnvironment,
    padding: [0, 1, 0, 1],
    maxheight: 18,
    minwidth: 72,
  })
enddef

def PythonDiscoveryExit(_job: any, status: number)
  s_python_discovery_job = v:null
  ShowPythonEnvironments(status)
enddef

def DiscoverPythonEnvironments()
  if type(s_python_discovery_job) == v:t_job
        && job_status(s_python_discovery_job) ==# 'run'
    echom '[SimpleCC] Python environment discovery is already running'
    return
  endif
  var root = FindProjectRoot()
  var script = PythonDiscoveryScript(root)
  var argv: any = [&shell, &shellcmdflag, script]
  if !empty(RemoteWorkspace()) && exists('*g:SimpleRemoteShellCommand') == 1
    var Wrapper = function('g:SimpleRemoteShellCommand')
    argv = call(Wrapper, [script])
  endif
  if type(argv) != v:t_list || empty(argv)
    echohl ErrorMsg
    echom '[SimpleCC] cannot build Python discovery command'
    echohl None
    return
  endif
  s_python_discovery_lines = []
  s_python_discovery_job = job_start(argv, {
    out_mode: 'nl',
    err_mode: 'nl',
    out_cb: PythonDiscoveryOutput,
    exit_cb: PythonDiscoveryExit,
  })
  if job_status(s_python_discovery_job) ==# 'fail'
    s_python_discovery_job = v:null
    echohl ErrorMsg
    echom '[SimpleCC] cannot start Python environment discovery'
    echohl None
  else
    echom '[SimpleCC] discovering Python environments...'
  endif
enddef

def CursorUtf16(): number
  return ByteOffsetToUtf16(getline('.'), col('.') - 1)
enddef

def Utf16LineColumn(line_text: string, utf16_offset: number): number
  return Utf16ToByteOffset(line_text, utf16_offset) + 1
enddef

def Utf16EndCursorColumn(line_text: string, utf16_offset: number): number
  var end_byte = Utf16ToByteOffset(line_text, utf16_offset)
  if end_byte <= 0
    return 1
  endif
  var prefix = strpart(line_text, 0, end_byte)
  var last_char = strcharpart(prefix, strchars(prefix) - 1, 1)
  return end_byte - strlen(last_char) + 1
enddef

def PathLine(path: string, lnum: number): string
  if path ==# '' || lnum <= 0
    return ''
  endif
  var bnr = BufnrForPath(path)
  if bnr >= 0 && bufloaded(bnr)
    return get(getbufline(bnr, lnum), 0, '')
  endif
  if filereadable(path)
    return get(readfile(path, '', lnum), lnum - 1, '')
  endif
  return ''
enddef

def UriUtf16Column(uri: string, lnum: number, utf16_offset: number): number
  var line_text = PathLine(UriToPath(uri), lnum)
  # A remote:// file that SimpleRemote has not delivered yet has no line to
  # measure the UTF-16 offset against, so the offset itself is the estimate
  # (the same fallback DiagnosticQfItem uses).  The offset also travels in
  # the quickfix item's user_data, and QfEnter() replaces the estimate with
  # the real byte column once the contents arrive.
  return line_text ==# ''
    ? utf16_offset + 1
    : Utf16LineColumn(line_text, utf16_offset)
enddef

def BufFt(bufnr: number = 0): string
  var nr = bufnr == 0 ? bufnr('%') : bufnr
  return getbufvar(nr, '&filetype', '')
enddef

def DocVersion(uri: string): number
  if !has_key(s_doc_versions, uri)
    s_doc_versions[uri] = 0
  endif
  s_doc_versions[uri] += 1
  return s_doc_versions[uri]
enddef

def SendDidOpen(bufnr: number)
  Log(printf('SendDidOpen called: bufnr=%d', bufnr))
  if !s_initialized
    Log('SendDidOpen: not initialized')
    return
  endif
  var uri = BufUri(bufnr)
  var ft = BufFt(bufnr)
  Log(printf('SendDidOpen: uri=%s, ft=%s', uri, ft))
  if ft ==# '' || uri ==# 'file://'
    Log(printf('SendDidOpen: empty ft or uri, ft=%s, uri=%s', ft, uri))
    return
  endif
  if !BufferServable(bufnr)
    Log(printf('SendDidOpen: buffer %d is not servable (buftype=%s, name=%s)',
      bufnr, getbufvar(bufnr, '&buftype', ''), bufname(bufnr)))
    return
  endif
  var text = join(getbufline(bufnr, 1, '$'), "\n") .. "\n"
  var version = DocVersion(uri)
  Log(printf('SendDidOpen: sending didOpen, uri=%s, ft=%s, version=%d, text_len=%d', uri, ft, version, len(text)))
  Send({
    type: 'textDocument/didOpen',
    id: NextId(),
    uri: uri,
    languageId: ft,
    version: version,
    text: text,
  })
  # Clear any pending changes since we just sent the full document
  if has_key(s_pending_changes, uri)
    s_pending_changes[uri] = []
  endif
  # Register listener for incremental sync
  RegisterListener(bufnr)
  s_doc_changedticks[uri] = getbufvar(bufnr, 'changedtick')
  # didOpen is the exact moment this buffer became one the daemon serves, so
  # it is where <C-x><C-o>, <C-]> and gq start going through the server.
  SetNativeOptions(bufnr)
enddef

def EnsureDocumentOpened(bufnr: number = 0)
  var bnr = bufnr == 0 ? bufnr('%') : bufnr
  var uri = BufUri(bnr)
  var ft = BufFt(bnr)
  # Check if document is already opened
  if has_key(s_doc_versions, uri)
    Log(printf('EnsureDocumentOpened: already opened, uri=%s', uri))
    return
  endif
  # Check if valid buffer
  if ft ==# '' || uri ==# 'file://'
    Log(printf('EnsureDocumentOpened: invalid buffer, ft=%s, uri=%s', ft, uri))
    return
  endif
  # Send didOpen now
  Log(printf('EnsureDocumentOpened: sending didOpen for uri=%s', uri))
  SendDidOpen(bnr)
enddef

def CancelChangeTimer(bnr: number)
  var key = string(bnr)
  if has_key(s_change_timers, key)
    timer_stop(s_change_timers[key])
    remove(s_change_timers, key)
  endif
enddef

# Debounce a didChange for one buffer. The timer is keyed by that buffer, so
# typing in a.rs and immediately jumping to b.rs still flushes a.rs.
def ScheduleDidChange(bnr: number)
  CancelChangeTimer(bnr)
  s_change_timers[string(bnr)] = timer_start(ConfNumber('simplecc_change_delay', 120), (_) => {
    if has_key(s_change_timers, string(bnr))
      remove(s_change_timers, string(bnr))
    endif
    # The buffer that scheduled this flush may have been wiped meanwhile.
    if !bufexists(bnr)
      return
    endif
    SendDidChange(bnr)
    # Hints and tokens are only ever rendered into the buffer on screen, and
    # both read the current window's viewport.
    if bnr == bufnr('%')
      RequestInlayHintsDebounced()
      RequestSemanticTokensDebounced()
    endif
  })
enddef

# Send a buffer's pending edits now instead of waiting out the debounce.
def FlushDidChange(bnr: number)
  if !has_key(s_change_timers, string(bnr))
    return
  endif
  CancelChangeTimer(bnr)
  SendDidChange(bnr)
enddef

# Flush one buffer's edits to the server.
#
# Every read here is against `bnr` and never against the current buffer: this
# runs from a debounce timer that may fire long after the user moved on, and
# reading the wrong buffer burned a version number on a file nobody edited
# while leaving the edited one stale.
def SendDidChange(bnr: number)
  if !s_initialized || !bufexists(bnr)
    return
  endif
  var uri = BufUri(bnr)
  var ft = BufFt(bnr)
  if ft ==# '' || uri ==# 'file://'
    return
  endif
  # Ensure document is opened before sending changes
  if !has_key(s_doc_versions, uri)
    Log(printf('SendDidChange: document not opened yet, sending didOpen first, uri=%s', uri))
    SendDidOpen(bnr)
    return
  endif
  listener_flush(bnr)
  var version = DocVersion(uri)
  # For newly opened documents (version <= 2), always send full text to avoid
  # incremental sync issues when large content is pasted into an empty file
  var use_incremental = has_key(s_pending_changes, uri) && !empty(s_pending_changes[uri]) && version > 2
  if use_incremental
    var changes = s_pending_changes[uri]
    s_pending_changes[uri] = []
    Log(printf('SendDidChange: incremental, uri=%s, version=%d, changes=%d', uri, version, len(changes)))
    Send({
      type: 'textDocument/didChange',
      id: NextId(),
      uri: uri,
      version: version,
      changes: changes,
    })
  else
    var text = join(getbufline(bnr, 1, '$'), "\n") .. "\n"
    # Clear pending changes since we're sending full text
    if has_key(s_pending_changes, uri)
      s_pending_changes[uri] = []
    endif
    Log(printf('SendDidChange: full text, uri=%s, version=%d, text_len=%d', uri, version, len(text)))
    Send({
      type: 'textDocument/didChange',
      id: NextId(),
      uri: uri,
      version: version,
      text: text,
    })
  endif
  s_doc_changedticks[uri] = getbufvar(bnr, 'changedtick', 0)
enddef

export def OnBufOpen()
  ClearStaleDecorations(bufnr('%'))
  Log(printf('OnBufOpen called: buf=%s, ft=%s, name=%s', bufnr('%'), &filetype, bufname('%')))
  if !s_initialized
    Log('OnBufOpen: not initialized')
    return
  endif
  var ft = &filetype
  if ft ==# '' || bufname('%') ==# ''
    Log(printf('OnBufOpen: empty ft or bufname, ft=%s, name=%s', ft, bufname('%')))
    return
  endif
  if !BufferServable()
    Log(printf('OnBufOpen: not servable, name=%s', bufname('%')))
    return
  endif
  var uri = BufUri()
  # Avoid sending duplicate didOpen for the same document
  if has_key(s_doc_versions, uri)
    Log(printf('OnBufOpen: document already opened, uri=%s', uri))
    return
  endif
  Log(printf('OnBufOpen: calling SendDidOpen, uri=%s', uri))
  SendDidOpen(bufnr('%'))
  RequestInlayHintsDebounced()
  RequestSemanticTokensDebounced()
enddef

export def OnBufEnter()
  ClearStaleDecorations(bufnr('%'))
  if !s_initialized || BufFt() ==# '' || BufUri() ==# 'file://'
        || !BufferServable()
    return
  endif
  # Inlay hints are pull-based. Re-requesting on buffer entry also makes live
  # Julia configuration changes visible after returning from simplecc.json.
  RequestInlayHintsDebounced()
  RequestSemanticTokensDebounced()
enddef

export def OnBufSave()
  if !s_initialized
    return
  endif
  var uri = BufUri()
  if uri ==# 'file://' || !BufferServable()
    return
  endif
  # didChange has to reach the server before the didSave that claims to be the
  # saved state of those very edits.
  FlushDidChange(bufnr('%'))
  var text = join(getline(1, '$'), "\n") .. "\n"
  Send({type: 'textDocument/didSave', id: NextId(), uri: uri, text: text})
  if IsRemoteConfigBuffer()
    # The remote simplecc.json was just written back.  SimpleRemote owns the
    # copy in g:vimrc_remote_simplecc_config: ask it to fetch the file again,
    # and it answers with User SimpleRemoteConfigChanged, which is where the
    # daemon gets the new configuration (OnRemoteConfigChanged).
    if exists('*g:VimrcRemoteReloadConfig') == 1
      call('g:VimrcRemoteReloadConfig', [])
    endif
  elseif IsActiveConfigBuffer()
    ReloadConfiguration()
  endif
  RequestInlayHintsDebounced()
  RequestSemanticTokensDebounced()
  # F12: Auto pull diagnostics if enabled
  if g:simplecc_pull_diagnostics
    PullDiagnostics()
  endif
enddef

export def OnBufClose(buffer: number = 0)
  var bnr = buffer > 0 ? buffer : bufnr('%')
  var uri = BufUri(bnr)
  UnregisterListener(bnr)
  StopFeatureTimers(bnr)
  ClearDecorationCaches(bnr)
  if has_key(s_bufword_cache, string(bnr))
    remove(s_bufword_cache, string(bnr))
  endif
  if uri ==# 'file://'
    return
  endif
  if s_initialized && has_key(s_doc_versions, uri)
    Send({type: 'textDocument/didClose', id: NextId(), uri: uri})
  endif
  if has_key(s_doc_versions, uri)
    remove(s_doc_versions, uri)
  endif
  var diag_key = DiagKey(uri)
  if has_key(s_diagnostics, diag_key)
    remove(s_diagnostics, diag_key)
    remove(s_diag_published, diag_key)
    remove(s_diag_path_generation, diag_key)
    s_diag_generation += 1
  endif
  DisplayDiagnostics(diag_key)
  if has_key(s_pending_changes, uri)
    remove(s_pending_changes, uri)
  endif
  if has_key(s_doc_changedticks, uri)
    remove(s_doc_changedticks, uri)
  endif
  if has_key(s_semtok_has_full, uri)
    remove(s_semtok_has_full, uri)
  endif
enddef

export def OnTextChanged()
  PrunePopupRequests()
  var pending_lens = !empty(filter(copy(s_codelens_executions),
    (_, execution) => execution.context.bufnr == bufnr('%')))
  # Text properties move with edits, but a moved hint/lens still describes an
  # old LSP snapshot. Never restore or execute that old snapshot after typing.
  ClearDecorationCaches(bufnr('%'))
  if !s_initialized
    return
  endif

  ScheduleDidChange(bufnr('%'))
  if mode() =~# '^i' && g:simplecc_signature_help && PopupCards()
    TriggerArgumentHint()
  endif
  if pending_lens
    # An awaiting codeLens/resolve must learn about this invalidation before
    # the normal edit debounce expires.
    FlushDidChange(bufnr('%'))
    RequestInlayHintsDebounced()
    RequestSemanticTokensDebounced()
  endif

  # TextChangedI is a more accurate completion trigger than relying only on
  # CursorMovedI. TriggerCompletion itself snapshots the cursor and changedtick,
  # so duplicate events collapse into one request.
  if mode() =~# '^i' && g:simplecc_auto_complete && !pumvisible()
    TriggerCompletion()
  endif
enddef

# ═════════════════════════════════════════════════════════
# Completion
# ═════════════════════════════════════════════════════════

export def OnCursorMovedI()
  PrunePopupRequests()
  # SimplePairs can step over an existing ')' without InsertCharPre.
  if s_sig_popup > 0 && getwinvar(s_sig_popup, 'simplecc_argument_hint', false)
      && col('.') > 1 && strpart(getline('.'), col('.') - 2, 1) ==# ')'
    CloseSignaturePopup()
  endif
  SnippetCheckRange()
  if !s_initialized || !g:simplecc_auto_complete
    return
  endif
  # Don't trigger completion if menu is open - prevent interference
  if pumvisible()
    return
  endif
  TriggerCompletion()
enddef

# Normal-mode cursor movement: auto-finish a snippet when the user leaves
# insert mode and navigates away from it, and drop stale document highlights.
# Cheap no-op otherwise.
export def OnCursorMoved()
  PrunePopupRequests()
  SnippetCheckRange()
  # A CursorMoved for the position just requested can arrive after the
  # mapping. Only a different anchor invalidates an in-flight reply.
  if empty(s_dochl_requests) || !CurrentHighlight(values(s_dochl_requests)[0])
    DocumentHighlightClear()
  endif
enddef

# Document highlights belong to the cursor position that requested them; leaving
# the buffer makes them stale.
export def OnBufLeave()
  OnPopupContextLeave()
  # Leaving a buffer inside the debounce window is exactly when its edits used
  # to be dropped; flush them while this buffer is still the current one.
  FlushDidChange(bufnr('%'))
  DocumentHighlightClear()
enddef

export def OnInsertLeave()
  s_comp_browse = false
  s_comp_closed_at = []
  s_comp_preview = {}
  s_popup_requests = {}
  CloseCompletionDocumentation()
  if s_comp_timer > 0
    timer_stop(s_comp_timer)
    s_comp_timer = 0
  endif
  if s_comp_resolve_timer > 0
    timer_stop(s_comp_resolve_timer)
    s_comp_resolve_timer = 0
  endif
  s_comp_requesting = false
  s_comp_resolve_pending = {}
  s_comp_resolve_key = ''
  s_comp_resolve_requested = {}
  s_comp_resolved_items = {}
  s_comp_original_line = ''
  if s_sig_timer > 0
    timer_stop(s_sig_timer)
    s_sig_timer = 0
  endif
  s_sig_depth = 0
  CloseSignaturePopup()
enddef

# Native hints observe the edit after insert mappings have finished. In
# particular, SimplePairs inserts both delimiters and moves back between them.
def TriggerArgumentHint()
  var column = col('.')
  if column < 2 || pumvisible() || get(b:, 'vimrc_large_file', false)
    return
  endif
  # A comma and its following space often arrive in one TextChangedI.
  # Only inspect a few bytes, including on long lines.
  var length = min([column - 1, 4])
  var delimiter = matchstr(strpart(getline('.'), column - 1 - length, length), '\m[(,]\s*$')
  if empty(delimiter)
    return
  endif
  # Keep the card still as the highlighted parameter advances. A nested
  # opening parenthesis starts a new call at a fresh screen position.
  var anchor = 0
  if delimiter[0] ==# ',' && s_sig_popup > 0 && getwinvar(s_sig_popup, 'simplecc_argument_hint', false)
    anchor = get(popup_getpos(s_sig_popup), 'col', 0)
  endif
  CloseSignaturePopup()
  if s_sig_timer > 0
    timer_stop(s_sig_timer)
  endif
  var source = [win_getid(), bufnr(), b:changedtick, line('.'), column]
  s_sig_timer = timer_start(ConfNumber('simplecc_complete_delay', 80), (_) => {
    s_sig_timer = 0
    if mode() !=# 'i' || source !=# [win_getid(), bufnr(), b:changedtick, line('.'), col('.')]
        || !s_initialized || !g:simplecc_signature_help || !PopupCards() || pumvisible()
        || empty(BufFt()) || !BufferServable() || !has_key(s_doc_versions, BufUri())
      return
    endif
    FlushDidChange(bufnr())
    RequestSignature(true, anchor)
  })
enddef

# Debounced signature help while typing.  InsertCharPre fires before the char
# is inserted, so the request is deferred until the cursor has moved past it.
def TriggerSignatureHelpDebounced()
  if s_sig_timer > 0
    timer_stop(s_sig_timer)
  endif
  var bnr = bufnr('%')
  s_sig_timer = timer_start(ConfNumber('simplecc_complete_delay', 80), (_) => {
    s_sig_timer = 0
    if !bufexists(bnr) || bufnr('%') != bnr || mode() !~# '^i'
      return
    endif
    SignatureHelp()
  })
enddef

export def OnInsertCharPre()
  var key = v:char

  # F14: signature help auto-trigger on '(' and ','; ')' at depth zero means
  # the call the popup described is finished, so the popup would be stale.
  if s_initialized && g:simplecc_signature_help && !PopupCards() && BufFt() !=# ''
    if key ==# '('
      s_sig_depth += 1
      TriggerSignatureHelpDebounced()
    elseif key ==# ','
      if s_sig_depth > 0 || s_sig_popup > 0
        TriggerSignatureHelpDebounced()
      endif
    elseif key ==# ')'
      s_sig_depth -= 1
      if s_sig_depth <= 0
        s_sig_depth = 0
        if s_sig_timer > 0
          timer_stop(s_sig_timer)
          s_sig_timer = 0
        endif
        CloseSignaturePopup()
      endif
    endif
  endif

  if !pumvisible()
    return
  endif

  # Keep filtering while entering an identifier. Whitespace and punctuation
  # close the old menu; TextChangedI can then request a context-triggered menu.
  if key =~# '\k'
    return
  endif

  feedkeys("\<C-e>", 'n')
enddef

def ResolveCompletionItem(key: string, generation: number, item_index: number, ft: string)
  s_comp_resolve_timer = 0
  if !pumvisible() || s_comp_resolve_key !=# key
    return
  endif
  if has_key(s_comp_resolved_items, key)
    ShowCompletionDocumentation(s_comp_resolved_items[key])
    return
  endif
  if has_key(s_comp_preview, key)
    # Some servers provide all useful information in the first response and
    # never implement resolve. Show it after the selection has settled.
    ShowCompletionDocumentation(s_comp_preview[key])
  endif
  if get(s_comp_resolve_requested, key, false)
    return
  endif
  var resolve_id = NextId()
  s_comp_resolve_pending[string(resolve_id)] = key
  s_comp_resolve_requested[key] = true
  Send({
    type: 'completionItem/resolve',
    id: resolve_id,
    languageId: ft,
    generation: generation,
    index: item_index,
  })
enddef

# These passive text windows have no masks, embedded terminals or custom input
# filters. Protocol-6 jterm hosts may paint them; Vim still owns their lifetime.
# Any future masked/nonrectangular surface must omit this opt-in marker.
def NativePopupsChanged()
  if exists('#User#JTermVim9PopupChanged')
    doautocmd <nomodeline> User JTermVim9PopupChanged
  endif
enddef

def DecorationsChanged()
  if exists('#User#SimpleCCDecorationsChanged')
    doautocmd <nomodeline> User SimpleCCDecorationsChanged
  endif
enddef

def PopupCards(): bool
  var protocol: any = get(g:, 'jterm_vim9_render_protocol', 0)
  return type(protocol) == v:t_number && protocol >= 7
    && get(g:, 'jterm_vim9_popup_cards', false) == true
    && get(g:, 'simplecc_popup_cards', 1) != 0
enddef

# Wrap only authenticated native cards. Vim remains the sole layout authority.
# Iterating a Vim string preserves combining marks without rescanning the
# prefix of a long documentation line for every character.
def PopupCardLines(lines: list<string>, width: number, words: bool = false): list<string>
  var result: list<string> = []
  for text in lines
    # Expand tabs using the source's display columns before wrapping. This
    # honors both tabstop and vartabstop and permits a tab to span wraps.
    var expanded = text
    if stridx(text, "\t") >= 0
      expanded = ''
      var column = 0
      for ch in text
        var cells = strdisplaywidth(ch, column)
        expanded ..= ch ==# "\t" ? repeat(' ', cells) : ch
        column += cells
      endfor
    endif
    if strdisplaywidth(expanded) <= width
      add(result, expanded)
      continue
    endif
    var current = ''
    for character in expanded
      if current !=# '' && strdisplaywidth(current .. character) > width
        # Keep short type names and words together. Retain spaces in the
        # preceding row so the original byte offsets still map to the card.
        var cut = words && character !~# '\s' ? match(current, '\S\+$') : -1
        if cut > 0 && strdisplaywidth(strpart(current, cut) .. character) <= width
              && strpart(current, 0, cut) =~# '\S'
          add(result, strpart(current, 0, cut))
          current = strpart(current, cut)
        else
          add(result, current)
          current = ''
        endif
      endif
      current ..= character
    endfor
    add(result, current)
  endfor
  return result
enddef

def CreateTextPopup(lines: list<string>, options: dict<any>, kind: string,
    atcursor: bool = true, spans: list<dict<any>> = []): number
  var rendered = lines
  if PopupCards()
    var width = max([1, min([get(options, 'maxwidth', 80), &columns - 5])])
    var completion = kind ==# 'completion_documentation' && get(options, 'fixed', false)
    # On a tight side of the menu, trade two padding cells for text without
    # increasing the card's footprint or obscuring the scrollbar.
    var inset = completion && width < 28 ? 1 : 2
    width += 2 * (2 - inset)
    rendered = PopupCardLines(lines, width, completion)
    options.border = [0, 0, 0, 0]
    options.padding = [1, inset, 1, inset]
    options.wrap = 0
    options.maxwidth = width
    options.highlight = 'SimpleCCPopupCard'
  endif
  var winid = atcursor ? popup_atcursor(rendered, options) : popup_create(rendered, options)
  if winid > 0
    simplecc#docs#Decorate(winid, lines, spans)
    setwinvar(winid, 'simplecc_popup_kind', kind)
    setwinvar(winid, 'jterm_native_popup', 1)
    if PopupCards()
      setwinvar(winid, 'jterm_native_popup_kind', kind)
    endif
  endif
  return winid
enddef

def NativeTextPopup(winid: number)
  if winid > 0
    NativePopupsChanged()
  endif
enddef

def VisibleOwnedPopups(): list<number>
  return filter([s_hover_popup, s_sig_popup, s_diag_popup], (_, id) =>
    id > 0 && !empty(popup_getpos(id)) && get(popup_getpos(id), 'visible', 0))
enddef

export def PopupVisible(): bool
  return !empty(VisibleOwnedPopups())
enddef

# This expression helper never mutates Vim state or consumes an absent popup's key.
export def PopupScrollKey(direction: number, fallback: string): string
  if !PopupVisible() || direction == 0
    return fallback
  endif
  return direction > 0 ? "\<Cmd>SimpleCCPopupScroll 3\<CR>"
    : "\<Cmd>SimpleCCPopupScroll -3\<CR>"
enddef

export def PopupCloseKey(fallback: string): string
  return PopupVisible() ? "\<Cmd>SimpleCCPopupClose\<CR>" : fallback
enddef

export def PopupScrollCommand(argument: string)
  if argument !~# '^[+-]\=\d\{1,6}$'
    echoerr 'SimpleCCPopupScroll requires an integer between -100 and 100'
    return
  endif
  PopupScroll(str2nr(argument))
enddef

export def PopupScroll(amount: number)
  var step = max([-100, min([100, amount])])
  for id in VisibleOwnedPopups()
    var position = popup_getpos(id)
    var total = len(getbufline(winbufnr(id), 1, '$'))
    var last = max([1, total - get(position, 'core_height', 1) + 1])
    popup_setoptions(id, {firstline: max([1, min([last, position.firstline + step])])})
  endfor
  NativePopupsChanged()
enddef

export def DocPin(): number
  var windows = VisibleOwnedPopups()
  if empty(windows)
    echo 'No SimpleCC documentation is visible'
    return 0
  endif
  # Signature takes priority when several passive cards coexist.
  var id = index(windows, s_sig_popup) >= 0 ? s_sig_popup : windows[0]
  var pinned = simplecc#docs#Pin(id)
  if pinned > 0
    PopupClose()
  endif
  return pinned
enddef

export def PopupClose()
  s_comp_resolve_key = ''
  OnPopupContextLeave()
  for id in [s_hover_popup, s_sig_popup, s_diag_popup]
    if id > 0 && !empty(popup_getpos(id))
      CloseDocumentationPopup(id)
    endif
  endfor
  s_hover_popup = 0
  s_sig_popup = 0
  s_diag_popup = 0
  NativePopupsChanged()
enddef

def NativeCompletion(): bool
  return get(g:, 'simplecc_native_completion', false)
    && PopupCards() && g:jterm_vim9_render_protocol >= 9
enddef

# pum_getpos() is zero-based and excludes the leading margin and scrollbar.
# Use a fixed screen anchor so the card does not follow the inserted word.
# Keep one clear column next to the menu and reserve room for card padding.
def CompletionAnchor(options: dict<any>): bool
  var menu = pum_getpos()
  if empty(menu)
    return false
  endif
  var right = menu.col + menu.width + (menu.scrollbar ? 1 : 0) + 1
  var left = max([0, menu.col - 2])
  var space = &columns - right
  var onRight = space >= 40 || space >= left
  var width = min([60, (onRight ? space : left) - 5])
  if width < 18
    # Narrow screen: use the free rows on the far side of the menu, never
    # between the menu and the insertion point.
    var below = menu.row >= screenrow()
    var room = below ? &lines - &cmdheight - menu.row - menu.height - 1 : menu.row - 1
    if room < 5 || &columns < 24
      return false
    endif
    options.pos = below ? 'topleft' : 'botleft'
    options.line = below ? menu.row + menu.height + 2 : menu.row - 1
    options.maxheight = min([options.maxheight, room - 2])
    options.maxwidth = min([60, &columns - 6])
    options.col = max([1, min([menu.col, &columns - options.maxwidth - 4])])
  else
    options.pos = onRight ? 'topleft' : 'topright'
    options.col = onRight ? right + 1 : left
    options.maxwidth = width
    var room = &lines - &cmdheight - menu.row
    if room < 5
      options.pos = onRight ? 'botleft' : 'botright'
      options.line = menu.row + menu.height
      room = options.line
    else
      options.line = menu.row + 1
    endif
    options.maxheight = min([options.maxheight, room - 2])
  endif
  options.fixed = true
  options.posinvert = false
  return options.maxheight > 0
enddef

def ShowCompletionDocumentation(item: dict<any>)
  var detail = get(item, 'detail', '')
  var doc = get(item, 'documentation', '')
  var text = detail
  if doc !=# ''
    text = text !=# '' ? text .. "\n\n" .. doc : doc
  endif

  var closed = s_hover_popup > 0
  if closed
    CloseDocumentationPopup(s_hover_popup)
    s_hover_popup = 0
  endif
  if text ==# '' || !pumvisible()
    if closed
      NativePopupsChanged()
    endif
    return
  endif

  var options: dict<any> = {
    border: [1, 1, 1, 1],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    padding: [0, 1, 0, 1],
    maxwidth: 60,
    maxheight: 15,
    pos: 'topleft',
    line: 'cursor-1',
    col: 'cursor+40',
    moved: 'any',
    highlight: 'Normal',
    borderhighlight: ['SimpleCCFloatBorder'],
  }
  if NativeCompletion() && !CompletionAnchor(options)
    if closed
      NativePopupsChanged()
    endif
    return
  endif
  s_hover_popup = CreateTextPopup(split(text, "\n", true), options, 'completion_documentation', false)
  NativeTextPopup(s_hover_popup)
enddef

# Completion documentation shares the hover slot; retire only its own kind.
def CloseCompletionDocumentation()
  if s_hover_popup > 0 && getwinvar(s_hover_popup, 'simplecc_popup_kind', '') ==# 'completion_documentation'
    CloseDocumentationPopup(s_hover_popup)
    s_hover_popup = 0
    NativePopupsChanged()
  endif
enddef

export def OnCompleteChanged()
  if !s_initialized
    return
  endif

  if s_comp_resolve_timer > 0
    timer_stop(s_comp_resolve_timer)
    s_comp_resolve_timer = 0
  endif

  var info = complete_info(['selected', 'items'])
  var sel = get(info, 'selected', -1)
  var items = get(info, 'items', [])
  # Early Vim 9.1 reverses complete_info().items on upward movement,
  # but 'selected' still indexes the list supplied to complete().
  if sel >= 0 && len(items) > 1
    var last = get(items[-1], 'user_data', {})
    if type(last) == v:t_dict && get(last, 'simplecc_first', false)
      sel = len(items) - 1 - sel
    endif
  endif
  var ci = sel < 0 ? {} : get(items, sel, {})
  var ud = get(ci, 'user_data', {})
  if type(ud) == v:t_dict
    var generation = get(ud, 'generation', 0)
    var item_index = get(ud, 'index', -1)
    if generation > 0 && item_index >= 0
      var key = printf('%d:%d', generation, item_index)
      if key !=# s_comp_resolve_key
        CloseCompletionDocumentation()
      endif
      s_comp_resolve_key = key
      var cached = has_key(s_comp_resolved_items, key)
      if cached && !NativeCompletion()
        ShowCompletionDocumentation(s_comp_resolved_items[key])
        return
      endif
      if !cached && get(s_comp_resolve_requested, key, false) && !has_key(s_comp_preview, key)
        return
      endif

      # A click can step through multiple Vim candidates in one input batch.
      # Even cached documentation should only be laid out at the final row.
      var ft = BufFt()
      var delay = ConfNumber('simplecc_complete_resolve_delay', 120)
      s_comp_resolve_timer = timer_start(cached ? min([delay, 25]) : delay,
        (_) => ResolveCompletionItem(key, generation, item_index, ft))
      return
    endif
  endif
  # No selection, a buffer word or another provider's menu.
  CloseCompletionDocumentation()
  s_comp_resolve_key = ''
enddef

def OnCompletionResolve(ev: dict<any>)
  var id = string(get(ev, 'id', 0))
  if !has_key(s_comp_resolve_pending, id)
    return
  endif
  var key = remove(s_comp_resolve_pending, id)
  var item = get(ev, 'item', {})
  if empty(item)
    return
  endif
  var preview = get(s_comp_preview, key, {})
  if !empty(preview)
    item = extend(copy(item), preview, 'keep')
  endif
  if key !=# ''
    s_comp_resolved_items[key] = item
  endif
  # Selection may have changed while the server was resolving the old item.
  # Cache every valid response, but only display the currently selected one.
  if key ==# s_comp_resolve_key && s_comp_resolve_timer == 0 && (empty(preview)
      || get(item, 'detail', '') !=# get(preview, 'detail', '')
      || get(item, 'documentation', '') !=# get(preview, 'documentation', ''))
    ShowCompletionDocumentation(item)
  endif
enddef

def TriggerCompletion()
  if s_comp_timer > 0
    timer_stop(s_comp_timer)
  endif

  var bnr = bufnr('%')
  var tick = b:changedtick
  var lnum = line('.')
  var ccol = col('.')
  s_comp_timer = timer_start(ConfNumber('simplecc_complete_delay', 80), (_) => {
    s_comp_timer = 0
    if mode() !~# '^i' || bufnr('%') != bnr || b:changedtick != tick
          || line('.') != lnum || col('.') != ccol
      return
    endif
    RequestCompletion(false)
  })
enddef

export def TriggerCompletionManual()
  if s_comp_timer > 0
    timer_stop(s_comp_timer)
  endif
  RequestCompletion(true)
enddef

# Smart <Tab>. Priority order, most specific first:
#   1. Completion menu open  -> advance/select the next candidate.
#   2. Active snippet         -> jump to the next placeholder.
#   3. Insert expansion        -> let SimpleEdit expand Julia Unicode input.
#   4. Completion context     -> request completion.
#   5. Otherwise              -> insert a literal <Tab> (indentation).
# Keeping the menu ahead of snippets means a popup that appears while editing a
# placeholder is still selectable with <Tab>.
export def SelectTabKey(): string
  if pumvisible()
    return s_comp_browse ? "\<Down>" : "\<C-n>"
  endif
  if s_snippet_active
    # Defer via <Cmd>: SnippetJump selects the placeholder with :normal, which
    # is forbidden under the textlock active while an <expr> mapping evaluates.
    return "\<Cmd>call simplecc#SnippetNext()\<CR>"
  endif
  # Keep this provider generic so SimpleCC remains independently installable.
  # SimpleEdit is auto-discovered when present; tests and other simple* tools
  # can provide the same zero-argument callback explicitly.
  var Provider = get(g:, 'SimpleCCTabExpansionProvider', null_function)
  var expansion = ''
  if exists('g:SimpleCCTabExpansionProvider') && type(Provider) == v:t_func
    expansion = Provider()
  elseif exists('g:loaded_simpleedit')
    expansion = simpleedit#UnicodeTab()
  endif
  if expansion !=# ''
    return expansion
  endif
  var byte_col = col('.') - 1
  var before = strpart(getline('.'), 0, byte_col)
  if !s_initialized || BufFt() ==# '' || byte_col <= 0
        || before ==# '' || before =~# '\s$'
    return "\<Tab>"
  endif
  # Menu is closed and the cursor is in a completion context.
  TriggerCompletionManual()
  return ''
enddef

# Smart <S-Tab>: mirror of SelectTabKey for backward movement.
export def SelectShiftTabKey(): string
  if pumvisible()
    return s_comp_browse ? "\<Up>" : "\<C-p>"
  endif
  if s_snippet_active
    return "\<Cmd>call simplecc#SnippetPrev()\<CR>"
  endif
  return "\<S-Tab>"
enddef

export def SelectDownKey(): string
  if pumvisible()
    # Menu is open, move down
    return s_comp_browse ? "\<Down>" : "\<C-n>"
  else
    # Menu is closed, move cursor down normally
    return "\<Down>"
  endif
enddef

export def SelectUpKey(): string
  if pumvisible()
    # Menu is open, move up
    return s_comp_browse ? "\<Up>" : "\<C-p>"
  else
    # Menu is closed, move cursor up normally
    return "\<Up>"
  endif
enddef

export def SelectEnterKey(): string
  if !pumvisible()
    return "\<CR>"
  endif

  var selected = get(complete_info(['selected']), 'selected', -1)
  # With completeopt=noselect, Enter must still insert a newline when the user
  # has not explicitly selected a candidate.
  return selected >= 0 ? "\<C-y>" : "\<C-e>\<CR>"
enddef

def SyncDocumentForCompletion()
  var bnr = bufnr('%')
  CancelChangeTimer(bnr)
  var uri = BufUri(bnr)
  if uri !=# 'file://' && get(s_doc_changedticks, uri, -1) != b:changedtick
    SendDidChange(bnr)
  endif
enddef

# col() and complete() speak bytes.  Vim9 `string[n]` / `string[a : b]` speak
# characters.  Mixing them on a line that already contains a multi-byte
# character walks off the identifier: the prefix sent to the server is the
# wrong slice, and complete() replaces the wrong byte range.
def CompletionContext(line_text: string, byte_col: number): dict<any>
  var empty = {ok: false, start: 0, prefix: '', trigger: ''}
  if byte_col <= 1
    return empty
  endif
  var before = strpart(line_text, 0, byte_col - 1)
  if before ==# '' || before =~ '\s$'
    return empty
  endif
  # matchstr() rather than an index walk so a multi-byte identifier is not
  # cut in half — the same construction OmniFunc() uses for findstart.
  var keyword = matchstr(before, '\m\k*$')
  var start = strlen(before) - strlen(keyword)
  var prev = start > 0 ? strcharpart(strpart(line_text, 0, start),
        strchars(strpart(line_text, 0, start)) - 1, 1) : ''
  var is_trigger = prev =~# '\m[^[:alnum:]_[:space:]]'
  return {
    ok: true,
    start: start,
    prefix: keyword,
    trigger: is_trigger ? prev : '',
  }
enddef

def CompletionPosition(): list<number>
  return [win_getid(), bufnr(), b:changedtick, line('.'), col('.')]
enddef

def RequestCompletion(manual: bool = false)
  # Accepting a word also fires TextChangedI. Do not reopen the same menu
  # at that exact edit. A deliberate Tab always requests a fresh list.
  if !manual && !empty(s_comp_closed_at) && s_comp_closed_at == CompletionPosition()
    return
  endif
  var ft = BufFt()
  if ft ==# '' || pumvisible()
    return
  endif

  var ccol = col('.')
  var line_text = getline('.')
  var ctx = CompletionContext(line_text, ccol)
  if !ctx.ok
    return
  endif
  var start = ctx.start
  var prefix = ctx.prefix
  var is_trigger = ctx.trigger !=# ''
  # A server can answer an empty argument with every in-scope identifier.
  # Give the signature the anchor until the user types a prefix or presses
  # Tab. Otherwise response order decides whether the hint is ever visible.
  if !manual && empty(prefix) && (ctx.trigger ==# '(' || ctx.trigger ==# ',')
      && g:simplecc_signature_help && PopupCards() && !get(b:, 'vimrc_large_file', false)
    return
  endif
  if strchars(prefix) < ConfNumber('simplecc_complete_min_chars', 1) && !is_trigger
    return
  endif
  var trigger_character = !manual && is_trigger ? ctx.trigger : ''
  var trigger_kind = manual
        ? 1
        : (trigger_character !=# '' ? 2 : 3)

  # Queue the latest buffer text before the completion request. Both messages
  # use the same Vim -> daemon channel, eliminating the stale-text window on
  # the editor side.
  SyncDocumentForCompletion()

  var uri = BufUri()
  var lnum = line('.') - 1
  var cchar = ByteOffsetToUtf16(line_text, ccol - 1)

  var id = NextId()
  s_comp_id = id
  s_comp_requesting = true
  s_comp_bufnr = bufnr('%')
  s_comp_changedtick = b:changedtick
  s_comp_line = line('.')
  s_comp_col = ccol
  s_comp_start_col = start
  s_comp_original_line = line_text
  s_comp_resolve_pending = {}
  s_comp_resolve_key = ''
  s_comp_resolve_requested = {}
  s_comp_resolved_items = {}

  var max_items = max([1, ConfNumber('simplecc_complete_max_items', 100, 1)])
  Send({
    type: 'textDocument/completion',
    id: id,
    uri: uri,
    languageId: ft,
    line: lnum,
    character: cchar,
    maxItems: max_items,
    triggerKind: trigger_kind,
    triggerCharacter: trigger_character,
    sortItems: get(g:, 'simplecc_complete_sort', 1) ? true : false,
  })
enddef

# Return the unique keyword list for buffer `bnr`, rebuilding it only when the
# buffer's changedtick moved since the last scan.  Buffers over 10000 lines
# are skipped entirely to keep completion latency bounded.
def BufferWordList(bnr: number): list<string>
  var info = getbufinfo(bnr)
  if empty(info) || info[0].linecount > 10000
    return []
  endif
  var key = string(bnr)
  var tick = getbufvar(bnr, 'changedtick', 0)
  var cached = get(s_bufword_cache, key, {})
  if !empty(cached) && get(cached, 'tick', -1) == tick
    return cached.words
  endif
  var words: list<string> = []
  var word_set: dict<bool> = {}
  for text in getbufline(bnr, 1, '$')
    for w in split(text, '\m\%(\k\)\@!.')
      if !has_key(word_set, w)
        word_set[w] = true
        add(words, w)
      endif
    endfor
  endfor
  s_bufword_cache[key] = {tick: tick, words: words}
  return words
enddef

# Append `w` to `out` when it is a new keyword match for `prefix`.  Shared by
# the cursor-outward current-buffer scan and the cached other-buffer scan.
def AppendWordMatch(w: string, prefix: string, lower_prefix: string,
    ic: bool, seen: dict<bool>, existing: dict<bool>, out: list<dict<any>>)
  # Skip words no longer than the prefix (this also drops the word the user
  # is currently typing).
  if strlen(w) <= strlen(prefix)
    return
  endif
  if ic ? stridx(tolower(w), lower_prefix) != 0 : stridx(w, prefix) != 0
    return
  endif
  var lw = ic ? tolower(w) : w
  if has_key(seen, lw) || has_key(existing, lw)
    return
  endif
  seen[lw] = true
  add(out, {
    word: w,
    abbr: w,
    menu: 'buf',
    dup: 1,
    icase: ic ? 1 : 0,
    user_data: {source: 'buffer'},
  })
enddef

# Collect keyword tokens from open buffers that start with `prefix`, skipping
# anything already offered by the language server (`existing`). Current-buffer
# lines are visited outward from the cursor so nearby, more relevant
# identifiers surface first and the scan stops as soon as `limit` candidates
# are found. Other loaded buffers of the same filetype contribute cross-file
# matches through a per-buffer word cache that is only rebuilt when a buffer's
# changedtick moved.  The current buffer is not cached: its changedtick moves
# on every keystroke while completing, so a cache could never be reused.
# Split one candidate line into keywords and append the matches.  Callers
# apply the substring pre-test inline: at ten thousand lines per keystroke the
# function call itself is a measurable share of the work, so it is only paid
# for lines that can actually contribute.
def ScanLineWords(text: string, prefix: string, lower_prefix: string, ic: bool,
    seen: dict<bool>, existing: dict<bool>, out: list<dict<any>>, limit: number)
  for w in split(text, '\m\%(\k\)\@!.')
    if len(out) >= limit
      return
    endif
    AppendWordMatch(w, prefix, lower_prefix, ic, seen, existing, out)
  endfor
enddef

def CollectBufferWords(prefix: string, existing: dict<bool>, limit: number): list<dict<any>>
  var out: list<dict<any>> = []
  if limit <= 0 || prefix ==# ''
    return out
  endif
  var ic = &ignorecase
  var lower_prefix = tolower(prefix)
  var seen: dict<bool> = {}
  var cur = line('.')

  # Current buffer, ordered by distance from the cursor.
  var cur_buf = bufnr('%')
  var cur_ft = &filetype
  var total = line('$')

  # The scan is bounded.  It used to read the whole buffer and split every
  # line on every keystroke; when the prefix matched nothing the early exit
  # never fired, so a 60k-line file cost roughly a second per character typed.
  # Lines are visited outward from the cursor, so the cap only ever costs the
  # most distant candidates.
  var max_scan = max([1, get(g:, 'simplecc_complete_buffer_max_lines', 2000)])
  var half = max_scan / 2 + 1
  var lo = max([1, cur - half])
  var hi = min([total, cur + half])
  var window = getbufline(cur_buf, lo, hi)

  # A word starting with `prefix` can only occur on a line that contains
  # `prefix` as a substring, so this test rejects nearly every line without
  # paying for the keyword split -- 12x cheaper when nothing matches, which is
  # exactly what happens while typing a new identifier.
  var scanned = 0
  var below = cur
  var above = cur - 1
  var text: string
  while len(out) < limit && scanned < max_scan && (below <= hi || above >= lo)
    if below <= hi
      text = get(window, below - lo, '')
      if text !=# '' && (ic ? stridx(tolower(text), lower_prefix) >= 0
                            : stridx(text, prefix) >= 0)
        ScanLineWords(text, prefix, lower_prefix, ic, seen, existing, out, limit)
      endif
      below += 1
      scanned += 1
    endif
    if len(out) >= limit || scanned >= max_scan
      break
    endif
    if above >= lo
      text = get(window, above - lo, '')
      if text !=# '' && (ic ? stridx(tolower(text), lower_prefix) >= 0
                            : stridx(text, prefix) >= 0)
        ScanLineWords(text, prefix, lower_prefix, ic, seen, existing, out, limit)
      endif
      above -= 1
      scanned += 1
    endif
  endwhile
  if len(out) >= limit
    return out
  endif

  # Other loaded same-filetype buffers, via the cached word lists.
  for b in getbufinfo({'buflisted': 1, 'bufloaded': 1})
    if len(out) >= limit
      break
    endif
    if b.bufnr == cur_buf || getbufvar(b.bufnr, '&filetype', '') !=# cur_ft
      continue
    endif
    for w in BufferWordList(b.bufnr)
      if len(out) >= limit
        break
      endif
      AppendWordMatch(w, prefix, lower_prefix, ic, seen, existing, out)
    endfor
  endfor
  return out
enddef

def OnCompletion(ev: dict<any>)
  if !s_comp_requesting
    return
  endif
  var id = get(ev, 'id', 0)
  if id != s_comp_id
    return
  endif
  s_comp_requesting = false

  # generation <= 0 means the server offered no completion (no capability or no
  # server for this filetype). Buffer-word completion can still fire below.
  var generation = get(ev, 'generation', 0)
  s_comp_generation = generation

  # A response is only valid for the exact editor snapshot that requested it.
  if mode() !~# '^i' || bufnr('%') != s_comp_bufnr
        || b:changedtick != s_comp_changedtick
        || line('.') != s_comp_line || col('.') != s_comp_col
    return
  endif

  var items = generation > 0 ? get(ev, 'items', []) : []

  var line_text = getline('.')
  var start = s_comp_start_col

  # Words already offered by the server, so buffer completion never duplicates
  # them. Keyed with the same case-folding used when matching buffer words.
  var existing: dict<bool> = {}
  s_comp_preview = {}
  var complete_items = ServerCompletionItems(items, generation, existing)

  # Supplement server results with keyword matches from open buffers. This also
  # provides completion before the server is ready or in files with no server.
  if g:simplecc_complete_buffer_words
    var prefix = start < s_comp_col - 1 ? line_text[start : s_comp_col - 2] : ''
    var buf_limit = max([0, g:simplecc_complete_buffer_max_items])
    extend(complete_items, CollectBufferWords(prefix, existing, buf_limit))
  endif

  if empty(complete_items)
    return
  endif

  if mode() ==# 'i'
    # Save original completeopt and configure
    var saved_completeopt = &completeopt
    try
      execute 'set completeopt=' .. CompletionCompleteopt(s_comp_preselect)
      complete_items[0].user_data.simplecc_first = true
      complete(start + 1, complete_items)
      s_comp_browse = NativeCompletion() && pumvisible()
    finally
      &completeopt = saved_completeopt
    endtry
  endif
enddef

# `noselect` is what makes <CR> insert a newline until the user picks a
# candidate.  A server that marked an item `preselect` is asking for the
# opposite — that item is the answer and <CR> should take it — so drop
# `noselect` for that one menu only.
def CompletionCompleteopt(preselect: bool): string
  return preselect ? 'menu,menuone,noinsert' : 'menu,menuone,noselect,noinsert'
enddef

# Build the popup-menu entries for one server reply.  Split out of
# OnCompletion so the LSP-field -> complete()-field mapping is testable without
# an insert-mode session; `existing` is filled with every offered word so the
# buffer-word fallback never duplicates one.
def ServerCompletionItems(items: list<any>, generation: number,
    existing: dict<bool>): list<dict<any>>
  s_comp_preselect = false
  var complete_items: list<dict<any>> = []
  var ic = &ignorecase
  var idx = 0
  var max_items = max([1, ConfNumber('simplecc_complete_max_items', 100, 1)])
  # The server's ranking hints: sortText (applied in the daemon, before the
  # max_items cut), filterText and preselect.  One switch covers all three
  # because they are one decision — trust the server's ranking or do not.
  var honour_hints = get(g:, 'simplecc_complete_sort', 1)
  var native = NativeCompletion()
  var preselected = -1
  for item in items
    if idx >= max_items
      break
    endif
    var word = get(item, 'insert_text', get(item, 'label', ''))
    var is_snippet = get(item, 'is_snippet', false)
    # For snippet items, show the label as word rather than raw snippet text
    if is_snippet
      word = get(item, 'label', word)
    endif
    var item_index = get(item, 'index', idx)
    var additional_edits = get(item, 'additional_text_edits', [])
    var ci: dict<any> = {
      word: word,
      abbr: get(item, 'label', ''),
      menu: get(item, 'kind', '') .. (is_snippet ? ' ~' : ''),
      dup: 1,
      icase: &ignorecase ? 1 : 0,
      user_data: {
        generation: generation,
        index: item_index,
        is_snippet: is_snippet,
        snippet_text: is_snippet ? get(item, 'insert_text', '') : '',
        text_edit: get(item, 'text_edit', {}),
        additional_text_edits: additional_edits,
        commit_characters: get(item, 'commit_characters', []),
      },
    }
    # LSP filterText is the text the server wants matched against what the user
    # typed; Vim only ever matches its own `word`.  When they differ — postfix
    # snippets, attribute completions, anything whose insertion text is not
    # what you type — Vim's prefix filter drops the item on the next keystroke.
    # `equal` (Vim 9.0.1051) keeps it in the menu and lets the server's own
    # filtering stand.
    if honour_hints && s_complete_has_equal
      var filter_text = get(item, 'filter_text', '')
      if filter_text !=# '' && filter_text !=# word
        ci.equal = 1
      endif
    endif
    var detail = get(item, 'detail', '')
    if detail !=# ''
      ci.info = detail
    endif
    var doc = get(item, 'documentation', '')
    if doc !=# ''
      ci.info = get(ci, 'info', '') !=# '' ? ci.info .. "\n\n" .. doc : doc
    endif
    if native
      # Preserve the insert word, snippet and LSP edit range. Only the
      # display columns belong to the menu. Keep Vim's info popup from
      # duplicating the native card when completeopt is restored.
      ci.kind = get(item, 'kind', '')
      ci.menu = is_snippet && ci.kind !=# 'Snippet' ? 'Snippet' : ''
      if has_key(ci, 'info')
        remove(ci, 'info')
        s_comp_preview[printf('%d:%d', generation, item_index)] = {
          detail: detail, documentation: doc}
      endif
    endif
    if honour_hints && preselected < 0 && get(item, 'preselect', false)
      preselected = len(complete_items)
    endif
    add(complete_items, ci)
    if word !=# ''
      existing[ic ? tolower(word) : word] = true
    endif
    idx += 1
  endfor

  # Vim can only preselect the first entry, so move the server's choice there
  # instead of reordering the rest of the ranked menu around it.
  if preselected > 0
    insert(complete_items, remove(complete_items, preselected), 0)
  endif
  s_comp_preselect = preselected >= 0
  return complete_items
enddef

# ═════════════════════════════════════════════════════════
# Hover
# ═════════════════════════════════════════════════════════

# Kept separate from sending so the same snapshot rules apply to manual and
# debounced requests. A replacement overwrites the previous kind in constant space.
def RememberPopupRequest(kind: string, id: number)
  s_popup_requests[kind] = {
    id: id, bufnr: bufnr('%'), winid: win_getid(),
    tick: b:changedtick, position: getcurpos()[1 : 2],
    insert: mode() =~# '^i',
  }
enddef

def PopupRequestCurrent(context: dict<any>): bool
  return !empty(context) && get(context, 'bufnr', -1) == bufnr('%')
    && get(context, 'winid', -1) == win_getid()
    && get(context, 'tick', -1) == b:changedtick
    && get(context, 'position', []) == getcurpos()[1 : 2]
    && get(context, 'insert', false) == (mode() =~# '^i')
enddef

def PrunePopupRequests()
  for kind in keys(s_popup_requests)
    if !PopupRequestCurrent(s_popup_requests[kind])
      remove(s_popup_requests, kind)
    endif
  endfor
enddef

def TakePopupRequest(kind: string, ev: dict<any>): bool
  var context = get(s_popup_requests, kind, {})
  # A late older response must not consume the newest request.
  if empty(context) || get(ev, 'id', 0) != context.id
    return false
  endif
  remove(s_popup_requests, kind)
  return PopupRequestCurrent(context)
enddef

# Also used for WinLeave: even another split of the same buffer owns a
# different popup anchor. Cancel a debounce before it can request in that split.
export def OnPopupContextLeave()
  if !empty(s_ws_source)
    CloseWsSearch()
  endif
  s_dochl_requests = {}
  CloseActionMenu()
  s_action_requests = {}
  s_action_executions = {}
  s_popup_requests = {}
  if s_sig_timer > 0
    timer_stop(s_sig_timer)
    s_sig_timer = 0
  endif
enddef

# Internal replacement/closure sends its own single ready notification.
def CloseDocumentationPopup(id: number)
  s_closing_documentation_popup = true
  try
    popup_close(id)
  finally
    s_closing_documentation_popup = false
  endtry
enddef

def DocumentationPopupClosed(kind: string, id: number, result: any)
  if s_closing_documentation_popup
    return
  endif
  if kind ==# 'hover' && s_hover_popup == id
    s_hover_popup = 0
  elseif kind ==# 'signature' && s_sig_popup == id
    s_sig_popup = 0
  else
    return
  endif
  if has_key(s_popup_requests, kind)
    remove(s_popup_requests, kind)
  endif
  NativePopupsChanged()
enddef

export def Hover()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif

  var id = NextId()
  RememberPopupRequest('hover', id)
  Send({
    type: 'textDocument/hover',
    id: id,
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
  })
enddef

def OnHover(ev: dict<any>)
  if !TakePopupRequest('hover', ev)
    return
  endif
  var contents = get(ev, 'contents', '')
  if contents ==# '' || type(contents) == v:t_none
    # The shared slot may now hold completion documentation. An empty hover
    # refresh retires only the hover it replaces, after request validation.
    if s_hover_popup > 0 && getwinvar(s_hover_popup, 'simplecc_popup_kind', '') ==# 'hover'
      CloseDocumentationPopup(s_hover_popup)
      s_hover_popup = 0
      NativePopupsChanged()
    endif
    echo 'No hover information'
    return
  endif

  # Close previous
  if s_hover_popup > 0
    CloseDocumentationPopup(s_hover_popup)
  endif

  var lines = split(contents, "\n", true)
  s_hover_popup = CreateTextPopup(lines, {
    border: [1, 1, 1, 1],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    padding: [0, 1, 0, 1],
    maxwidth: 80,
    maxheight: 20,
    close: 'click',
    moved: 'any',
    callback: (id, result) => DocumentationPopupClosed('hover', id, result),
  }, 'hover')

  # Markdown-like syntax for the popup buffer
  var winbuf = winbufnr(s_hover_popup)
  setbufvar(winbuf, '&filetype', 'markdown')
  setbufvar(winbuf, '&syntax', 'markdown')
  NativeTextPopup(s_hover_popup)
enddef

# ═════════════════════════════════════════════════════════
# Go to Definition
# ═════════════════════════════════════════════════════════

def RememberNavigationContext(id: number)
  s_navigation_contexts[string(id)] = {
    winid: win_getid(),
    bufnr: bufnr('%'),
  }
enddef

def TakeNavigationContext(ev: dict<any>): dict<any>
  var key = string(get(ev, 'id', 0))
  if has_key(s_navigation_contexts, key)
    return remove(s_navigation_contexts, key)
  endif
  return {winid: win_getid(), bufnr: bufnr('%')}
enddef

def GoToNavigationWindow(context: dict<any>): bool
  var winid = get(context, 'winid', 0)
  if winid > 0 && win_gotoid(winid)
    return true
  endif

  # If the original split was closed while the request was pending, prefer
  # another window showing the request buffer before falling back to the
  # user's current window.
  var bufnr = get(context, 'bufnr', 0)
  if bufnr > 0
    var wins = win_findbuf(bufnr)
    if !empty(wins) && win_gotoid(wins[0])
      return true
    endif
  endif
  return &buftype !=# 'quickfix'
enddef

export def Definition()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif

  var id = NextId()
  RememberNavigationContext(id)
  Send({
    type: 'textDocument/definition',
    id: id,
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
    symbol: expand('<cword>'),
  })
enddef

def OnDefinition(ev: dict<any>)
  var context = TakeNavigationContext(ev)
  var locs = get(ev, 'locations', [])
  if empty(locs)
    echo 'No definition found'
    return
  endif

  if len(locs) == 1
    JumpToLocation(locs[0], context)
  else
    LocationsToQuickfix(locs, 'Definition', context)
  endif
enddef

# ═════════════════════════════════════════════════════════
# References
# ═════════════════════════════════════════════════════════

export def References()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif

  var id = NextId()
  RememberNavigationContext(id)
  Send({
    type: 'textDocument/references',
    id: id,
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
  })
enddef

def OnReferences(ev: dict<any>)
  var context = TakeNavigationContext(ev)
  var locs = get(ev, 'locations', [])
  if empty(locs)
    echo 'No references found'
    return
  endif

  LocationsToQuickfix(locs, 'References', context)
enddef

# ═════════════════════════════════════════════════════════
# Code Action
# ═════════════════════════════════════════════════════════

# The LSP range covering whole lines line1..line2, in UTF-16 units.  It ends
# at the last line's end rather than at column 0 of the next line, so a
# selection that reaches the final line of the buffer is still expressible.
def LineRange(line1: number, line2: number): dict<number>
  var first = max([1, min([line1, line2])])
  var last = min([line('$'), max([line1, line2])])
  return {
    line: first - 1,
    character: 0,
    end_line: last - 1,
    end_character: ByteOffsetToUtf16(getline(last), strlen(getline(last))),
  }
enddef

# LSP end positions are exclusive. Empty diagnostics (e.g. insertion points)
# still match their exact anchor. A line selection retains the full line scope.
def AtDiagnostic(item: dict<any>, row: number, column: number): bool
  var start = get(item, 'line', 0)
  var col = get(item, 'character', 0)
  var finish = get(item, 'end_line', start)
  var endcol = get(item, 'end_character', col)
  return (row == start && column == col)
    || ((row > start || (row == start && column >= col))
      && (row < finish || (row == finish && column < endcol)))
enddef

def RangeDiagnostics(range: dict<number>, range_given: bool): list<dict<any>>
  return filter(AllDiagnostics(BufDiagKey(), bufnr()), (_, item) => range_given
    ? get(item, 'end_line', get(item, 'line', 0)) >= range.line && get(item, 'line', 0) <= range.end_line
    : AtDiagnostic(item, range.line, range.character))
enddef

def ActionReady(): bool
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return false
  endif
  if !s_action_identity
    echom '[SimpleCC] update jvide-daemon for safe code actions'
    return false
  endif
  return true
enddef

export def CodeAction(range_given: bool = false, line1: number = 0, line2: number = 0)
  if !ActionReady()
    return
  endif
  var range: dict<number>
  if range_given
    range = LineRange(line1, line2)
  else
    var lnum = line('.') - 1
    var cchar = CursorUtf16()
    range = {line: lnum, character: cchar, end_line: lnum, end_character: cchar}
  endif
  RequestCodeAction(range, range_given, RangeDiagnostics(range, range_given))
enddef

# The selected row comes from DiagnosticSnapshot(buf, true). Resolve its
# original diagnostic again rather than trusting coordinates or text supplied
# by the caller. Server data never needs to reach a picker or preview buffer.
export def CodeActionForDiagnostic(item: dict<any>): bool
  if !ActionReady() || !DiagnosticCurrent(item) || !BufferServable()
    return false
  endif
  var server = item.server
  if server ==# '' || (!empty(s_server_primary_filetypes)
      && index(get(s_server_primary_filetypes, server, []), BufFt()) < 0)
    return false
  endif
  var raw = s_diagnostics[BufDiagKey()][server][item.diagnostic_id[2]]
  var range = {line: raw.line, character: raw.character,
    end_line: get(raw, 'end_line', raw.line), end_character: get(raw, 'end_character', raw.character)}
  RequestCodeAction(range, false, [raw], item)
  return true
enddef

def RequestCodeAction(range: dict<number>, range_given: bool, diagnostics: list<dict<any>>,
    item: dict<any> = {})
  CloseActionMenu()
  SyncDecorationDocument(bufnr())
  var id = NextId()
  var ft = BufFt()
  var uri = BufUri()
  s_action_requests = {[string(id)]: {
    ft: ft, bufnr: bufnr('%'), winid: win_getid(), uri: uri,
    tick: b:changedtick, position: getcurpos()[1 : 2], generation: id,
    epoch: s_daemon_generation,
    range: range, range_given: range_given,
    selection: [getpos("'<"), getpos("'>")],
    diagnostic: deepcopy(item),
  }}
  var req: dict<any> = {
    type: 'textDocument/codeAction',
    id: id,
    uri: uri,
    languageId: ft,
    line: range.line,
    character: range.character,
    end_line: range.end_line,
    end_character: range.end_character,
    diagnostics: diagnostics,
  }
  if !empty(item)
    req.diagnostic_server = item.server
  endif
  Send(req)
enddef

# Every menu owns its request context and immutable action snapshot. A newer
# response can never change what an older popup's callback would execute.
def CloseActionMenu()
  if s_action_popup > 0 && !empty(popup_getpos(s_action_popup))
    popup_close(s_action_popup)
  endif
  s_action_popup = 0
enddef

def ActionContextCurrent(context: dict<any>): bool
  return !empty(context) && context.epoch == s_daemon_generation
    && context.bufnr == bufnr('%')
    && context.winid == win_getid() && context.uri == BufUri()
    && context.ft ==# BufFt()
    && context.tick == b:changedtick
    && context.position == getcurpos()[1 : 2]
    && (empty(context.diagnostic) || DiagnosticCurrent(context.diagnostic))
    && (!context.range_given
      || context.selection == [getpos("'<"), getpos("'>")])
enddef

def OnCodeAction(ev: dict<any>)
  var key = string(get(ev, 'id', 0))
  var context = get(s_action_requests, key, {})
  if empty(context) || get(ev, 'generation', 0) != context.generation
    return
  endif
  remove(s_action_requests, key)
  if !ActionContextCurrent(context)
    return
  endif
  var actions = deepcopy(get(ev, 'actions', []))
  if empty(actions)
    echo 'No code actions available'
    return
  endif

  var items: list<string> = []
  for action in actions
    var kind: any = get(action, 'kind', '')
    if type(kind) != v:t_string
      kind = ''
    endif
    var title = get(action, 'title', '')
    add(items, kind !=# '' ? '[' .. kind .. '] ' .. title : title)
  endfor

  CloseActionMenu()
  s_action_popup = popup_menu(items, {
    title: ' Code Actions ',
    border: [1, 1, 1, 1],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    padding: [0, 1, 0, 1],
    callback: (id, result) => OnActionSelected(id, result, context, actions),
  })
enddef

def OnActionSelected(id: number, result: number, context: dict<any>,
    actions: list<dict<any>>)
  if id != s_action_popup
    return
  endif
  s_action_popup = 0
  if result <= 0 || result > len(actions) || !ActionContextCurrent(context)
    return
  endif

  var action_index: any = get(actions[result - 1], 'index', -1)
  if type(action_index) != v:t_number || action_index < 0
    return
  endif
  var execution_id = NextId()
  s_action_executions = {[string(execution_id)]: deepcopy(context)}
  Send({
    type: 'textDocument/executeAction',
    id: execution_id,
    languageId: context.ft,
    generation: context.generation,
    uri: context.uri,
    index: action_index,
  })
enddef

# A returned edit must still belong to the document that the user selected.
# Server-initiated edits and other feature replies use their existing handlers.
def OnExecuteAction(ev: dict<any>)
  if TakeActionExecution(ev) && has_key(ev, 'edit')
    OnApplyEdit(ev)
  endif
enddef

def TakeActionExecution(ev: dict<any>): bool
  var key = string(get(ev, 'id', 0))
  if !has_key(s_action_executions, key)
    return false
  endif
  var context = remove(s_action_executions, key)
  return get(ev, 'generation', 0) == context.generation
    && get(ev, 'uri', '') ==# context.uri && ActionContextCurrent(context)
enddef

# ═════════════════════════════════════════════════════════
# Formatting
# ═════════════════════════════════════════════════════════

# Without a range this formats the whole document, as it always has.  Over a
# selection it uses textDocument/rangeFormatting; the reply is the same shape,
# so the edits are applied by the same handler.
export def Format(range_given: bool = false, line1: number = 0, line2: number = 0)
  var uri = BufUri()
  var ft = BufFt()
  Log(printf('Format called: uri=%s, ft=%s, has_version=%d', uri, ft, has_key(s_doc_versions, uri)))
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif

  # Ensure document is opened before formatting
  EnsureDocumentOpened()

  var id = NextId()
  Log(printf('Format: sending formatting request, id=%d, range=%d',
    id, range_given ? 1 : 0))
  # Formatting edits are position-sensitive.  Record the buffer they belong
  # to: a reply that lands after a gd / window switch used to ApplyTextEdits
  # on whatever was current, silently rewriting the wrong file.
  s_format_requests = {[string(id)]: {
    bufnr: bufnr('%'),
    changedtick: b:changedtick,
  }}
  if range_given
    var range = LineRange(line1, line2)
    Send({
      type: 'textDocument/rangeFormatting',
      id: id,
      uri: uri,
      languageId: ft,
      line: range.line,
      character: range.character,
      end_line: range.end_line,
      end_character: range.end_character,
      tab_size: &tabstop,
      insert_spaces: &expandtab,
    })
    return
  endif
  Send({
    type: 'textDocument/formatting',
    id: id,
    uri: uri,
    languageId: ft,
    tab_size: &tabstop,
    insert_spaces: &expandtab,
  })
enddef

def OnFormatting(ev: dict<any>)
  var key = string(get(ev, 'id', 0))
  if !has_key(s_format_requests, key)
    return
  endif
  var req = remove(s_format_requests, key)
  var bnr = req.bufnr
  if !bufexists(bnr) || getbufvar(bnr, 'changedtick', -1) != req.changedtick
    Log('formatting: dropped stale reply for buffer ' .. bnr)
    return
  endif
  var edits = get(ev, 'edits', [])
  if empty(edits)
    echo 'No formatting changes'
    return
  endif
  for edit in edits
    Log(printf('Format edit: line %d-%d, char %d-%d: %s', get(edit, 'line', 0), get(edit, 'end_line', 0), get(edit, 'character', 0), get(edit, 'end_character', 0), json_encode(edit)))
  endfor
  ApplyTextEdits(bnr, edits)
  echo printf('Applied %d edits', len(edits))
enddef

# ═════════════════════════════════════════════════════════
# Rename
# ═════════════════════════════════════════════════════════

# True only for the current initialized daemon, never guessed from version.
export def FileRenameAvailable(): bool
  return s_initialized && s_file_rename
enddef

export def Rename()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif

  var uri = BufUri()
  var ft = BufFt()
  var lnum = line('.') - 1
  var col16 = CursorUtf16()
  var bnr = bufnr('%')
  var word = expand('<cword>')

  # Validate the position first; the server also supplies the exact symbol
  # range, which often differs from <cword> (fields, qualified names).
  SendWithCb({
    type: 'textDocument/prepareRename',
    id: NextId(),
    uri: uri,
    languageId: ft,
    line: lnum,
    character: col16,
  }, (ev) => {
    if get(ev, 'type', '') ==# 'error'
      echohl ErrorMsg
      echom '[SimpleCC] rename failed: ' .. get(ev, 'message', 'unknown error')
      echohl None
      return
    endif
    var result: any = get(ev, 'result', v:null)
    if type(result) != v:t_dict
      echohl WarningMsg
      echom '[SimpleCC] this symbol cannot be renamed here'
      echohl None
      return
    endif

    var placeholder = get(result, 'placeholder', '')
    if placeholder ==# '' && !get(result, 'default_behavior', false)
        && get(result, 'line', -1) == get(result, 'end_line', -2)
      var line_text = get(getbufline(bnr, get(result, 'line', 0) + 1), 0, '')
      if line_text !=# ''
        var sc = Utf16ToByteOffset(line_text, get(result, 'character', 0))
        var ec = Utf16ToByteOffset(line_text, get(result, 'end_character', 0))
        placeholder = strpart(line_text, sc, ec - sc)
      endif
    endif
    if placeholder ==# ''
      placeholder = word
    endif

    # Leave the channel-callback context before prompting the user.
    var tick = getbufvar(bnr, 'changedtick', -1)
    timer_start(0, (_) => PromptRename(uri, ft, lnum, col16, placeholder, bnr, tick))
  })
enddef

def PromptRename(uri: string, ft: string, lnum: number, col16: number,
    placeholder: string, bnr: number, tick: number)
  # The position was captured before the prepareRename round-trip; edits in
  # the meantime would make the rename fire at stale coordinates.
  if !bufexists(bnr) || getbufvar(bnr, 'changedtick', -1) != tick
    echohl WarningMsg
    echom '[SimpleCC] buffer changed during rename; try again'
    echohl None
    return
  endif

  inputsave()
  var new_name = input('Rename to: ', placeholder)
  inputrestore()
  if new_name ==# '' || new_name ==# placeholder
    return
  endif

  Send({
    type: 'textDocument/rename',
    id: NextId(),
    uri: uri,
    languageId: ft,
    line: lnum,
    character: col16,
    newName: new_name,
  })
enddef

# ═════════════════════════════════════════════════════════
# Signature Help
# ═════════════════════════════════════════════════════════

export def SignatureHelp()
  if s_sig_timer > 0
    timer_stop(s_sig_timer)
    s_sig_timer = 0
  endif
  RequestSignature(false)
enddef

def RequestSignature(compact: bool, anchor: number = 0)
  if !s_initialized
    return
  endif

  var id = NextId()
  RememberPopupRequest('signature', id)
  s_popup_requests.signature.compact = compact
  s_popup_requests.signature.anchor = anchor
  Send({
    type: 'textDocument/signatureHelp',
    id: id,
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
  })
enddef

def OnSignatureHelp(ev: dict<any>)
  var request = get(s_popup_requests, 'signature', {})
  var compact = get(request, 'compact', false)
  var anchor = get(request, 'anchor', 0)
  if !TakePopupRequest('signature', ev)
    return
  endif
  var sigs = get(ev, 'signatures', [])
  if type(sigs) != v:t_list || empty(sigs)
    CloseSignaturePopup()
    return
  endif

  var sig = sigs[0]
  var label = get(sig, 'label', '')
  # Never turn an automatic hint into a scrolling document over the code.
  # Explicit signature help below retains all overloads and documentation.
  if compact && (!PopupCards() || !g:simplecc_signature_help || pumvisible()
      || empty(label) || label =~# '[[:cntrl:]]' || strdisplaywidth(label) > min([80, &columns - 5]))
    return
  endif
  var lines = [label]
  var spans: list<dict<any>> = []
  var overload_count = get(sig, 'overload_count', len(sigs))
  if !compact && overload_count > 1
    add(lines, printf('Overload %d / %d', get(sig, 'overload_index', 0) + 1, overload_count))
  endif

  var params = get(sig, 'parameters', [])
  var active = get(sig, 'active_parameter', -1)
  if active >= 0 && active < len(params)
    var plabel = get(params[active], 'label', '')
    var byte_range = get(params[active], 'byte_range', [])
    if type(byte_range) == v:t_list && len(byte_range) == 2
        && type(byte_range[0]) == v:t_number && type(byte_range[1]) == v:t_number
        && byte_range[0] >= 0 && byte_range[1] > byte_range[0]
        && strpart(label, byte_range[0], byte_range[1] - byte_range[0]) ==# plabel
      add(spans, {line: 1, start: byte_range[0], end: byte_range[1]})
    else
      # Older daemons lack offsets. Resolve each repeated label in order.
      var after = stridx(label, '(') + 1
      for n in range(active + 1)
        var parameter_label = get(params[n], 'label', '')
        var at = parameter_label ==# '' ? -1 : stridx(label, parameter_label, after)
        if at >= 0
          after = at + strlen(parameter_label)
          if n == active
            add(spans, {line: 1, start: at, end: after})
          endif
        endif
      endfor
    endif
    var pdoc = get(params[active], 'documentation', '')
    if !compact && pdoc !=# ''
      add(lines, '')
      add(lines, plabel .. ': ' .. pdoc)
    endif
  endif

  var doc = get(sig, 'documentation', '')
  if !compact && doc !=# ''
    add(lines, '')
    extend(lines, split(doc, "\n"))
  endif

  # The replacement's registration sends one refresh after it is ready.
  CloseSignaturePopup(false)
  s_sig_popup = CreateTextPopup(lines, {
    border: [1, 1, 1, 1],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    padding: [0, 1, 0, 1],
    maxwidth: 80,
    maxheight: 10,
    pos: 'botleft',
    line: 'cursor-1',
    col: anchor > 0 ? anchor : 'cursor',
    moved: compact ? [line('.'), col('.'), 2147483647] : [0, 0, 0],
    close: 'none',
    callback: (id, result) => DocumentationPopupClosed('signature', id, result),
  }, 'signature', true, spans)
  if compact && s_sig_popup > 0
    setwinvar(s_sig_popup, 'simplecc_argument_hint', true)
  endif
  NativeTextPopup(s_sig_popup)
enddef

def CloseSignaturePopup(notify_native: bool = true)
  if has_key(s_popup_requests, 'signature')
    remove(s_popup_requests, 'signature')
  endif
  if s_sig_popup > 0
    CloseDocumentationPopup(s_sig_popup)
    s_sig_popup = 0
    if notify_native
      NativePopupsChanged()
    endif
  endif
enddef

# ═════════════════════════════════════════════════════════
# Diagnostics
# ═════════════════════════════════════════════════════════

# The key under which diagnostics for `uri` are stored and looked up.  Going
# through the resolved path means the daemon's URI spelling and Vim's own never
# have to agree.
def DiagKey(uri: string): string
  return UriToPath(uri)
enddef

def BufDiagKey(buffer: number = 0): string
  return DiagKey(BufUri(buffer))
enddef

def DiagSources(): list<string>
  var raw = get(g:, 'simplecc_diag_sources', [])
  if type(raw) == v:t_string
    return raw ==# '' ? [] : [raw]
  endif
  if type(raw) != v:t_list
    return []
  endif
  var out: list<string> = []
  for name in raw
    if type(name) == v:t_string && name !=# ''
      add(out, name)
    endif
  endfor
  return out
enddef

# Publication identity includes the daemon and the active remote connection.
# A delayed report received before a buffer was loaded cannot anchor a fix.
def DiagnosticStamp(bnr: number): list<any>
  return bnr > 0 && bufloaded(bnr)
    ? [bnr, getbufvar(bnr, 'changedtick'), getbufvar(bnr, '&filetype'),
        s_daemon_generation, get(RemoteWorkspace(), 'id', -1)] : []
enddef

# Every diagnostic known for `path`, merged across the servers that published
# them.  With more than one publisher the merged list is put back into
# navigation order unless the caller only needs a linear scan. A single
# publisher keeps the server's own order untouched.
def AllDiagnostics(path: string, fresh_buf: number = 0, detailed: bool = false,
    ordered: bool = true): list<dict<any>>
  var by_server = get(s_diagnostics, path, {})
  if empty(by_server)
    return []
  endif
  var sources = DiagSources()
  var stamp = DiagnosticStamp(fresh_buf)
  var merged: list<dict<any>> = []
  var publishers = 0
  for server in sort(keys(by_server))
    if fresh_buf > 0 && s_diag_published[path][server].stamp !=# stamp
      continue
    endif
    if !empty(sources) && index(sources, server) < 0
      continue
    endif
    if detailed
      extend(merged, mapnew(by_server[server], (slot, item) =>
        extendnew(item, {_server: server, _slot: slot})))
    else
      extend(merged, by_server[server])
    endif
    publishers += 1
  endfor
  if ordered && publishers > 1
    sort(merged, CompareDiagnosticNavigation)
  endif
  return merged
enddef

def OnDiagnostics(ev: dict<any>)
  var path = DiagKey(get(ev, 'uri', ''))
  # An older daemon sends no server name; one anonymous bucket then behaves
  # exactly like the previous flat store.
  var server = get(ev, 'server', '')
  var items = get(ev, 'items', [])
  var by_server = get(s_diagnostics, path, {})
  var bnr = BufnrForPath(path)
  var published = get(s_diag_published, path, {})
  var changed = false
  if empty(items)
    # Keeping an empty bucket would make Health() and :SimpleCCDiagnostics!
    # report files that have nothing wrong with them.
    if has_key(by_server, server)
      remove(by_server, server)
      remove(published, server)
      changed = true
    endif
  else
    var stamp = DiagnosticStamp(bnr)
    changed = !has_key(by_server, server) || published[server].stamp !=# stamp
      || by_server[server] !=# items
    by_server[server] = items
    if changed
      published[server] = {stamp: stamp, id: s_diag_generation + 1}
    endif
  endif
  if empty(by_server)
    if has_key(s_diagnostics, path)
      remove(s_diagnostics, path)
      remove(s_diag_published, path)
    endif
  else
    s_diagnostics[path] = by_server
    s_diag_published[path] = published
  endif
  if changed
    s_diag_generation += 1
    if empty(by_server)
      remove(s_diag_path_generation, path)
    else
      s_diag_path_generation[path] = s_diag_generation
    endif
  endif
  DisplayDiagnostics(path, bnr)
enddef

# Observers must not interrupt a diagnostic publish or document close.
def DiagnosticsChanged()
  try
    silent doautocmd <nomodeline> User SimpleCCDiagnosticsChanged
  catch
  endtry
enddef

def DisplayDiagnostics(path: string, bufnr: number = BufnrForPath(path))
  # Find buffer.  bufnr({name}) is a pattern match, so a path holding `.`
  # would otherwise paint signs onto a different buffer (and PathLine() would
  # read that buffer's text for UTF-16 columns).
  if bufnr < 0
    return
  endif

  # Clear old signs
  sign_unplace('simplecc', {buffer: bufnr})

  var items = AllDiagnostics(path)
  # Cache per-buffer severity counts (of the unfiltered set) so statuslines can
  # read b:simplecc_diag_counts without recounting on every redraw.
  setbufvar(bufnr, 'simplecc_diag_counts', CountDiagnostics(items))
  # Filter by minimum severity level
  var min_sev = ConfNumber('simplecc_diag_min_severity', 4)
  items = filter(copy(items), (_, v) => get(v, 'severity', 3) <= min_sev)
  var sign_id = 1

  for item in items
    var sev = get(item, 'severity', 3)
    var sname = 'SimpleCCInfo'
    if sev == 1
      sname = 'SimpleCCError'
    elseif sev == 2
      sname = 'SimpleCCWarn'
    elseif sev == 4
      sname = 'SimpleCCHint'
    endif

    var lnum = get(item, 'line', 0) + 1
    if lnum > 0
      try
        sign_place(sign_id, 'simplecc', sname, bufnr, {lnum: lnum})
      catch
      endtry
      sign_id += 1
    endif
  endfor

  # Update text properties for underlines
  UpdateDiagHighlights(bufnr, items)

  # Virtual text diagnostics
  DisplayVirtualDiag(bufnr, items)
  DiagnosticsChanged()
enddef

def UpdateDiagHighlights(bufnr: number, items: list<dict<any>>)
  # Remove old highlights
  var hl_types = ['SimpleCCErrorHL', 'SimpleCCWarnHL', 'SimpleCCInfoHL', 'SimpleCCHintHL']
  for ht in hl_types
    try
      prop_type_add(ht, {bufnr: bufnr, highlight: ht, priority: 100})
    catch
      # Already exists
    endtry
    try
      prop_remove({type: ht, bufnr: bufnr, all: true})
    catch
    endtry
  endfor

  for item in items
    var sev = get(item, 'severity', 3)
    var ht = 'SimpleCCInfoHL'
    if sev == 1
      ht = 'SimpleCCErrorHL'
    elseif sev == 2
      ht = 'SimpleCCWarnHL'
    elseif sev == 4
      ht = 'SimpleCCHintHL'
    endif

    var sl = get(item, 'line', 0) + 1
    var el = get(item, 'end_line', get(item, 'line', 0)) + 1
    var start_line = get(getbufline(bufnr, sl), 0, '')
    var end_line = get(getbufline(bufnr, el), 0, '')
    var sc = Utf16LineColumn(start_line, get(item, 'character', 0))
    var ec = Utf16LineColumn(end_line, get(item, 'end_character', 0))
    if sl > 0 && sc > 0 && el > 0 && ec > 0
      try
        if sl == el
          prop_add(sl, sc, {type: ht, end_col: ec, bufnr: bufnr})
        else
          prop_add(sl, sc, {type: ht, end_lnum: el, end_col: ec, bufnr: bufnr})
        endif
      catch
      endtry
    endif
  endfor
enddef

def CountDiagnostics(items: list<dict<any>>): dict<number>
  var counts = {error: 0, warning: 0, info: 0, hint: 0}
  for item in items
    var sev = get(item, 'severity', 3)
    if sev == 1
      counts.error += 1
    elseif sev == 2
      counts.warning += 1
    elseif sev == 4
      counts.hint += 1
    else
      counts.info += 1
    endif
  endfor
  return counts
enddef

# Per-buffer diagnostic severity counts for statusline integration.
export def DiagCounts(bufnr: number = 0): dict<number>
  var bnr = bufnr == 0 ? bufnr('%') : bufnr
  if !bufexists(bnr)
    return {error: 0, warning: 0, info: 0, hint: 0}
  endif
  return CountDiagnostics(AllDiagnostics(BufDiagKey(bnr)))
enddef

# Resolve a detached diagnostic against its original publisher and slot. The
# display text is truncated and sanitised, so comparing text alone is unsafe.
def DetailedDiagnostic(row: dict<any>, item: dict<any>, bnr: number, path: string,
    stamp: list<any>, first: string)
  var server = item._server
  var record = s_diag_published[path][server]
  row.server = server
  row.source = DiagnosticSource(item)
  row.code = DiagnosticCode(item)
  row.diagnostic_id = [bnr, record.id, item._slot]
  row.end_line = row.line
  row.end_column = row.column
  row.fresh = false
  if !has_key(item, 'line') || !has_key(item, 'character')
    return
  endif
  var finish = get(item, 'end_line', item.line)
  var offset = get(item, 'end_character', item.character)
  if type(finish) != v:t_number || type(offset) != v:t_number || offset < 0
      || finish < item.line || (finish == item.line && offset < item.character)
      || ByteOffsetToUtf16(first, row.column - 1) != item.character
    return
  endif
  var last = finish == item.line ? [first] : getbufline(bnr, finish + 1)
  if empty(last)
    return
  endif
  var end_byte = Utf16ToByteOffset(last[0], offset)
  if ByteOffsetToUtf16(last[0], end_byte) == offset
    row.end_line = finish + 1
    row.end_column = end_byte + 1
    row.fresh = record.stamp ==# stamp
  endif
enddef

# Only the live store can supply the original message, UTF-16 range and any
# server-private data. Never accept a reconstructed request from a UI row.
export def DiagnosticCurrent(item: dict<any>, buffer: number = 0): bool
  var bnr = buffer == 0 ? bufnr() : buffer
  if !get(item, 'fresh', false) || bnr <= 0 || !bufloaded(bnr)
    return false
  endif
  var rows = DiagnosticSnapshotView(bnr, true).items
  return index(rows, item) >= 0
enddef

# A bounded, detached native-workbench view. Only loaded text and the existing
# source-filtered store are read: no daemon request, disk read or list mutation.
export def DiagnosticSnapshot(buffer: number = 0, detailed: bool = false): dict<any>
  return deepcopy(DiagnosticSnapshotView(buffer, detailed))
enddef

# Keep the cached rows private. Validating a selection at each step should
# not copy every row, and a publication in another file can reuse this view.
def DiagnosticSnapshotView(buffer: number, detailed: bool): dict<any>
  var result: dict<any> = {items: [], total: 0}
  var bnr = buffer == 0 ? bufnr('%') : buffer
  if bnr <= 0 || !bufloaded(bnr)
    s_diag_snapshot_key = []
    s_diag_snapshot = result
    return result
  endif
  var path = ''
  var key: list<any> = []
  try
    path = BufDiagKey(bnr)
    key = [bnr, path, DiagnosticStamp(bnr), DiagSources(), get(s_diag_path_generation, path, 0), detailed]
  catch
    s_diag_snapshot_key = []
    s_diag_snapshot = result
    return result
  endtry
  if key ==# s_diag_snapshot_key
    return s_diag_snapshot
  endif
  s_diag_snapshot_key = key
  s_diag_snapshot = result
  var diagnostics: list<dict<any>> = []
  try
    diagnostics = AllDiagnostics(path, 0, detailed)
  catch
    return result
  endtry
  for item in diagnostics
    var row = get(item, 'line', 0)
    var character = get(item, 'character', 0)
    var message = get(item, 'message', '')
    var severity = get(item, 'severity', 3)
    if type(row) != v:t_number || row < 0
          || type(character) != v:t_number || character < 0
          || type(message) != v:t_string
      continue
    endif
    var text = getbufline(bnr, row + 1)
    if empty(text)
      continue
    endif
    result.total += 1
    if len(result.items) >= 256
      continue
    endif
    var kind = type(severity) == v:t_number
      ? (severity == 1 ? 'error' : severity == 2 ? 'warning'
        : severity == 4 ? 'hint' : 'info') : 'info'
    add(result.items, {line: row + 1,
      column: Utf16ToByteOffset(text[0], character) + 1,
      text: substitute(strcharpart(message, 0, 2048), '[[:cntrl:]]', ' ', 'g'),
      kind: kind})
    if detailed
      DetailedDiagnostic(result.items[-1], item, bnr, path, key[2], text[0])
    endif
  endfor
  return result
enddef

export def CompleteDiagnosticSeverity(arglead: string, _cmdline: string,
    _cursorpos: number): list<string>
  var prefix = tolower(arglead)
  return filter(['all', 'error', 'warning', 'info', 'hint'],
      (_, name) => stridx(name, prefix) == 0)
enddef

# Return 0 for all severities, 1..4 for one exact LSP severity, and -1 for an
# invalid command argument.  Keeping the empty/default case at "all" preserves
# the pre-filter :SimpleCCDiagnostics behaviour.
def DiagnosticSeverity(value: string): number
  var name = tolower(trim(value))
  if name ==# '' || name ==# 'all'
    return 0
  endif
  var severities = {error: 1, warning: 2, warn: 2, info: 3, hint: 4}
  return get(severities, name, -1)
enddef

# Motions need positions on the visible lines, including those below the
# bounded report snapshot. Filter before converting columns or copying text.
export def DiagnosticLocations(buffer: number, lines: list<number>, severity: string = ''): list<dict<number>>
  return DiagnosticRows(buffer, lines, severity)
enddef

# Keep every message for a location list, including different diagnostics at
# the same position. Supplying bufnr directly also preserves remote buffers.
export def DiagnosticEntries(buffer: number, lines: list<number>, severity: string = ''): list<dict<any>>
  var items: list<dict<any>> = []
  DiagnosticRows(buffer, lines, severity, items)
  return items
enddef

def DiagnosticRows(buffer: number, lines: list<number>, severity: string,
    entries: list<dict<any>> = null_list, project: bool = false): list<dict<number>>
  var bnr = buffer == 0 ? bufnr() : buffer
  var wanted = DiagnosticSeverity(severity)
  if bnr <= 0 || !bufloaded(bnr) || (!project && empty(lines)) || wanted < 0
    return []
  endif
  var visible: dict<bool> = {}
  for lnum in lines
    visible[lnum] = true
  endfor
  var items: list<dict<any>>
  try
    items = AllDiagnostics(BufDiagKey(bnr), project ? bnr : 0)
  catch
    return []
  endtry
  var locations: list<dict<number>> = []
  var columns: dict<number> = {}
  for item in items
    var row = get(item, 'line', 0)
    var character = get(item, 'character', 0)
    var level = get(item, 'severity', 3)
    if type(row) != v:t_number || row < 0 || (!project && !has_key(visible, row + 1))
        || type(character) != v:t_number || character < 0
        || type(level) != v:t_number || (wanted != 0 && level != wanted)
      continue
    endif
    var key = $'{row}:{character}'
    if !has_key(columns, key)
      var text = getbufline(bnr, row + 1)
      columns[key] = 0
      if !empty(text)
        var start = Utf16ToByteOffset(text[0], character)
        # Reject stale offsets beyond the line and positions inside a surrogate.
        if ByteOffsetToUtf16(text[0], start) == character
          columns[key] = start + 1
        endif
      endif
    elseif entries is null_list
      continue
    endif
    if columns[key] == 0
      continue
    endif
    if entries isnot null_list
      var data: dict<any> = {character: character}
      if project
        data.source = DiagnosticSource(item)
        data.code = DiagnosticCode(item)
      endif
      add(entries, {bufnr: bnr, lnum: row + 1, col: columns[key],
        type: DiagnosticType(level), text: DiagnosticText(item),
        user_data: data})
    else
      add(locations, {line: row + 1, column: columns[key]})
    endif
  endfor
  return locations
enddef

def DiagnosticType(severity: number): string
  return severity == 1 ? 'E' : severity == 2 ? 'W' : severity == 4 ? 'H' : 'I'
enddef

def DiagnosticQfItem(fpath: string, item: dict<any>): dict<any>
  var lnum = get(item, 'line', 0) + 1
  var line_text = PathLine(fpath, lnum)
  return {
    filename: fpath,
    lnum: lnum,
    col: line_text ==# ''
        ? get(item, 'character', 0) + 1
        : Utf16LineColumn(line_text, get(item, 'character', 0)),
    text: DiagnosticText(item),
    type: DiagnosticType(get(item, 'severity', 3)),
    user_data: {character: get(item, 'character', 0)},
  }
enddef

def CompareDiagnosticQf(a: dict<any>, b: dict<any>): number
  var apath = get(a, 'filename', '')
  var bpath = get(b, 'filename', '')
  if apath !=# bpath
    return apath <# bpath ? -1 : 1
  endif
  var aline = get(a, 'lnum', 0)
  var bline = get(b, 'lnum', 0)
  if aline != bline
    return aline - bline
  endif
  var acol = get(a, 'col', 0)
  var bcol = get(b, 'col', 0)
  if acol != bcol
    return acol - bcol
  endif
  var atype = get(a, 'type', '')
  var btype = get(b, 'type', '')
  return atype <# btype ? -1 : atype ==# btype ? 0 : 1
enddef

# Without ! this is the original, split-local diagnostic list.  With ! it
# gathers every diagnostic snapshot currently known to the client into the
# global quickfix list.  The optional argument selects one exact severity.
export def DiagList(workspace: bool = false, severity_name: string = '')
  var severity = DiagnosticSeverity(severity_name)
  if severity < 0
    echohl ErrorMsg
    echom '[SimpleCC] diagnostic severity must be all, error, warning, info, or hint'
    echohl None
    return
  endif

  var qf_items: list<dict<any>> = []
  if workspace
    for path in sort(keys(s_diagnostics))
      for item in AllDiagnostics(path)
        if severity == 0 || get(item, 'severity', 3) == severity
          add(qf_items, DiagnosticQfItem(path, item))
        endif
      endfor
    endfor
  else
    var path = BufDiagKey()
    for item in AllDiagnostics(path)
      if severity == 0 || get(item, 'severity', 3) == severity
        add(qf_items, DiagnosticQfItem(path, item))
      endif
    endfor
  endif

  var scope = workspace ? 'workspace' : fnamemodify(expand('%:p'), ':~:.')
  var filter_name = severity == 0 ? 'all' : tolower(severity_name)
  var title = printf('SimpleCC diagnostics (%s, %s)', scope, filter_name)
  PublishDiagnosticList(qf_items, workspace, title, severity_name)
enddef

# A mounted workspace can leave ordinary filenames in Vim while its
# connection is being switched, or after the remote has disconnected.
def LocalDiagnosticBuffer(buf: number): bool
  return getbufvar(buf, '&buftype') ==# '' && !getbufvar(buf, '&binary')
    && !getbufvar(buf, 'vimrc_large_file', 0)
    && empty(getbufvar(buf, 'simpleremote_workspace_id', 0))
    && empty(getbufvar(buf, 'simpleremote_path', ''))
    && empty(getbufvar(buf, 'vimrc_remote', {}))
    && empty(getbufvar(buf, 'vimrc_remote_read', {}))
    && empty(getbufvar(buf, 'vimrc_remote_deferred', {}))
    && empty(get(g:, 'simpleremote_workspace', {}))
    && empty(get(g:, 'vimrc_remote_workspace', {}))
    && get(g:, 'simpleremote_status', '') !~# '^connecting '
enddef

def DiagnosticProject(): dict<any>
  if empty(bufname()) || bufname() =~# '^\a[[:alnum:]+.-]*://' || !LocalDiagnosticBuffer(bufnr())
    echo '[SimpleCC] Open a local project file first'
    return {}
  endif
  # Never fall back to cwd. Two unrelated projects may share a parent, and
  # a nested checkout or a symlink can cross a project boundary.
  var roots: dict<string> = {}
  var root = LocalMarkerRoot(expand('%:p:h'), true, roots)
  if empty(root) || root ==# fnamemodify(root, ':h')
    echo '[SimpleCC] No local project root marker found'
    return {}
  endif
  var canonical = resolve(root)
  var source = resolve(expand('%:p'))
  if !UnderPath(source, canonical) || LocalMarkerRoot(fnamemodify(source, ':h'), true, roots) !=# canonical
    echo '[SimpleCC] The current file resolves outside this project'
    return {}
  endif
  return {root: root, canonical: canonical, roots: roots}
enddef

def InDiagnosticProject(project: dict<any>, info: dict<any>): bool
  if !has_key(s_diagnostics, info.name) || !UnderPath(info.name, project.root)
      || !LocalDiagnosticBuffer(info.bufnr)
    return false
  endif
  var path = resolve(info.name)
  return UnderPath(path, project.canonical)
    && LocalMarkerRoot(fnamemodify(info.name, ':h'), true, project.roots) ==# project.root
    && LocalMarkerRoot(fnamemodify(path, ':h'), true, project.roots) ==# project.canonical
enddef

def ProjectDiagnosticRows(severity: string, picker: bool = false): dict<any>
  if !ValidateNavigationSeverity(severity)
    return {}
  endif
  var project = DiagnosticProject()
  if empty(project)
    return {}
  endif
  var items: list<dict<any>> = []
  for info in getbufinfo({bufloaded: 1, buflisted: 1})
    if !InDiagnosticProject(project, info)
      continue
    endif
    var rows: list<dict<any>> = []
    DiagnosticRows(info.bufnr, [], severity, rows, true)
    var stamp = picker ? DiagnosticStamp(info.bufnr) : []
    for row in rows
      row.filename = info.name
      if picker
        row.stamp = stamp
        row.publication = s_diag_path_generation[info.name]
      endif
      add(items, row)
    endfor
  endfor
  if empty(items)
    echo '[SimpleCC] No matching up-to-date diagnostics in loaded project files'
    return {}
  endif
  return {root: project.root, items: items}
enddef

export def ProjectDiagnostics(severity: string = '')
  var results = ProjectDiagnosticRows(severity)
  if empty(results)
    return
  endif
  var title = printf('SimpleCC project diagnostics (%s, %s)', fnamemodify(results.root, ':~'),
    empty(severity) ? 'all' : tolower(severity))
  PublishDiagnosticList(results.items, true, title, severity)
enddef

# A server can withdraw its results without editing the buffer. Compare
# the publication for this file only, including on a resumed or marked row.
def DiagnosticStillCurrent(row: dict<any>): bool
  return bufloaded(row.bufnr) && buflisted(row.bufnr) && LocalDiagnosticBuffer(row.bufnr)
    && DiagnosticStamp(row.bufnr) ==# row.stamp
    && fnamemodify(bufname(row.bufnr), ':p') ==# row.filename
    && get(s_diag_path_generation, row.filename, -1) == row.publication
    && DiagSources() ==# row.sources
enddef

# Keep just the nearest and wrap-around stops. No project report, full
# diagnostic sort, or column conversion on lines already out of contention.
def ProjectStops(buf: number, errors: bool, backward: bool): list<dict<any>>
  var here = buf == bufnr()
  var origin = line('.')
  var column = col('.')
  var direction = backward ? -1 : 1
  var next: dict<any> = {}
  var wrap: dict<any> = {}
  var diagnostics = AllDiagnostics(BufDiagKey(buf), buf, false, false)
  for item in backward ? reverse(diagnostics) : diagnostics
    var row = get(item, 'line', 0)
    var character = get(item, 'character', 0)
    var level = get(item, 'severity', 3)
    if type(row) != v:t_number || row < 0 || type(character) != v:t_number
        || character < 0 || type(level) != v:t_number || (errors && level != 1)
      continue
    endif
    var lnum = row + 1
    var behind = here && (lnum - origin) * direction < 0
    var best = behind ? wrap : next
    if (behind && !empty(next)) || (!empty(best) && (lnum - best.lnum) * direction > 0)
      continue
    endif
    var text = getbufline(buf, lnum)
    if empty(text)
      continue
    endif
    var offset = Utf16ToByteOffset(text[0], character)
    if ByteOffsetToUtf16(text[0], offset) != character
      continue
    endif
    # Normal mode cannot stop past EOL or on a combining mark. Compare
    # the actual cursor position so the next jump keeps making progress.
    var pos = empty(text[0]) ? 1
      : byteidx(text[0], charidx(text[0], min([strlen(text[0]) - 1, offset]))) + 1
    if here && lnum == origin && (pos - column) * direction <= 0
      best = wrap
      if !empty(next) || (!empty(wrap) && wrap.lnum != lnum)
        continue
      endif
    endif
    if !empty(best) && lnum == best.lnum && ((pos - best.col) * direction > 0
        || (pos == best.col && level >= best.level))
      continue
    endif
    extend(best, {bufnr: buf, lnum: lnum, col: pos, level: level, item: item})
  endfor
  return [next, wrap]
enddef

def ProjectStop(project: dict<any>, errors: bool, backward: bool): dict<any>
  # Most jumps stop in this file without enumerating other buffers.
  var [nearby, wrap] = buflisted(bufnr()) ? ProjectStops(bufnr(), errors, backward) : [{}, {}]
  if !empty(nearby)
    return nearby
  endif
  var path = expand('%:p')
  var files = filter(getbufinfo({bufloaded: 1, buflisted: 1}),
    (_, info) => info.name !=# path && has_key(s_diagnostics, info.name))
  sort(files, (a, b) => a.name ==# b.name ? 0 : a.name <# b.name ? -1 : 1)
  if backward
    reverse(files)
  endif
  var first = indexof(files, (_, info) => backward ? info.name <# path : info.name ># path)
  for info in first > 0 ? files[first :] + files[: first - 1] : files
    if InDiagnosticProject(project, info)
      var target = ProjectStops(info.bufnr, errors, backward)[0]
      if !empty(target)
        return target
      endif
    endif
  endfor
  return wrap
enddef

export def ProjectDiagJump(backward: bool, errors: bool = false)
  var project = DiagnosticProject()
  if empty(project)
    return
  endif
  var row = ProjectStop(project, errors, backward)
  if empty(row)
    echo '[SimpleCC] No matching up-to-date diagnostics in loaded project files'
    return
  endif
  if row.bufnr != bufnr()
    if index(['', 'hide'], &bufhidden) < 0
      echo '[SimpleCC] Switching would unload the current buffer'
      return
    endif
    var win = win_getid()
    row.filename = fnamemodify(bufname(row.bufnr), ':p')
    row.stamp = DiagnosticStamp(row.bufnr)
    row.publication = s_diag_path_generation[row.filename]
    row.sources = DiagSources()
    # :buffer already records the source for CTRL-O. Never interpolate a
    # filename, force a write or switch another window's cursor.
    try
      execute 'hide buffer ' .. row.bufnr
    catch
      echo '[SimpleCC] Cannot switch to the diagnostic buffer'
      return
    endtry
    if win_getid() != win || bufnr() != row.bufnr || !DiagnosticStillCurrent(row)
        || get(DiagnosticProject(), 'root', '') !=# project.root
      echo '[SimpleCC] Diagnostic or target changed during the jump'
      return
    endif
  elseif line('.') != row.lnum || col('.') != row.col
    normal! m'
  endif
  cursor(row.lnum, row.col)
  normal! zv
  # Leave room for the ruler and avoid a hit-enter prompt in narrow panes.
  var message = strtrans(strcharpart(DiagMessage(row.item), 0, 160))
  if strdisplaywidth(message) > v:echospace
    message = strcharpart(message, 0, max([0, (v:echospace - 1) / 2]))
  endif
  echo message
enddef

export def PickDiagnostics(query: string = '')
  if !get(g:, 'simplefinder_pick_validate', 0)
      || (exists(':SimpleFinderFiles') != 2 && !exists('*simplefinder#Pick'))
    echo '[SimpleCC] Update SimpleFinder for validated pickers or use :SimpleCCProjectDiagnostics'
    return
  endif
  var results = ProjectDiagnosticRows('', true)
  if empty(results)
    return
  endif
  var sources = DiagSources()
  var levels = {E: 'error', W: 'warning', I: 'info', H: 'hint'}
  var prefix = strlen(results.root) + 1
  for row in sort(results.items, CompareDiagnosticQf)
    row.sources = sources
    var fields = [levels[row.type], row.user_data.source, row.user_data.code,
      printf('%s:%d:%d', strpart(row.filename, prefix), row.lnum, row.col),
      strcharpart(row.text, 0, 2048)]
    row.display = strtrans(join(filter(fields, (_, value) => !empty(value)), '  '))
  endfor
  simplefinder#Pick({title: 'Project diagnostics', query: query, items: results.items,
    Validate: DiagnosticStillCurrent})
enddef

def PublishDiagnosticList(qf_items: list<dict<any>>, workspace: bool, title: string, severity_name: string)
  sort(qf_items, CompareDiagnosticQf)
  PublishResultList(qf_items, workspace, title)
  if empty(qf_items)
    echo printf('No %sdiagnostics%s', severity_name ==# '' || severity_name ==# 'all'
        ? '' : tolower(severity_name) .. ' ', workspace ? ' in workspace' : '')
  endif
enddef

def PublishResultList(qf_items: list<dict<any>>, workspace: bool, title: string, idx: number = 1)
  # Append past the newest list even if the user is viewing an older one.
  var report: dict<any> = {nr: '$', title: title, items: qf_items}
  if !empty(qf_items)
    report.idx = idx
  endif
  var status = workspace ? setqflist([], ' ', report) : setloclist(0, [], ' ', report)
  if status != 0
    echo '[SimpleCC] Could not create result list'
    return
  endif
  var source_winid = win_getid()
  try
    silent doautocmd <nomodeline> User SimpleResultsChanged
  catch
    # A statusline observer cannot undo a successfully published list.
  endtry
  if win_getid() != source_winid || empty(qf_items)
    return
  endif
  if workspace
    copen
  else
    lopen
  endif
  w:simplecc_source_winid = source_winid
  SetupQfMappings()
enddef

def VisibleDiagnostics(path: string): list<dict<any>>
  var max_severity = get(g:, 'simplecc_diag_min_severity', 4)
  return filter(AllDiagnostics(path),
      (_, item) => get(item, 'severity', 3) <= max_severity)
enddef

def CompareDiagnosticPosition(a: dict<any>, b: dict<any>): number
  var aline = get(a, 'line', 0)
  var bline = get(b, 'line', 0)
  if aline != bline
    return aline - bline
  endif
  return get(a, 'character', 0) - get(b, 'character', 0)
enddef

def NavigationDiagnostics(path: string, severity_name: string): list<dict<any>>
  # The empty argument preserves the historical visibility boundary.  An
  # explicit `all` is deliberately different: it lets a one-off navigation
  # reach diagnostics hidden by g:simplecc_diag_min_severity without changing
  # signs, virtual text, or the user's configuration.
  if trim(severity_name) ==# ''
    return VisibleDiagnostics(path)
  endif
  var severity = DiagnosticSeverity(severity_name)
  if severity == 0
    return AllDiagnostics(path)
  endif
  return filter(AllDiagnostics(path),
      (_, item) => get(item, 'severity', 3) == severity)
enddef

def ValidateNavigationSeverity(severity_name: string): bool
  var name = tolower(trim(severity_name))
  # Navigation deliberately exposes only the documented exact names.  Keep
  # DiagnosticSeverity()'s legacy `warn` alias for :SimpleCCDiagnostics, but
  # do not let that compatibility detail widen this command's public contract.
  if name ==# '' || index(['all', 'error', 'warning', 'info', 'hint'], name) >= 0
    return true
  endif
  echohl ErrorMsg
  echom '[SimpleCC] diagnostic severity must be all, error, warning, info, or hint'
  echohl None
  return false
enddef

def EmptyNavigationMessage(severity_name: string): string
  var name = tolower(trim(severity_name))
  return name ==# '' ? 'No visible diagnostics'
      : name ==# 'all' ? 'No diagnostics' : $'No {name} diagnostics'
enddef

def CompareDiagnosticNavigation(a: dict<any>, b: dict<any>): number
  var position = CompareDiagnosticPosition(a, b)
  if position != 0
    return position
  endif
  var severity = get(a, 'severity', 3) - get(b, 'severity', 3)
  if severity != 0
    return severity
  endif
  var asource = DiagnosticSource(a)
  var bsource = DiagnosticSource(b)
  if asource !=# bsource
    return asource <# bsource ? -1 : 1
  endif
  var acode = DiagnosticCode(a)
  var bcode = DiagnosticCode(b)
  if acode !=# bcode
    return acode <# bcode ? -1 : 1
  endif
  var atext = DiagnosticText(a)
  var btext = DiagnosticText(b)
  return atext <# btext ? -1 : atext ==# btext ? 0 : 1
enddef

# Resolve through cursor() first so Vim clamps stale/out-of-range diagnostic
# positions before deciding whether this is a real jump. Keep the tag stack
# untouched: diagnostic motion is a context jump, not a symbol lookup.
def JumpToDiagnostic(item: dict<any>)
  var origin = getpos('.')
  var target_line = get(item, 'line', 0) + 1
  cursor(target_line,
      Utf16LineColumn(getline(target_line), get(item, 'character', 0)))
  var destination = getpos('.')
  if destination != origin
    setpos('.', origin)
    normal! m'
    setpos('.', destination)
  endif
  normal! zv
  echo DiagMessage(item)
enddef

export def DiagNext(severity_name: string = '')
  if !ValidateNavigationSeverity(severity_name)
    return
  endif
  var items = NavigationDiagnostics(BufDiagKey(), severity_name)
  if empty(items)
    echo EmptyNavigationMessage(severity_name)
    return
  endif

  var cur_line = line('.') - 1
  var cur_character = ByteOffsetToUtf16(getline('.'), col('.') - 1)
  var sorted = sort(items, CompareDiagnosticNavigation)
  for item in sorted
    var item_line = get(item, 'line', 0)
    var item_character = get(item, 'character', 0)
    if item_line > cur_line || (item_line == cur_line && item_character > cur_character)
      JumpToDiagnostic(item)
      return
    endif
  endfor
  # Wrap around
  var first = sorted[0]
  JumpToDiagnostic(first)
enddef

export def DiagPrev(severity_name: string = '')
  if !ValidateNavigationSeverity(severity_name)
    return
  endif
  var items = NavigationDiagnostics(BufDiagKey(), severity_name)
  if empty(items)
    echo EmptyNavigationMessage(severity_name)
    return
  endif

  var cur_line = line('.') - 1
  var cur_character = ByteOffsetToUtf16(getline('.'), col('.') - 1)
  var sorted = reverse(sort(items, CompareDiagnosticNavigation))
  for item in sorted
    var item_line = get(item, 'line', 0)
    var item_character = get(item, 'character', 0)
    if item_line < cur_line || (item_line == cur_line && item_character < cur_character)
      JumpToDiagnostic(item)
      return
    endif
  endfor
  # Wrap around
  var last = sorted[0]
  JumpToDiagnostic(last)
enddef

def DiagnosticSource(item: dict<any>): string
  var raw_src = get(item, 'source', '')
  return type(raw_src) == v:t_string ? raw_src : ''
enddef

def DiagnosticCode(item: dict<any>): string
  var raw_code = get(item, 'code', '')
  # LSP permits either a string or an integer diagnostic code.  Ignore
  # structured/malformed values instead of letting a detail popup fail while
  # concatenating an `any` value.
  return type(raw_code) == v:t_string ? raw_code
    : type(raw_code) == v:t_number ? string(raw_code) : ''
enddef

def DiagnosticText(item: dict<any>): string
  var raw_message = get(item, 'message', '')
  return type(raw_message) == v:t_string && raw_message !=# ''
    ? raw_message : '(no diagnostic message)'
enddef

def DiagMessage(item: dict<any>): string
  var sev = get(item, 'severity', 3)
  var prefix = sev == 1 ? 'Error' : sev == 2 ? 'Warning' : sev == 4 ? 'Hint' : 'Info'
  var src = DiagnosticSource(item)
  var code = DiagnosticCode(item)
  var tag = src !=# '' ? src : ''
  if code !=# ''
    tag ..= tag !=# '' ? '(' .. code .. ')' : code
  endif
  return printf('[%s%s] %s', prefix, tag !=# '' ? ' ' .. tag : '',
      DiagnosticText(item))
enddef

# ═════════════════════════════════════════════════════════
# Server status
# ═════════════════════════════════════════════════════════

def OnServerStatus(ev: dict<any>)
  var server = get(ev, 'server', '')
  var status = get(ev, 'status', '')
  var msg = get(ev, 'message', '')

  Log(printf('server %s: %s%s', server, status, msg !=# '' ? ' - ' .. msg : ''))

  if status ==# 'running'
    g:simplecc_status = server
    # What this server actually offers.  The editor cannot ask a running
    # server anything synchronously, so 'formatexpr' and 'tagfunc' decide from
    # this whether to answer at all or hand the key back to Vim.
    s_server_caps[server] = get(ev, 'capabilities', {})
    s_server_filetypes[server] = get(ev, 'filetypes', [])
    s_server_primary_filetypes[server] = get(ev, 'primary_filetypes', s_server_filetypes[server])
    # A buffer is usually opened before its server finishes starting, so the
    # didOpen that ran first could not know whether this filetype had a server
    # and left the native hooks alone.  Now that the answer exists, apply them
    # to what is already loaded.
    ApplyNativeOptionsForServed()
  elseif status ==# 'notFound' && get(ev, 'installable', false)
    if g:simplecc_auto_install
      DoInstall(server)
    elseif get(g:, 'simplecc_prompt_install', 1) && !get(s_declined_installs, server, false)
      var prompt = msg !=# ''
        ? printf("[SimpleCC] %s\nInstall %s now?", msg, server)
        : printf('[SimpleCC] %s is not installed. Install it now?', server)
      if confirm(prompt, "&Yes\n&No", 1) == 1
        DoInstall(server)
      else
        s_declined_installs[server] = true
        echohl WarningMsg
        echom printf('[SimpleCC] Skipped. Run :SimpleCCInstall %s to install later.', server)
        echohl None
      endif
    endif
  elseif status ==# 'error'
    echohl ErrorMsg
    echom printf('[SimpleCC] %s: %s', server, msg)
    echohl None
  elseif status ==# 'stopped'
    # The daemon can restart one crashed language server in place. Keep its
    # signs visible while refusing old fixes, even after a fast reconnect.
    for [path, published] in items(s_diag_published)
      if has_key(published, server)
        published[server].stamp = []
        s_diag_generation += 1
        s_diag_path_generation[path] = s_diag_generation
      endif
    endfor
    g:simplecc_status = ''
    if has_key(s_server_caps, server)
      remove(s_server_caps, server)
    endif
    if has_key(s_server_filetypes, server)
      remove(s_server_filetypes, server)
      remove(s_server_primary_filetypes, server)
    endif
    # The options themselves are left in place: with no server serving the
    # filetype the hooks now hand every key straight back to Vim, which is the
    # same outcome as never having set them, and re-deriving 'formatexpr' from
    # the ftplugin after the fact is not something Vim offers.
    ScheduleServerRestart(server, get(ev, 'filetypes', []))
  endif
enddef

# ═════════════════════════════════════════════════════════
# Crash auto-restart
# ═════════════════════════════════════════════════════════

# A crashed server restarts automatically by re-opening its buffers, which
# flows through the daemon's lazy server startup. Bounded backoff prevents a
# crash-looping server from restarting forever.
def ScheduleServerRestart(server: string, filetypes: list<any>)
  if !s_initialized || empty(filetypes)
    return
  endif

  var has_buffer = false
  for b in getbufinfo({'buflisted': 1, 'bufloaded': 1})
    if b.name !=# '' && index(filetypes, getbufvar(b.bufnr, '&filetype')) >= 0
      has_buffer = true
      break
    endif
  endfor
  if !has_buffer
    return
  endif

  var now = localtime()
  var state = get(s_server_restarts, server, {count: 0, last: 0})
  if now - state.last > 60
    state.count = 0
  endif
  if state.count >= 3
    echohl ErrorMsg
    echom printf('[SimpleCC] %s keeps stopping; run :SimpleCCRestart to retry', server)
    echohl None
    return
  endif
  state.count += 1
  state.last = now
  s_server_restarts[server] = state

  var delay = [500, 2000, 5000][state.count - 1]
  Log(printf('scheduling %s restart attempt %d in %dms', server, state.count, delay))
  echom printf('[SimpleCC] %s stopped; restarting (attempt %d/3)', server, state.count)
  var generation = s_daemon_generation
  timer_start(delay, (_) => ReopenBuffersForFiletypes(filetypes, generation))
enddef

def ReopenBuffersForFiletypes(filetypes: list<any>, generation: number)
  # A daemon restarted in the meantime has already re-opened every buffer.
  if !s_initialized || generation != s_daemon_generation
    return
  endif
  for b in getbufinfo({'buflisted': 1, 'bufloaded': 1})
    if b.name !=# '' && index(filetypes, getbufvar(b.bufnr, '&filetype')) >= 0
      SendDidOpen(b.bufnr)
    endif
  endfor
enddef

# ═════════════════════════════════════════════════════════
# Server-initiated requests
# ═════════════════════════════════════════════════════════

def ReplyToServer(server: string, request_id: any, result: any)
  Send({
    type: 'server/response',
    id: NextId(),
    server: server,
    requestId: request_id,
    result: result,
  })
enddef

def OnShowMessageRequest(ev: dict<any>)
  var server = get(ev, 'server', '')
  var message = get(ev, 'message', '')
  var actions: list<any> = get(ev, 'actions', [])
  if server ==# '' || !has_key(ev, 'requestId')
    return
  endif
  var request_id = ev.requestId

  if empty(actions)
    echo '[LSP] ' .. message
    ReplyToServer(server, request_id, v:null)
    return
  endif

  echo '[LSP] ' .. message
  popup_menu(actions, {
    title: ' ' .. server .. ' ',
    callback: (_, idx) => {
      var result: any = v:null
      if idx > 0 && idx <= len(actions)
        result = {title: actions[idx - 1]}
      endif
      ReplyToServer(server, request_id, result)
    },
  })
enddef

def OnShowDocument(ev: dict<any>)
  var uri = get(ev, 'uri', '')
  if uri ==# ''
    return
  endif
  if get(ev, 'external', false)
    # Never launch external programs on a server's behalf; surface the URL.
    echom '[SimpleCC] server requested external document: ' .. uri
    return
  endif

  var fpath = UriToPath(uri)
  if fpath ==# ''
    return
  endif
  try
    execute 'edit ' .. fnameescape(fpath)
  catch
    # E37 (unsaved changes) and friends: fall back to a split so the
    # request still succeeds without discarding user state.
    try
      execute 'split ' .. fnameescape(fpath)
    catch
      echohl ErrorMsg
      echom '[SimpleCC] could not open ' .. fpath .. ': ' .. v:exception
      echohl None
      return
    endtry
  endtry
  var selection = get(ev, 'selection', v:null)
  if type(selection) == v:t_dict
    var lnum = get(selection, 'line', 0) + 1
    var character = get(selection, 'character', 0)
    if !DeferRemoteCursor(bufnr('%'), lnum, character)
      cursor(lnum, Utf16ToByteOffset(getline(lnum), character) + 1)
    endif
  endif
enddef

def OnRefresh(ev: dict<any>)
  var what = get(ev, 'what', '')
  if !s_initialized
    return
  endif
  if what ==# 'semanticTokens'
    RequestSemanticTokensDebounced()
  elseif what ==# 'inlayHint'
    RequestInlayHintsDebounced()
  elseif what ==# 'codeLens'
    s_codelens_requests = {}
    s_codelens_executions = {}
    ClearCodeLens()
  elseif what ==# 'diagnostics'
    if g:simplecc_pull_diagnostics
      PullDiagnostics()
    endif
  endif
  # codeLens: lenses render on demand; the next :SimpleCCCodeLens re-requests.
enddef

# ═════════════════════════════════════════════════════════
# Apply edits
# ═════════════════════════════════════════════════════════

# The ordered `documentChanges` view of a workspace edit.
#
# A daemon new enough to send `operations` interleaves the create/rename/delete
# steps with the text edits in exactly the order the server asked for, which is
# load-bearing: a rename-file refactor edits a file and then moves it. An older
# daemon sends only the flat `changes` list, which is the same text edits with
# the resource operations dropped — so an out-of-date jvide-daemon still
# applies the half it can express instead of failing outright.
def WorkspaceOperations(edit: dict<any>): list<dict<any>>
  var operations = get(edit, 'operations', [])
  if !empty(operations)
    return operations
  endif
  return mapnew(get(edit, 'changes', []),
    (_, file_edit) => extend({kind: 'edit'}, file_edit))
enddef

# A workspace edit is applied as a continuation loop rather than a plain
# for-loop because two of its steps can be asynchronous in a remote workspace:
# a text edit for a remote:// file that has no buffer yet has to wait for
# SimpleRemote to fill the buffer (its BufReadCmd is asynchronous, so the
# edits would otherwise land in a one-line empty buffer and be discarded when
# the real contents arrive), and create/rename/delete run on the remote host
# through g:SimpleRemoteExecute().  The server that asked is answered exactly
# once, in FinishApplyEdit(), whichever path the loop took.
def OnApplyEdit(ev: dict<any>)
  var state = {ev: ev, operations: [], index: 0, applied: true, failure: '',
    total_edits: 0, file_count: 0, resource_count: 0}
  var edit = get(ev, 'edit', {})
  if type(edit) != v:t_dict
    state.applied = false
    state.failure = 'invalid workspace edit payload'
    FinishApplyEdit(state)
    return
  endif
  state.operations = WorkspaceOperations(edit)
  ApplyNextOperation(state)
enddef

def FailApplyEdit(state: dict<any>, failure: string)
  state.applied = false
  state.failure = failure
enddef

def ApplyNextOperation(state: dict<any>)
  while state.applied && state.index < len(state.operations)
    var operation = state.operations[state.index]
    state.index += 1
    var kind = get(operation, 'kind', 'edit')
    var uri = get(operation, 'uri', '')
    var fpath = UriToPath(uri)
    if fpath ==# ''
      # bufnr('') would resolve to the current buffer and silently apply
      # the server's edits to whatever the user is looking at.
      FailApplyEdit(state, 'workspace edit for an unresolvable URI: ' .. uri)
      break
    endif

    if kind !=# 'edit'
      if !g:simplecc_resource_operations
        FailApplyEdit(state, printf('%s of %s refused: g:simplecc_resource_operations is 0', kind, fpath))
        break
      endif
      if fpath =~# '^remote://'
        # Runs on the remote host; the loop resumes from the callback.
        ApplyRemoteResourceOperation(kind, fpath, operation, (problem: string) => {
          if problem !=# ''
            FailApplyEdit(state, problem)
          else
            state.resource_count += 1
          endif
          ApplyNextOperation(state)
        })
        return
      endif
      var problem = ApplyResourceOperation(kind, fpath, operation)
      if problem !=# ''
        FailApplyEdit(state, problem)
        break
      endif
      state.resource_count += 1
      continue
    endif

    var edits = get(operation, 'edits', [])
    var bnr = BufnrForPath(fpath)

    # Loading can still abort (unreadable file, swap prompts, autocmd
    # errors); the try block guarantees the server receives its applyEdit
    # answer either way.
    try
      if bnr <= 0
        # bufadd()+bufload() and not :edit — :edit drags the user's window to
        # whichever file the refactor touched last, and fails outright with
        # E37 when the current buffer already carries edits from this very
        # workspace edit.
        bnr = bufadd(fpath)
        bufload(bnr)
      endif
    catch
      FailApplyEdit(state, printf('failed to load %s: %s', fpath, v:exception))
      break
    endtry
    if bnr <= 0
      FailApplyEdit(state, 'could not open a buffer for ' .. fpath)
      break
    endif

    if RemoteReadPending(bnr)
      # SimpleRemote is still fetching the file; edit it once it is here.
      var target = bnr
      var pending_edits = edits
      WaitRemoteBufferRead(bnr, (ok: bool) => {
        if ok
          ApplyEditsToBuffer(state, target, fpath, pending_edits)
        else
          FailApplyEdit(state, 'timed out waiting for the contents of ' .. fpath)
        endif
        ApplyNextOperation(state)
      })
      return
    endif
    if RemoteBufferUnread(bnr)
      # No read in flight and nothing was ever read: not connected, or the
      # read failed.  Editing the empty placeholder would corrupt the file
      # the moment it is written.
      FailApplyEdit(state, 'remote file could not be read: ' .. fpath)
      break
    endif
    ApplyEditsToBuffer(state, bnr, fpath, edits)
    # The remaining operations are ordered against this one, so stop rather
    # than move a file whose contents were never rewritten.
  endwhile
  FinishApplyEdit(state)
enddef

def ApplyEditsToBuffer(state: dict<any>, bnr: number, fpath: string,
    edits: list<dict<any>>)
  try
    ApplyTextEdits(bnr, edits)
    state.total_edits += len(edits)
    state.file_count += 1
  catch
    FailApplyEdit(state, printf('failed to apply edits to %s: %s', fpath, v:exception))
  endtry
enddef

def FinishApplyEdit(state: dict<any>)
  var applied: bool = state.applied
  var failure: string = state.failure
  if applied && (state.file_count > 0 || state.resource_count > 0)
    var resources = state.resource_count == 0
      ? ''
      : printf(' and %d file operation%s', state.resource_count,
          state.resource_count == 1 ? '' : 's')
    echo printf('Applied %d edits across %d files%s', state.total_edits,
      state.file_count, resources)
  elseif !applied
    echohl ErrorMsg
    echom '[SimpleCC] ' .. failure
    echohl None
  endif

  # A server-initiated workspace/applyEdit is still waiting on its actual
  # outcome; requestId is absent for editor-initiated edits (rename, actions).
  var ev: dict<any> = state.ev
  var server = get(ev, 'server', '')
  if server !=# '' && has_key(ev, 'requestId')
    var result: dict<any> = {applied: applied}
    if !applied
      result.failureReason = failure
    endif
    ReplyToServer(server, ev.requestId, result)
  endif
enddef

# bufnr({name}) matches its argument as a *pattern*, so a path holding any of
# `. * [ ] ~ \` either misses its buffer or, worse, matches a different one.
# Every workspace-edit path is compared literally instead.
def BufnrForPath(fpath: string): number
  var want = fnamemodify(fpath, ':p')
  for info in getbufinfo()
    if info.name !=# '' && fnamemodify(info.name, ':p') ==# want
      return info.bufnr
    endif
  endfor
  return -1
enddef

# Flush a buffer to disk without disturbing the user's window layout, alternate
# file or autocommand state. A rename moves what is on disk, so unsaved changes
# would otherwise be left behind pointing at a path that no longer exists.
def WriteBufferToDisk(bnr: number): bool
  try
    var wins = win_findbuf(bnr)
    if !empty(wins)
      win_execute(wins[0], 'noautocmd silent write')
    else
      # :write only ever writes the current buffer, so a hidden one has to be
      # made current for the duration; keepalt leaves '#' alone.
      var previous = bufnr('%')
      noautocmd execute 'keepalt buffer ' .. bnr
      try
        noautocmd silent write
      finally
        noautocmd execute 'keepalt buffer ' .. previous
      endtry
    endif
  catch
    return false
  endtry
  return true
enddef

def EnsureParentDirectory(fpath: string): string
  var parent = fnamemodify(fpath, ':h')
  if parent ==# '' || isdirectory(parent)
    return ''
  endif
  try
    mkdir(parent, 'p')
  catch
    return 'could not create directory ' .. parent
  endtry
  return ''
enddef

# A rename moves the file underneath any buffer that has it open. Leaving that
# buffer named after the old path means the next :write recreates the file the
# server just moved, so the buffer is replaced by one for the new name in every
# window that showed it.
def RetargetBuffer(old_bnr: number, new_path: string)
  if old_bnr <= 0
    return
  endif
  var new_bnr = bufadd(new_path)
  bufload(new_bnr)
  for win in win_findbuf(old_bnr)
    win_execute(win, printf('keepalt buffer %d', new_bnr))
  endfor
  # BufUnload runs OnBufClose, which is what tells the server the old document
  # is gone; bufload above already announced the new one.
  try
    execute 'bwipeout! ' .. old_bnr
  catch
  endtry
enddef

# Apply one create/rename/delete step of a workspace edit. Returns an empty
# string on success, or the reason the step could not be applied.
#
# The LSP options are deliberately read conservatively: a server asking to
# create or rename onto a file that already exists never means "throw the
# user's file away" unless it says `overwrite` in so many words.
def ApplyResourceOperation(kind: string, fpath: string, operation: dict<any>): string
  var overwrite = get(operation, 'overwrite', false)

  if kind ==# 'create'
    if isdirectory(fpath)
      return 'create refused, a directory is in the way: ' .. fpath
    endif
    if filereadable(fpath) && !overwrite
      # ignoreIfExists, and the unspecified neither-flag case with it: the
      # requested end state — the file exists — already holds.
      return ''
    endif
    var problem = EnsureParentDirectory(fpath)
    if problem !=# ''
      return problem
    endif
    if writefile([], fpath) != 0
      return 'could not create ' .. fpath
    endif
    # A buffer already holding the old contents would write them straight back.
    var stale = BufnrForPath(fpath)
    if stale > 0 && !getbufvar(stale, '&modified')
      for win in win_findbuf(stale)
        win_execute(win, 'silent! edit!')
      endfor
    endif
    return ''
  endif

  if kind ==# 'rename'
    var new_path = UriToPath(get(operation, 'new_uri', ''))
    if new_path ==# ''
      return 'rename of ' .. fpath .. ' has an unresolvable target URI'
    endif
    if !filereadable(fpath) && !isdirectory(fpath)
      return 'rename source does not exist: ' .. fpath
    endif
    if (filereadable(new_path) || isdirectory(new_path)) && !overwrite
      return get(operation, 'ignore_if_exists', false)
        ? ''
        : 'rename refused, target exists: ' .. new_path
    endif
    var problem = EnsureParentDirectory(new_path)
    if problem !=# ''
      return problem
    endif
    var bnr = BufnrForPath(fpath)
    if bnr > 0 && getbufvar(bnr, '&modified') && !WriteBufferToDisk(bnr)
      return 'could not save unsaved changes before renaming ' .. fpath
    endif
    if rename(fpath, new_path) != 0
      return printf('could not rename %s to %s', fpath, new_path)
    endif
    RetargetBuffer(bnr, new_path)
    return ''
  endif

  if kind ==# 'delete'
    if !filereadable(fpath) && !isdirectory(fpath)
      return get(operation, 'ignore_if_not_exists', false)
        ? ''
        : 'delete target does not exist: ' .. fpath
    endif
    var recursive = get(operation, 'recursive', false)
    if isdirectory(fpath) && !recursive && !empty(readdir(fpath))
      return 'delete refused, directory is not empty: ' .. fpath
    endif
    if delete(fpath, isdirectory(fpath) ? (recursive ? 'rf' : 'd') : '') != 0
      return 'could not delete ' .. fpath
    endif
    var bnr = BufnrForPath(fpath)
    if bnr > 0
      # BufUnload runs OnBufClose, so the server hears about the didClose.
      try
        execute 'bwipeout! ' .. bnr
      catch
      endtry
    endif
    return ''
  endif

  return 'unknown workspace edit operation: ' .. kind
enddef

# The remote-host counterpart of ApplyResourceOperation() for a remote://
# path: the same create/rename/delete semantics, run as a shell command in
# the workspace through g:SimpleRemoteExecute() (SimpleRemote's persistent
# agent connection).  Done(problem) is called once with '' on success.
#
# The scripts print a one-word reason and exit non-zero for every refusal, so
# a real failure of mkdir/mv/rm — its stderr comes back as the output — is
# told apart from "the target already exists".
def ApplyRemoteResourceOperation(kind: string, fpath: string,
    operation: dict<any>, Done: func(string))
  if exists('*g:SimpleRemoteExecute') != 1
    Done(printf('%s of %s needs SimpleRemote''s g:SimpleRemoteExecute()', kind, fpath))
    return
  endif
  var path = RemotePath(fpath)
  var overwrite = get(operation, 'overwrite', false) ? true : false
  var quoted = shellescape(path)
  var parent = shellescape(fnamemodify(path, ':h'))

  if kind ==# 'create'
    var script = printf('if [ -d %s ]; then echo directory; exit 3; fi; '
      .. 'if [ -e %s ] && [ %d -eq 0 ]; then echo exists; exit 0; fi; '
      .. 'mkdir -p %s && : > %s',
      quoted, quoted, overwrite ? 1 : 0, parent, quoted)
    RemoteExecute(script, (ok: bool, output: string) => {
      var reason = trim(output)
      if !ok
        Done(reason ==# 'directory'
          ? 'create refused, a directory is in the way: ' .. fpath
          : printf('could not create %s: %s', fpath, reason))
        return
      endif
      if reason !=# 'exists'
        # A buffer already holding the old contents would write them straight
        # back; :edit! re-runs SimpleRemote's read.
        var stale = BufnrForPath(fpath)
        if stale > 0 && !getbufvar(stale, '&modified')
          for win in win_findbuf(stale)
            win_execute(win, 'silent! edit!')
          endfor
        endif
      endif
      Done('')
    })
    return
  endif

  if kind ==# 'rename'
    var new_path = UriToPath(get(operation, 'new_uri', ''))
    if new_path ==# ''
      Done('rename of ' .. fpath .. ' has an unresolvable target URI')
      return
    endif
    if new_path !~# '^remote://'
      Done(printf('rename of %s to a non-remote target %s refused', fpath, new_path))
      return
    endif
    var new_remote = RemotePath(new_path)
    var ignore_if_exists = get(operation, 'ignore_if_exists', false) ? true : false
    var script = printf('if [ ! -e %s ]; then echo missing; exit 3; fi; '
      .. 'if [ -e %s ] && [ %d -eq 0 ]; then echo exists; exit 4; fi; '
      .. 'mkdir -p %s && mv -f %s %s',
      quoted, shellescape(new_remote), overwrite ? 1 : 0,
      shellescape(fnamemodify(new_remote, ':h')), quoted, shellescape(new_remote))
    var bnr = BufnrForPath(fpath)
    var Move = () => RemoteExecute(script, (ok: bool, output: string) => {
      var reason = trim(output)
      if !ok
        if reason ==# 'exists' && ignore_if_exists
          Done('')
        elseif reason ==# 'exists'
          Done('rename refused, target exists: ' .. new_path)
        elseif reason ==# 'missing'
          Done('rename source does not exist: ' .. fpath)
        else
          Done(printf('could not rename %s to %s: %s', fpath, new_path, reason))
        endif
        return
      endif
      RetargetBuffer(bnr, new_path)
      Done('')
    })
    if bnr > 0 && getbufvar(bnr, '&modified')
      # A rename moves what is on the host, so unsaved changes would be left
      # behind in a buffer pointing at a path that no longer exists.  A
      # remote:// buffer cannot be written with :write from here (its
      # BufWriteCmd is asynchronous), so the text goes through the API.
      if exists('*g:SimpleRemoteWriteFile') != 1
        Done('could not save unsaved changes before renaming ' .. fpath)
        return
      endif
      var text = join(getbufline(bnr, 1, '$'), "\n") .. "\n"
      call('g:SimpleRemoteWriteFile', [path, text, (ok: any, result: any) => {
        if !ok
          Done(printf('could not save unsaved changes before renaming %s: %s',
            fpath, string(result)))
          return
        endif
        setbufvar(bnr, '&modified', 0)
        Move()
      }])
      return
    endif
    Move()
    return
  endif

  if kind ==# 'delete'
    var recursive = get(operation, 'recursive', false) ? true : false
    var ignore_if_not_exists = get(operation, 'ignore_if_not_exists', false) ? true : false
    var script = printf('if [ ! -e %s ]; then echo missing; exit 3; fi; '
      .. 'if [ -d %s ]; then '
      .. 'if [ %d -eq 1 ]; then rm -rf %s; '
      .. 'elif [ -n "$(ls -A %s)" ]; then echo notempty; exit 5; '
      .. 'else rmdir %s; fi; '
      .. 'else rm -f %s; fi',
      quoted, quoted, recursive ? 1 : 0, quoted, quoted, quoted, quoted)
    RemoteExecute(script, (ok: bool, output: string) => {
      var reason = trim(output)
      if !ok
        if reason ==# 'missing' && ignore_if_not_exists
          Done('')
        elseif reason ==# 'missing'
          Done('delete target does not exist: ' .. fpath)
        elseif reason ==# 'notempty'
          Done('delete refused, directory is not empty: ' .. fpath)
        else
          Done(printf('could not delete %s: %s', fpath, reason))
        endif
        return
      endif
      var bnr = BufnrForPath(fpath)
      if bnr > 0
        # BufUnload runs OnBufClose, so the server hears about the didClose.
        try
          execute 'bwipeout! ' .. bnr
        catch
        endtry
      endif
      Done('')
    })
    return
  endif

  Done('unknown workspace edit operation: ' .. kind)
enddef

# g:SimpleRemoteExecute() with its (ok, output) callback, through call() so
# the plugin compiles and loads without SimpleRemote on the runtimepath.
def RemoteExecute(script: string, Cb: func(bool, string))
  call('g:SimpleRemoteExecute', [script, (ok: any, output: any) => {
    Cb(ok ? true : false, type(output) == v:t_string ? output : string(output))
  }])
enddef

export def ApplyTextEdits(bufnr: number, edits: list<dict<any>>)
  # Sort edits in reverse order to avoid offset issues
  var sorted = sort(copy(edits), (a, b) => {
    if a.line != b.line
      return b.line - a.line
    endif
    return b.character - a.character
  })

  for edit in sorted
    var sl = get(edit, 'line', 0) + 1
    var el = get(edit, 'end_line', get(edit, 'line', 0)) + 1
    var new_text = get(edit, 'new_text', '')
    var new_lines = split(new_text, "\n", true)

    if empty(new_lines)
      new_lines = ['']
    endif

    # Get existing text
    var lines = getbufline(bufnr, sl, el)
    if empty(lines)
      continue
    endif

    # LSP columns are UTF-16 code units; Vim buffer APIs and strpart() use bytes.
    var start_offset = get(edit, 'character', 0)
    var end_offset = get(edit, 'end_character', 0)

    var sc = Utf16ToByteOffset(lines[0], start_offset)
    var ec = Utf16ToByteOffset(lines[-1], end_offset)

    # Build the replacement
    var prefix = strpart(lines[0], 0, sc)
    var suffix = strpart(lines[-1], ec)

    new_lines[0] = prefix .. new_lines[0]
    new_lines[-1] = new_lines[-1] .. suffix

    # Keep one line in place so an empty replacement does not accidentally
    # delete the entire logical line.
    setbufline(bufnr, sl, new_lines[0])
    if el > sl
      deletebufline(bufnr, sl + 1, el)
    endif
    if len(new_lines) > 1
      appendbufline(bufnr, sl, new_lines[1 :])
    endif
  endfor
enddef

# ═════════════════════════════════════════════════════════
# Location helpers
# ═════════════════════════════════════════════════════════

def PushNavigationOrigin()
  # m' updates both the previous-context mark and this window's jumplist.
  # cursor() and same-buffer LSP jumps do not do that by themselves.
  normal! m'

  var cur_item = {
    bufnr: bufnr('%'),
    from: getpos('.'),
    tagname: expand('<cword>'),
  }
  try
    settagstack(winnr(), {items: [cur_item]}, 'a')
  catch
  endtry
enddef

# `character` is the LSP UTF-16 column, kept next to the byte column so a
# jump into a remote:// buffer that is still being read can place the cursor
# properly once the text is there (the byte column was computed against a
# line that did not exist yet).  -1 means "unknown; derive it from col".
def JumpToFilePosition(fpath: string, lnum: number, col: number,
    character: number = -1)
  PushNavigationOrigin()
  if fpath !=# expand('%:p')
    execute 'edit ' .. fnameescape(fpath)
  endif
  if DeferRemoteCursor(bufnr('%'), lnum, character >= 0 ? character : max([0, col - 1]))
    return
  endif
  cursor(lnum, col > 0 ? col : 1)
  normal! zvzz
enddef

def JumpToLocation(loc: dict<any>, context: dict<any> = {})
  if !empty(context) && !GoToNavigationWindow(context)
    echohl ErrorMsg
    echom '[SimpleCC] originating window is no longer available'
    echohl None
    return
  endif

  var uri = get(loc, 'uri', '')
  var lnum = get(loc, 'line', 0) + 1
  var character = get(loc, 'character', 0)
  var fpath = UriToPath(uri)
  PushNavigationOrigin()
  if fpath !=# expand('%:p')
    execute 'edit ' .. fnameescape(fpath)
  endif
  if DeferRemoteCursor(bufnr('%'), lnum, character)
    return
  endif
  cursor(lnum, Utf16LineColumn(getline(lnum), character))
  normal! zvzz
enddef

# The LSP column travels in the quickfix item's user_data so QfEnter() can
# hand it to JumpToFilePosition() for a deferred remote jump.
def QfCharacter(item: dict<any>): number
  var data = get(item, 'user_data', {})
  if type(data) == v:t_dict && type(get(data, 'character', '')) == v:t_number
    return data.character
  endif
  return -1
enddef

def LocationsToQuickfix(locs: list<dict<any>>, title: string,
    context: dict<any> = {})
  var qf_items: list<dict<any>> = []
  for loc in locs
    var uri = get(loc, 'uri', '')
    var fpath = UriToPath(uri)
    add(qf_items, {
      filename: fpath,
      lnum: get(loc, 'line', 0) + 1,
      col: UriUtf16Column(uri, get(loc, 'line', 0) + 1,
          get(loc, 'character', 0)),
      text: title,
      user_data: {character: get(loc, 'character', 0)},
    })
  endfor

  if !empty(context) && !GoToNavigationWindow(context)
    echohl ErrorMsg
    echom '[SimpleCC] originating window is no longer available'
    echohl None
    return
  endif

  # LSP result lists belong to the split that issued the request.  A location
  # list gives each source split its own list and, unlike :copen, can be placed
  # directly below that split in a multi-window layout.
  var source_winid = win_getid()
  setloclist(0, qf_items, 'r')
  belowright lopen
  w:simplecc_source_winid = source_winid
  SetupQfMappings()
enddef

def SetupQfMappings()
  # Buffer-local mappings on the quickfix window: <CR> jumps and auto-closes
  # the list; visual <CR> opens every selected entry (first in the window,
  # the rest in splits).
  nnoremap <buffer> <CR> <Cmd>call simplecc#QfEnter()<CR>
  xnoremap <buffer> <CR> :<C-u>call simplecc#QfEnterMulti()<CR>
enddef

export def QfEnter()
  var lnum = line('.')
  var info = get(getwininfo(win_getid()), 0, {})
  var is_loclist = get(info, 'loclist', 0) == 1
  var items = is_loclist ? getloclist(0) : getqflist()
  var source_winid = get(w:, 'simplecc_source_winid', 0)
  if lnum < 1 || lnum > len(items)
    return
  endif
  var item = items[lnum - 1]

  if is_loclist
    lclose
  else
    cclose
  endif
  if source_winid > 0 && !win_gotoid(source_winid)
    echohl ErrorMsg
    echom '[SimpleCC] originating window is no longer available'
    echohl None
    return
  endif

  var fname = bufname(get(item, 'bufnr', 0))
  if fname ==# ''
    return
  endif
  JumpToFilePosition(fnamemodify(fname, ':p'), get(item, 'lnum', 1),
      get(item, 'col', 1), QfCharacter(item))
enddef

export def QfEnterMulti()
  var lstart = line("'<")
  var lend = line("'>")
  var info = get(getwininfo(win_getid()), 0, {})
  var is_loclist = get(info, 'loclist', 0) == 1
  var items = is_loclist ? getloclist(0) : getqflist()
  var source_winid = get(w:, 'simplecc_source_winid', 0)
  if is_loclist
    lclose
  else
    cclose
  endif
  if source_winid > 0 && !win_gotoid(source_winid)
    echohl ErrorMsg
    echom '[SimpleCC] originating window is no longer available'
    echohl None
    return
  endif
  var first = true
  for i in range(lstart - 1, lend - 1)
    if i < 0 || i >= len(items)
      continue
    endif
    var it = items[i]
    if it.bufnr == 0
      continue
    endif
    var fname = bufname(it.bufnr)
    if first
      JumpToFilePosition(fnamemodify(fname, ':p'), it.lnum,
          it.col > 0 ? it.col : 1, QfCharacter(it))
      first = false
    else
      execute 'split ' .. fnameescape(fname)
      var character = QfCharacter(it)
      if !DeferRemoteCursor(bufnr('%'), it.lnum,
          character >= 0 ? character : max([0, it.col - 1]))
        cursor(it.lnum, it.col > 0 ? it.col : 1)
        normal! zz
      endif
    endif
  endfor
enddef

# ═════════════════════════════════════════════════════════
# Public API
# ═════════════════════════════════════════════════════════

# Approvals are editor-session state, never loaded from the repository. The
# daemon checks the exact bytes and source identity again before parsing.
var s_project_approval: any = v:null
var s_requires_project_trust = false
var s_project_trust_protocol = false

export def TrustProject()
  var root = FindProjectRoot()
  var remote = RemoteWorkspace()
  var path = ''
  var content = ''
  var identity: any = v:null
  if empty(remote)
    if get(g:, 'simplecc_config_path', '') !=# ''
      echom '[SimpleCC] Explicit user configuration does not require project approval'
      return
    endif
    root = substitute(resolve(fnamemodify(root, ':p')), '/$', '', '')
    if root ==# '' | root = '/' | endif
    for name in ['simplecc.json', '.simplecc.json']
      var candidate = root .. '/' .. name
      if filereadable(candidate)
        path = resolve(fnamemodify(candidate, ':p'))
        content = join(readfile(path, 'b'), "\n")
        break
      endif
    endfor
    if path ==# ''
      echom '[SimpleCC] No project configuration to approve'
      return
    endif
  else
    root = remote.root
    identity = {kind: remote.kind, target: remote.target, root: remote.root,
      runtime: get(remote, 'runtime', ''), runtime_jvide: get(remote, 'runtime_jvide', false)}
    var fetched = get(g:, 'vimrc_remote_simplecc_config', v:null)
    if type(fetched) != v:t_string
      echom '[SimpleCC] No fetched remote project configuration to approve'
      return
    endif
    content = fetched
  endif
  # Confirmation must show the actual executable configuration, not just a
  # repository-supplied friendly label. Nothing starts on an automatic prompt.
  var hash = sha256(content)
  var location = empty(remote) ? path : string(identity)
  if confirm('Allow this SimpleCC project configuration to launch programs?'
      .. "\nSource: " .. location .. "\nSHA256: " .. hash
      .. "\nReview the complete configuration:\n" .. content
      .. "\nApproval lasts only for this Vim session and these exact bytes.",
      "&Cancel\n&Allow", 1) != 2
    return
  endif
  s_project_approval = {root: root, path: path, sha256: hash, remote: identity}
  Restart()
enddef

export def UntrustProject()
  s_project_approval = v:null
  Stop()
  echom '[SimpleCC] Project approval cleared; language servers stopped'
enddef

# Hand the daemon the project root and the config path.  Called once per live
# daemon, from OnDaemonReady — including after an automatic crash restart, so
# the whole LSP session is rebuilt without the user asking.
def SendInitialize()
  s_root = FindProjectRoot()
  s_julia_environment = ''
  var remote = RemoteWorkspace()
  # A remote root is a path on the other host; testing it locally would at
  # best find an unrelated project of the same name.
  if empty(remote) && (filereadable(s_root .. '/JuliaProject.toml')
      || filereadable(s_root .. '/Project.toml'))
    s_julia_environment = s_root
  endif
  Log('project root: ' .. s_root)

  var id = NextId()
  s_initialize_id = id
  s_initializing = true
  s_initialize_remote_id = get(remote, 'id', -1)
  var configured = get(g:, 'simplecc_config_path', '')
  var python = EffectivePythonSelection(remote)
  s_initialize_python = python
  # The SimpleCC daemon runs locally, but in remote mode its language servers
  # and project config live remotely.  A local absolute config path would be
  # meaningless to the remote side, so let it discover remote simplecc.json.
  var config_path = !empty(remote) ? ''
        : configured ==# '' ? '' : fnamemodify(expand(configured), ':p')
  # Discovery can change between this request and the daemon's read. Require
  # the enforcing protocol even when no project file exists at this instant.
  s_requires_project_trust = !empty(remote) || config_path ==# ''
  Send({
    type: 'initialize',
    id: id,
    root: s_root,
    config_path: config_path,
    project_approval: s_project_approval,
    remote: empty(remote) ? v:null : {
      kind: remote.kind,
      target: remote.target,
      root: remote.root,
      runtime: get(remote, 'runtime', ''),
      runtime_jvide: get(remote, 'runtime_jvide', false),
    },
    remote_config: empty(remote) ? v:null
      : get(g:, 'vimrc_remote_simplecc_config', v:null),
    python_path: get(python, 'python', ''),
    python_lsp_path: get(python, 'lsp', ''),
  })
enddef

export def Start()
  if s_initialized || s_initializing
    Log('Start: already initialized or initializing')
    return
  endif
  if s_stopping
    Log('Start: daemon is stopping')
    return
  endif
  if IsRunning()
    # The process survived a failed initialize; re-run just that step.
    SendInitialize()
    return
  endif
  # Ensure() drives OnDaemonReady, which is what sends `initialize`.
  EnsureBackend()
enddef

export def Stop(restarting: bool = false)
  ClearDecorationCaches()
  # A manual stop cancels a queued restart; Restart() keeps the intent until
  # the daemon has really exited.
  s_restart_pending = restarting
  if !IsRunning() || s_stopping
    if !IsRunning()
      # The daemon is already gone, but the supervisor may have an automatic
      # restart queued behind its backoff timer — which is exactly the state a
      # user reaches for :SimpleCCStop in.  core#Stop() is the only thing that
      # cancels that timer, and it no-ops safely with no job, so call it
      # unconditionally or a manual stop is a no-op the daemon undoes.
      simplecc#core#Stop()
      if restarting
        s_restart_pending = false
        Start()
      else
        g:simplecc_status = ''
      endif
    endif
    return
  endif
  s_stopping = true
  s_initialized = false
  s_initializing = false
  s_initialize_id = 0
  StopFeatureTimers()
  g:simplecc_status = 'stopping'
  # `shutdown` is what tears the language servers down; killing the daemon
  # before it acknowledges orphans every rust-analyzer and gopls it started.
  # A timeout answers with an error event and stops the daemon just the same,
  # so a wedged daemon cannot make :SimpleCCStop hang.
  simplecc#core#Request({type: 'shutdown', id: NextId()},
    (_) => simplecc#core#Stop(), 2000)
enddef

export def Restart()
  simplecc#core#ClearBreaker()
  if IsRunning() || s_stopping
    Stop(true)
  else
    Start()
  endif
enddef

# ═════════════════════════════════════════════════════════
# SimpleRemote workspaces
# ═════════════════════════════════════════════════════════
#
# SimpleCC is the single owner of its lifecycle in a remote workspace:
# SimpleRemote only publishes g:simpleremote_workspace and fires events, and
# the handlers below decide what, if anything, to do.  Every one of them is
# registered unconditionally in plugin/simplecc.vim and reads its payload from
# g:simpleremote_event, so the plugin behaves identically without SimpleRemote.

# User SimpleRemoteConnected / SimpleRemoteDisconnected: point the daemon at
# the workspace that is now active — a full restart, since every language
# server has to be launched on the other side of the connection (or back
# here).  Two things keep that from happening more often than needed:
#
# - Disconnected with reason 'reconnect' is the first half of a workspace
#   switch; Connected follows.  Restarting the local servers in between only
#   to restart the remote ones a moment later is skipped, and the daemon keeps
#   serving the previous workspace until the new one is announced.
# - Connected for the workspace generation the daemon was already initialized
#   for (a manual :SimpleCCRestart raced the event, or the event fires twice)
#   is a no-op.
export def OnRemoteWorkspace()
  var event = get(g:, 'simpleremote_event', {})
  if type(event) != v:t_dict
    event = {}
  endif
  var name = get(event, 'event', '')
  if name ==# 'SimpleRemoteDisconnected' && get(event, 'reason', '') ==# 'reconnect'
    Log('remote workspace is being replaced; waiting for the next connection')
    return
  endif
  var target = get(RemoteWorkspace(), 'id', -1)
  if target == s_initialize_remote_id && (s_initialized || s_initializing)
        && IsRunning()
    Log(printf('remote workspace %d is already being served', target))
    return
  endif
  if s_remote_restart_timer > 0
    timer_stop(s_remote_restart_timer)
  endif
  s_remote_restart_timer = timer_start(0, (_) => {
    s_remote_restart_timer = 0
    if IsRunning() || s_initialized || s_initializing || g:simplecc_auto_start
      Restart()
    endif
  })
enddef

# User SimpleRemoteBufferRead: SimpleRemote just filled a remote:// buffer
# (its BufReadCmd is asynchronous, so BufReadPost never fires for these and
# FileType only does when the filetype was still unset).  Attach the buffer
# if its filetype is known and it is not open on the server yet, then wake
# whatever was waiting for its contents: a deferred jump, or a workspace edit
# that must not touch the buffer before the real text is in it.
export def OnRemoteBufferRead()
  var event = get(g:, 'simpleremote_event', {})
  var bnr = type(event) == v:t_dict ? get(event, 'bufnr', 0) : 0
  if type(bnr) != v:t_number || bnr <= 0 || !bufexists(bnr)
    return
  endif
  if s_initialized && BufFt(bnr) !=# '' && !has_key(s_doc_versions, BufUri(bnr))
    if bnr == bufnr('%')
      OnBufOpen()
    else
      var winid = bufwinid(bnr)
      if winid > 0
        win_execute(winid, 'call simplecc#OnBufOpen()')
      else
        # Hidden (bufload()ed by a workspace edit, or re-read after a
        # reconnect while another buffer is on screen): the server still
        # needs the document.
        SendDidOpen(bnr)
      endif
    endif
  endif
  DispatchRemoteBufferRead(bnr)
enddef

# User SimpleRemoteConfigChanged: the remote simplecc.json was fetched again
# on a live connection (after :SimpleCCConfig was saved, or
# :SimpleRemoteReloadConfig).  Hot-reload it; a restart is only needed when
# commands or filetypes change, and that is the user's call as it is locally.
export def OnRemoteConfigChanged()
  if !s_initialized
    return
  endif
  if empty(RemoteWorkspace())
    return
  endif
  Log('remote configuration changed; reloading')
  ReloadConfiguration()
enddef

# User SimpleRemoteFilesChanged: files created, changed or deleted on the
# remote host outside a buffer write (the remote tree, uploads, API writes).
# The daemon runs no filesystem watcher for a remote workspace, so this is
# the only way the language servers learn that a module appeared or went.
export def OnRemoteFilesChanged()
  if !s_initialized
    return
  endif
  var event = get(g:, 'simpleremote_event', {})
  if type(event) != v:t_dict
    return
  endif
  var changes: list<dict<any>> = []
  for change in get(event, 'changes', [])
    if type(change) != v:t_dict
      continue
    endif
    var path = get(change, 'path', '')
    if type(path) != v:t_string || path !~# '^/'
      continue
    endif
    add(changes, {
      uri: PathToUri('remote://' .. path),
      type: WatchedFileChangeType(get(change, 'type', 'changed')),
    })
  endfor
  if empty(changes)
    return
  endif
  Log(printf('forwarding %d watched-file change(s)', len(changes)))
  Send({type: 'workspace/didChangeWatchedFiles', id: NextId(), changes: changes})
enddef

# LSP FileChangeType: Created = 1, Changed = 2, Deleted = 3.  Anything else
# an event carries — including nothing at all — is a plain change, which is
# what a server has to re-read either way.
def WatchedFileChangeType(kind: any): number
  var name = type(kind) == v:t_string ? kind : ''
  if name ==# 'created'
    return 1
  elseif name ==# 'deleted'
    return 3
  endif
  return 2
enddef

# User SimpleRemoteRuntimeReady: the runtime probe finished, possibly after
# the daemon was already initialized without it.  Only when that changes what
# `initialize` would send as the Python interpreter and language server —
# i.e. the user has no :SimpleCCPython selection and the probe found
# something — is a restart worth its cost.
export def OnRemoteRuntimeReady()
  if !g:simplecc_remote_auto_restart
    return
  endif
  var remote = RemoteWorkspace()
  if empty(remote) || get(remote, 'id', -1) != s_initialize_remote_id
    # Not initialized for this workspace (yet): the pending restart reads
    # the probe when it sends `initialize`.
    return
  endif
  if !(s_initialized || s_initializing)
    return
  endif
  var python = EffectivePythonSelection(remote)
  if python.python ==# s_initialize_python.python
        && python.lsp ==# s_initialize_python.lsp
    return
  endif
  Log(printf('runtime probe changed the Python selection to %s / %s; restarting',
    python.python, python.lsp))
  Restart()
enddef

export def PythonEnvironment(python: string = '', lsp: string = '')
  if empty(python)
    DiscoverPythonEnvironments()
  elseif python ==# 'auto'
    SavePythonSelection({python: '', lsp: ''})
  else
    SavePythonSelection({python: fnamemodify(python, ':p'), lsp: lsp})
  endif
enddef

# A one-shot readout of everything that has to be right for SimpleCC to work,
# so a user reporting "completion does nothing" can paste one thing.
# ═════════════════════════════════════════════════════════
# Health
# ═════════════════════════════════════════════════════════
#
# :SimpleCCHealth is the first thing a user runs and the first thing that ends
# up in a bug report, so it answers the questions a bug report has to answer:
# what is installed, whether the two halves of the plugin are the same age,
# what the configuration actually says, what is running, and why *this* buffer
# is or is not being served.  Every line is
#
#     [LEVEL] fact — what to do about it
#
# and every problem carries its own remedy, because the person reading it is
# by definition someone who does not already know.

def HealthLine(level: string, fact: string, remedy: string = ''): string
  return printf('[%s] %s%s', level, fact, remedy ==# '' ? '' : ' — ' .. remedy)
enddef

def RelativeToPlugin(path: string): string
  var prefix = s_plugin_root .. '/'
  return strpart(path, 0, len(prefix)) ==# prefix ? strpart(path, len(prefix)) : path
enddef

# The newest file the daemon would have to be rebuilt from, so that a daemon
# older than it can be reported as stale.
def NewestPluginSource(): dict<any>
  var newest = {name: '', time: 0}
  for path in jvide#daemon#Sources('simplecc')
    var stamp = getftime(path)
    if stamp > newest.time
      newest = {name: RelativeToPlugin(path), time: stamp}
    endif
  endfor
  return newest
enddef

def HealthEnvironment(): list<string>
  var lines = ['ENVIRONMENT']
  add(lines, HealthLine(v:version >= 900 ? 'OK' : 'ERROR',
    printf('Vim %d.%d%s', v:version / 100, v:version % 100,
      has('patch-9.1.0') ? ' (9.1 or newer)' : ''),
    v:version >= 900 ? '' : 'SimpleCC needs Vim 9.0 or newer'))
  # Each of these disables a specific feature rather than the whole plugin, so
  # they are named with what is lost.
  for [feature, needed_for] in items({
      job: 'the daemon cannot be started at all',
      channel: 'the daemon cannot be talked to at all',
      timers: 'debounced completion, diagnostics and hints stop working',
      textprop: 'inlay hints, virtual diagnostics and semantic tokens are off',
      popupwin: 'hover, signature help and diagnostic floats are off',
      })
    add(lines, HealthLine(has(feature) ? 'OK' : 'ERROR',
      printf('+%s: %s', feature, has(feature) ? 'available' : 'missing'),
      has(feature) ? '' : needed_for))
  endfor
  # LSP positions are UTF-16 code units and every conversion here assumes the
  # buffer bytes are UTF-8; anything else silently misplaces every column.
  add(lines, HealthLine(&encoding ==# 'utf-8' ? 'OK' : 'ERROR',
    'encoding: ' .. &encoding,
    &encoding ==# 'utf-8' ? '' : 'set encoding=utf-8; LSP columns are UTF-16 over UTF-8'))
  return lines
enddef

def HealthBinary(): list<string>
  var lines = ['BINARY']
  var exe = FindBackend()
  if exe ==# ''
    add(lines, HealthLine('ERROR', 'daemon: not found',
      'run :JVideBuild or set g:simplecc_daemon_path'))
    return lines
  endif
  var built = getftime(exe)
  add(lines, HealthLine('OK', printf('daemon: %s (built %s)', exe,
    built > 0 ? strftime('%Y-%m-%d %H:%M', built) : 'unknown')))

  # The most common failure in this suite by a distance: a plugin manager pulls
  # new Vim files and never rebuilds the Rust binary sitting next to them, so
  # the two halves speak different protocols and the only symptom is a feature
  # that quietly does nothing.
  var newest = NewestPluginSource()
  if newest.time == 0
    add(lines, HealthLine('INFO', 'no plugin sources next to the daemon',
      'installed without sources; age cannot be compared'))
  elseif built <= 0
    add(lines, HealthLine('WARN', 'daemon mtime is unknown',
      'age cannot be compared; rebuild with :JVideBuild if features look stale'))
  elseif newest.time > built
    add(lines, HealthLine('ERROR',
      printf('daemon is older than the plugin: %s changed %s', newest.name,
        strftime('%Y-%m-%d %H:%M', newest.time)),
      'run :JVideBuild, then restart Vim'))
  elseif newest.time == built
    add(lines, HealthLine('OK', 'daemon is as new as every plugin source'))
  else
    add(lines, HealthLine('OK', 'daemon is newer than every plugin source'))
  endif
  return lines
enddef

# Where `:SimpleCCInstall` puts a managed server: not on $PATH, so a command
# that resolves nowhere else may still be perfectly fine.
def ManagedServerBase(): string
  if has('mac')
    return expand('~/Library/Application Support/simplecc/servers')
  endif
  var xdg = getenv('XDG_DATA_HOME')
  var base = type(xdg) == v:t_string && xdg !=# '' ? xdg : expand('~/.local/share')
  return base .. '/simplecc/servers'
enddef

def ResolveServerCommand(name: string, cmd: string): string
  if cmd ==# ''
    return ''
  endif
  if cmd =~# '/'
    return executable(cmd) ? fnamemodify(expand(cmd), ':p') : ''
  endif
  var found = exepath(cmd)
  if found !=# ''
    return found
  endif
  for path in glob(ManagedServerBase() .. '/' .. name .. '/**/' .. cmd, true, true)
    if executable(path)
      return path
    endif
  endfor
  return ''
enddef

# One languageServers entry.  For a remote workspace the command runs on the
# other host, where neither executable() nor :SimpleCCInstall can reach: the
# entry is validated for shape and reported as remote, and a command that is
# missing over there shows up as the server's own startup error.
def HealthServerConfig(name: string, spec: any, remote: dict<any> = {}): list<string>
  if type(spec) != v:t_dict
    return [HealthLine('ERROR', printf('server %s: not an object', name),
      'each languageServers entry must be a JSON object')]
  endif
  var lines: list<string> = []
  var cmd = get(spec, 'command', '')
  if type(cmd) != v:t_string || cmd ==# ''
    add(lines, HealthLine('ERROR', printf('server %s: no "command"', name),
      'the entry can never start anything'))
    return lines
  endif
  var filetypes = get(spec, 'filetypes', [])
  if type(filetypes) != v:t_list || empty(filetypes)
    add(lines, HealthLine('WARN', printf('server %s: no "filetypes"', name),
      'no buffer will ever select it'))
  endif
  if !empty(remote)
    add(lines, HealthLine('INFO', printf('server %s: %s%s on %s:%s', name, cmd,
      type(filetypes) == v:t_list && !empty(filetypes)
        ? ' [' .. join(filetypes, ', ') .. ']' : '',
      get(remote, 'kind', ''), get(remote, 'target', '')),
      'the command must be on the remote PATH (or the project .venv/bin); a missing one is reported when the server starts'))
    return lines
  endif
  var resolved = ResolveServerCommand(name, cmd)
  if resolved ==# ''
    add(lines, HealthLine('ERROR',
      printf('server %s: command "%s" is not executable', name, cmd),
      printf(':SimpleCCInstall %s, or fix "command" in the config', name)))
  else
    add(lines, HealthLine('OK', printf('server %s: %s%s', name, resolved,
      type(filetypes) == v:t_list && !empty(filetypes)
        ? ' [' .. join(filetypes, ', ') .. ']' : '')))
  endif
  return lines
enddef

# The remote workspace's configuration: what SimpleRemote fetched from
# <root>/simplecc.json into g:vimrc_remote_simplecc_config, which is what
# `initialize` and every reload hand the daemon in place of a local file.
def HealthRemoteConfig(remote: dict<any>): list<string>
  var lines = ['CONFIG']
  var config_path = RemoteConfigPath(remote)
  var config = get(g:, 'vimrc_remote_simplecc_config', '')
  if type(config) != v:t_string || config ==# ''
    var fallback = expand('~/.config/simplecc/simplecc.json')
    add(lines, HealthLine('INFO', printf('remote config: none (%s not found on %s:%s)',
      config_path, get(remote, 'kind', ''), get(remote, 'target', '')),
      filereadable(fallback)
        ? 'the daemon falls back to the LOCAL ' .. fallback .. '; :SimpleCCConfig creates one in the workspace'
        : 'using built-in defaults; :SimpleCCConfig creates one in the workspace'))
    return lines
  endif
  add(lines, HealthLine('OK', printf('remote config: %s (%d bytes, fetched by SimpleRemote)',
    config_path, strlen(config))))
  var parsed: any
  try
    parsed = json_decode(config)
  catch
    add(lines, HealthLine('ERROR', 'remote config is not valid JSON: ' .. v:exception,
      'the daemon keeps using built-in defaults until it parses'))
    return lines
  endtry
  if type(parsed) != v:t_dict
    add(lines, HealthLine('ERROR', 'remote config is not a JSON object',
      'the whole file is ignored'))
    return lines
  endif
  var servers = get(parsed, 'languageServers', {})
  if type(servers) != v:t_dict || empty(servers)
    add(lines, HealthLine('WARN', 'remote config declares no "languageServers"',
      'only the built-in defaults can start a server'))
    return lines
  endif
  for name in sort(keys(servers))
    extend(lines, HealthServerConfig(name, servers[name], remote))
  endfor
  return lines
enddef

def HealthConfig(): list<string>
  var remote = RemoteWorkspace()
  if !empty(remote)
    return HealthRemoteConfig(remote)
  endif
  var lines = ['CONFIG']
  var configured = get(g:, 'simplecc_config_path', '')
  if configured !=# '' && !filereadable(fnamemodify(expand(configured), ':p'))
    add(lines, HealthLine('ERROR',
      'g:simplecc_config_path names a file that does not exist: ' .. configured,
      'fix the path, or clear the option to use the search order'))
  endif

  # ActiveConfigPath() is the search the plugin actually performs; the old
  # hard-coded ~/.simplecc.json named a file it never reads.
  var cfg = ActiveConfigPath()
  if cfg ==# ''
    add(lines, HealthLine('INFO', 'user config: none, using built-in defaults',
      ':SimpleCCConfig writes a starting point'))
    return lines
  endif
  add(lines, HealthLine('OK', 'user config: ' .. cfg))

  var parsed: any
  try
    parsed = json_decode(join(readfile(cfg), "\n"))
  catch
    add(lines, HealthLine('ERROR', 'config is not valid JSON: ' .. v:exception,
      'the daemon keeps using built-in defaults until it parses'))
    return lines
  endtry
  if type(parsed) != v:t_dict
    add(lines, HealthLine('ERROR', 'config is not a JSON object',
      'the whole file is ignored'))
    return lines
  endif

  var servers = get(parsed, 'languageServers', {})
  if type(servers) != v:t_dict || empty(servers)
    add(lines, HealthLine('WARN', 'config declares no "languageServers"',
      'only the built-in defaults can start a server'))
    return lines
  endif
  for name in sort(keys(servers))
    extend(lines, HealthServerConfig(name, servers[name]))
  endfor
  return lines
enddef

# The SimpleRemote workspace the daemon serves, if any: where the language
# servers run, how they are launched, and what the runtime probe found —
# the facts behind "completion works locally but not on my server".
def HealthRemote(): list<string>
  var lines = ['REMOTE']
  var remote = RemoteWorkspace()
  if empty(remote)
    add(lines, HealthLine('INFO', 'remote workspace: none',
      exists('*g:SimpleRemoteConnect') == 1
        ? 'language servers run locally; :SimpleRemoteConnect moves them to a host'
        : 'language servers run locally'))
    return lines
  endif
  add(lines, HealthLine('OK', printf('workspace: %s:%s %s (generation %s)',
    get(remote, 'kind', ''), get(remote, 'target', ''), get(remote, 'root', ''),
    string(get(remote, 'id', '?')))))
  var mode = get(remote, 'mode', 'virtual')
  var local_root = get(remote, 'local_root', '')
  add(lines, HealthLine('INFO', printf('mode: %s%s', mode,
    local_root ==# '' ? ' (remote:// buffers)' : ', projected at ' .. local_root)))
  var runtime = get(remote, 'runtime', '')
  if type(runtime) != v:t_string || runtime ==# ''
    add(lines, HealthLine('WARN', 'runtime: none; servers start through plain ssh/docker',
      'run :JVideBuild to enable the shared connection'))
  else
    add(lines, HealthLine(executable(runtime) ? 'OK' : 'ERROR',
      printf('runtime: %s%s (protocol %s)', runtime,
        get(remote, 'runtime_version', '') ==# '' ? '' : ' v' .. get(remote, 'runtime_version', ''),
        get(remote, 'protocol', '?')),
      executable(runtime) ? 'language servers launch through SimpleRemote'
        : 'not executable; run :JVideBuild'))
  endif
  var probe = get(remote, 'probe', {})
  if type(probe) != v:t_dict || ProbePending(probe)
    add(lines, HealthLine('INFO', 'runtime probe: not run yet',
      ':SimpleRemoteProbe; Python defaults come from :SimpleCCPython until then'))
  else
    var probe_error = get(probe, 'error', '')
    if type(probe_error) == v:t_string && probe_error !=# ''
      add(lines, HealthLine('WARN', 'runtime probe: ' .. probe_error, ':SimpleRemoteProbe to retry'))
    endif
    # Probe values are whatever the probe output parsed to, so they are read
    # untyped and normalised before anything compares them (E1030).
    var python = ProbeString(probe, 'python')
    var lsp = ProbeString(probe, 'python_lsp')
    add(lines, HealthLine(python ==# '' ? 'WARN' : 'OK',
      'remote python: ' .. (python ==# '' ? '(none found)' : python
        .. (ProbeString(probe, 'python_version') ==# '' ? ''
          : ' (' .. ProbeString(probe, 'python_version') .. ')')),
      python ==# '' ? 'no python3/python on the remote PATH; :SimpleCCPython names one' : ''))
    add(lines, HealthLine(lsp ==# '' ? 'WARN' : 'OK',
      'remote python LSP: ' .. (lsp ==# '' ? '(none found)' : lsp),
      lsp ==# '' ? 'no pyright-langserver/basedpyright-langserver on the remote PATH or project .venv/bin' : ''))
    var details: list<string> = []
    for key in ['uname', 'host', 'runtime_ms', 'node', 'git', 'rg']
      var value = ProbeString(probe, key)
      if value !=# ''
        add(details, printf('%s=%s', key, value))
      endif
    endfor
    if !empty(details)
      add(lines, HealthLine('INFO', 'probe: ' .. join(details, ' ')))
    endif
  endif
  var selection = PythonSelection()
  var effective = EffectivePythonSelection(remote)
  if selection.python !=# '' || selection.lsp !=# ''
    add(lines, HealthLine('INFO', printf('python selection: %s / %s (:SimpleCCPython)',
      selection.python ==# '' ? '(auto)' : selection.python,
      selection.lsp ==# '' ? '(auto)' : selection.lsp)))
  elseif effective.python !=# '' || effective.lsp !=# ''
    add(lines, HealthLine('INFO', printf('python selection: %s / %s (from the runtime probe)',
      effective.python ==# '' ? '(auto)' : effective.python,
      effective.lsp ==# '' ? '(auto)' : effective.lsp)))
  else
    add(lines, HealthLine('INFO', 'python selection: automatic (remote project .venv, then PATH)'))
  endif
  if s_initialize_remote_id != get(remote, 'id', -1) && (s_initialized || s_initializing)
    add(lines, HealthLine('WARN', 'the daemon was initialized for another workspace',
      ':SimpleCCRestart, or wait for the SimpleRemoteConnected restart'))
  endif
  return lines
enddef

def HealthRuntime(): list<string>
  var lines = ['RUNTIME']
  # Process facts come from the supervisor that owns the process: uptime,
  # crash and restart counts, and whether the crash-loop breaker has tripped.
  extend(lines, simplecc#core#HealthLines())
  add(lines, HealthLine(s_initialized ? 'OK' : (IsRunning() ? 'WARN' : 'ERROR'),
    'LSP session: ' .. (!IsRunning() ? 'no daemon'
      : (s_initialized ? 'initialized'
      : (s_initializing ? 'initializing…' : 'running, not initialized'))),
    s_initialized ? '' : (IsRunning() ? 'give it a moment, then :SimpleCCRestart'
      : ':SimpleCCStart')))
  add(lines, HealthLine('INFO', 'workspace root: ' ..
    (s_root ==# '' ? '(none)' : s_root)
    .. (s_initialize_remote_id >= 0 && s_root !=# '' ? ' (remote)' : '')))
  if s_julia_environment !=# ''
    add(lines, HealthLine('INFO', 'Julia environment: ' .. s_julia_environment))
  endif

  if empty(s_server_caps)
    add(lines, HealthLine(g:simplecc_status ==# '' ? 'WARN' : 'INFO',
      'language servers: ' .. (g:simplecc_status ==# ''
        ? 'none running' : g:simplecc_status .. ' (capabilities not reported)'),
      g:simplecc_status ==# '' ? 'open a file whose filetype a server claims' : ''))
  endif
  for server in sort(keys(s_server_caps))
    var caps = s_server_caps[server]
    var provided = sort(keys(filter(copy(caps), (_, on) => !!on)))
    add(lines, HealthLine('OK', printf('server %s: %s', server,
      empty(provided) ? 'no capabilities advertised' : join(provided, ', '))))
  endfor

  var restarted: list<string> = []
  for [server, state] in items(s_server_restarts)
    if get(state, 'count', 0) > 0
      add(restarted, printf('%s×%d', server, get(state, 'count', 0)))
    endif
  endfor
  if !empty(restarted)
    add(lines, HealthLine('WARN', 'server restarts: ' .. join(restarted, ', '),
      'the server is crashing; :SimpleCCLog has its stderr'))
  endif

  var diag_total = 0
  var diag_servers: dict<bool> = {}
  for by_server in values(s_diagnostics)
    for [server, items] in items(by_server)
      diag_total += len(items)
      diag_servers[server] = true
    endfor
  endfor
  add(lines, HealthLine('INFO', printf('diagnostics: %d across %d files',
    diag_total, len(s_diagnostics))))
  # With two servers per filetype it matters which one an error came from, and
  # which one g:simplecc_diag_sources is currently hiding.
  if len(diag_servers) > 1
    add(lines, HealthLine('INFO', 'diagnostic sources: ' ..
      join(sort(keys(diag_servers))->map((_, name) => name ==# '' ? '(unnamed)' : name), ', ')))
  endif
  var diag_filter = DiagSources()
  if !empty(diag_filter)
    add(lines, HealthLine('INFO', 'diagnostic sources shown: ' .. join(diag_filter, ', '),
      'g:simplecc_diag_sources hides every other server'))
  endif
  add(lines, HealthLine('INFO', printf('open documents: %d', len(s_doc_versions))))
  return lines
enddef

# Why *this* buffer is or is not being served, which is the question behind
# almost every "it does nothing in my file" report.
def HealthContext(bnr: number): list<string>
  var lines = ['CONTEXT (buffer ' .. bnr .. ')']
  var name = bufname(bnr)
  add(lines, HealthLine('INFO', 'file: ' .. (name ==# '' ? '(unnamed)' : name)))
  var buftype = getbufvar(bnr, '&buftype', '')
  var remote_info = getbufvar(bnr, 'vimrc_remote', {})
  var is_remote = type(remote_info) == v:t_dict && !empty(remote_info)
  if is_remote
    var remote = RemoteWorkspace()
    var current = !empty(remote)
      && get(remote_info, 'generation', -1) == get(remote, 'id', -2)
    add(lines, HealthLine(current ? 'OK' : 'WARN',
      printf('remote file: %s (connection %s)', get(remote_info, 'path', ''),
        current ? 'current' : empty(remote) ? 'closed' : 'previous'),
      current ? '' : 'not sent to a server until it is re-read on the active connection (:edit!)'))
  elseif name =~# '^remote://'
    add(lines, HealthLine('WARN', 'remote file: not read yet',
      'SimpleRemote has not delivered its contents; nothing is sent until it does'))
  elseif buftype ==# 'acwrite'
    add(lines, HealthLine('INFO', 'buftype: acwrite',
      'sent to the server under its buffer name like a file'))
  elseif buftype !=# ''
    add(lines, HealthLine('WARN', 'buftype: ' .. buftype,
      'special buffers are never sent to a language server'))
  endif
  # "Why does nothing work in this file?" while connected is almost always
  # this: the servers run on the host, and this buffer is not a file there.
  var context_remote = RemoteWorkspace()
  if !is_remote && name !=# '' && name !~# '^remote://' && !empty(context_remote)
      && empty(RemotePath(name, context_remote))
    add(lines, HealthLine('WARN', 'local file: outside the remote workspace',
      printf('the language servers run on %s:%s; local buffers are not sent while connected',
        get(context_remote, 'kind', ''), get(context_remote, 'target', ''))))
  endif
  var ft = BufFt(bnr)
  add(lines, HealthLine(ft ==# '' ? 'WARN' : 'OK',
    'filetype: ' .. (ft ==# '' ? '(none)' : ft),
    ft ==# '' ? 'set one, or no server can be selected' : ''))

  var uri = BufUri(bnr)
  if ft ==# '' || uri ==# 'file://'
    add(lines, HealthLine('WARN', 'document: not sent to the daemon',
      'an unnamed buffer or one with no filetype is skipped'))
    return lines
  endif
  if !has_key(s_doc_versions, uri)
    add(lines, HealthLine('ERROR', 'document: never opened on the server',
      IsRunning() ? ':edit! to re-trigger, or :SimpleCCRestart' : ':SimpleCCStart'))
    return lines
  endif
  add(lines, HealthLine('OK', printf('document: open, version %d',
    s_doc_versions[uri])))
  # Text the server has not seen yet is exactly how a stale completion or a
  # diagnostic on the wrong line happens.
  var live = getbufvar(bnr, 'changedtick', 0)
  var sent = get(s_doc_changedticks, uri, 0)
  add(lines, HealthLine(live == sent ? 'OK' : 'WARN',
    printf('sync: changedtick %d, server has %d', live, sent),
    live == sent ? '' : 'unsent edits; they flush on the next change or save'))
  add(lines, HealthLine('INFO', printf("native options: omnifunc=%s tagfunc=%s formatexpr=%s",
    getbufvar(bnr, '&omnifunc', '') ==# '' ? '(none)' : getbufvar(bnr, '&omnifunc', ''),
    getbufvar(bnr, '&tagfunc', '') ==# '' ? '(none)' : getbufvar(bnr, '&tagfunc', ''),
    getbufvar(bnr, '&formatexpr', '') ==# '' ? '(none)' : getbufvar(bnr, '&formatexpr', ''))))
  return lines
enddef

# The whole report, as text.  Kept separate from the buffer it is rendered into
# so a test can read it without a window.
export def HealthReport(): list<string>
  var lines: list<string> = ['SimpleCC health — ' .. strftime('%Y-%m-%d %H:%M:%S')]
  for section in [HealthEnvironment(), HealthBinary(), HealthRemote(),
                  HealthConfig(), HealthRuntime(), HealthContext(bufnr('%'))]
    add(lines, '')
    extend(lines, section)
  endfor
  add(lines, '')
  add(lines, HealthLine('INFO', ':SimpleCCLog shows the daemon transcript'))
  return lines
enddef

export def Health()
  # The report is rendered into a scratch buffer rather than echoed: it is
  # longer than the message area, and it exists to be read, scrolled and
  # pasted into a bug report.
  var lines = HealthReport()
  # Running :SimpleCCHealth twice used to abort with E95 on the second run and
  # leave the new, empty window behind, because the name was still taken by the
  # report already on screen.  Reuse that window instead: a health report is a
  # thing you re-run after changing something, and comparing it against the
  # previous one is not worth a second window.
  # Located by exact name rather than through bufnr(): that takes a regexp, and
  # the brackets this name is made of are a character class.
  const NAME = '[SimpleCC health]'
  var existing = 0
  for info in getbufinfo()
    if fnamemodify(info.name, ':t') ==# NAME
      existing = info.bufnr
      break
    endif
  endfor
  var winid = existing > 0 ? get(win_findbuf(existing), 0, 0) : 0
  if winid > 0
    win_gotoid(winid)
  else
    new
    if existing > 0
      # Hidden or listed elsewhere: the name is taken but nothing shows it.
      execute 'silent! bwipeout' existing
    endif
    setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted
    execute 'silent file' fnameescape(NAME)
  endif
  setlocal modifiable
  silent deletebufline('%', 1, '$')
  setline(1, lines)
  setlocal nomodifiable nomodified
  normal! gg
enddef

export def Status()
  if !IsRunning()
    echo '[SimpleCC] not running'
    return
  endif
  if !s_initialized
    echo '[SimpleCC] starting...'
    return
  endif
  var julia_env = s_julia_environment ==# '' ? '' : ' | Julia env: ' .. s_julia_environment
  var remote = ''
  if exists('*g:SimpleRemoteStatusline') == 1
    var statusline = call('g:SimpleRemoteStatusline', [])
    if type(statusline) == v:t_string && statusline !=# ''
      remote = ' | remote: ' .. statusline
    endif
  endif
  echo printf('[SimpleCC] running | root: %s | server: %s%s%s',
      s_root, g:simplecc_status, julia_env, remote)
enddef

export def JuliaActivateEnvironment(path: string = '')
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  if &filetype !=# 'julia'
    echohl ErrorMsg
    echom '[SimpleCC] Julia environment activation requires a Julia buffer'
    echohl None
    return
  endif

  var environment = path ==# '' ? FindNearestJuliaEnvironment() : NormalizeJuliaEnvironment(path)
  if environment ==# ''
    var detail = path ==# ''
        ? 'No Project.toml or JuliaProject.toml found'
        : 'Not a Julia environment: ' .. path
    echohl ErrorMsg
    echom '[SimpleCC] ' .. detail
    echohl None
    return
  endif

  SendWithCb({
    type: 'julia/activateEnvironment',
    id: NextId(),
    languageId: 'julia',
    envPath: environment,
  }, OnJuliaEnvironmentActivation)
  echo '[SimpleCC] Activating Julia environment: ' .. environment
enddef

export def JuliaRefreshLanguageServer()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  if &filetype !=# 'julia'
    echohl ErrorMsg
    echom '[SimpleCC] Julia language server refresh requires a Julia buffer'
    echohl None
    return
  endif

  SendWithCb({
    type: 'julia/refreshLanguageServer',
    id: NextId(),
    languageId: 'julia',
  }, OnJuliaLanguageServerRefresh)
enddef

export def ReloadConfiguration()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif

  var configured = get(g:, 'simplecc_config_path', '')
  var remote = RemoteWorkspace()
  # Same rule as `initialize`: in a remote workspace the configuration is the
  # remote simplecc.json SimpleRemote fetched, never a local file — a local
  # path would make the daemon read this machine's config for that host.
  var config_path = !empty(remote) ? ''
        : configured ==# '' ? '' : fnamemodify(expand(configured), ':p')
  var project_selected = !empty(remote) || config_path ==# ''
  if project_selected && !s_project_trust_protocol
    echom '[SimpleCC] Rebuild jvide-daemon before loading project configuration'
    return
  endif
  var request = {
    type: 'workspace/reloadConfiguration',
    id: NextId(),
    configPath: config_path,
    project_approval: s_project_approval,
  }
  if !empty(remote)
    var config = get(g:, 'vimrc_remote_simplecc_config', v:null)
    request.remoteConfig = type(config) == v:t_string && config !=# '' ? config : v:null
  endif
  SendWithCb(request, OnConfigurationReload)
enddef

const CONFIG_TEMPLATE = [
  '{',
  '  "languageServers": {',
  '    "example": {',
  '      "command": "language-server",',
  '      "args": ["--stdio"],',
  '      "filetypes": ["filetype"],',
  '      "rootPatterns": ["marker-file"]',
  '    }',
  '  }',
  '}',
]

export def OpenConfig()
  var remote = RemoteWorkspace()
  if !empty(remote)
    OpenRemoteConfig(remote)
    return
  endif
  var active = ActiveConfigPath()
  if active !=# ''
    execute 'edit ' .. fnameescape(active)
    return
  endif

  # Create new
  var root = FindProjectRoot()
  var project_config = root .. '/simplecc.json'
  execute 'edit ' .. fnameescape(project_config)
  if line('$') == 1 && getline(1) ==# ''
    setline(1, CONFIG_TEMPLATE)
    setlocal filetype=json
  endif
enddef

# :SimpleCCConfig for a remote workspace opens <root>/simplecc.json on the
# host: through the projection when there is one, otherwise as a remote://
# buffer.  A file that does not exist yet is created on the host first
# (SimpleRemote's BufReadCmd cannot back a buffer for a missing file), with
# the same starting point the local command writes.
def OpenRemoteConfig(remote: dict<any>)
  var remote_path = RemoteConfigPath(remote)
  var target = LocalPath(remote_path, remote)
  if target !~# '^remote://'
    execute 'edit ' .. fnameescape(target)
    if line('$') == 1 && getline(1) ==# ''
      setline(1, CONFIG_TEMPLATE)
      setlocal filetype=json
    endif
    return
  endif
  if exists('*g:SimpleRemoteExecute') != 1
    execute 'edit ' .. fnameescape(target)
    return
  endif
  var script = printf('[ -e %s ] || printf ''%%s\n'' %s > %s',
    shellescape(remote_path), shellescape(join(CONFIG_TEMPLATE, "\n")),
    shellescape(remote_path))
  RemoteExecute(script, (ok: bool, output: string) => {
    if !ok
      echohl ErrorMsg
      echom '[SimpleCC] could not create ' .. remote_path .. ': ' .. trim(output)
      echohl None
      return
    endif
    execute 'edit ' .. fnameescape(target)
  })
enddef

# ═════════════════════════════════════════════════════════
# Go to Implementation
# ═════════════════════════════════════════════════════════

export def Implementation()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  var id = NextId()
  RememberNavigationContext(id)
  Send({
    type: 'textDocument/implementation',
    id: id,
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
  })
enddef

def OnImplementation(ev: dict<any>)
  var context = TakeNavigationContext(ev)
  var locs = get(ev, 'locations', [])
  if empty(locs)
    echo 'No implementation found'
    return
  endif
  if len(locs) == 1
    JumpToLocation(locs[0], context)
  else
    LocationsToQuickfix(locs, 'Implementation', context)
  endif
enddef

# ═════════════════════════════════════════════════════════
# Go to Type Definition
# ═════════════════════════════════════════════════════════

export def TypeDefinition()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  var id = NextId()
  RememberNavigationContext(id)
  Send({
    type: 'textDocument/typeDefinition',
    id: id,
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
  })
enddef

def OnTypeDefinition(ev: dict<any>)
  var context = TakeNavigationContext(ev)
  var locs = get(ev, 'locations', [])
  if empty(locs)
    echo 'No type definition found'
    return
  endif
  if len(locs) == 1
    JumpToLocation(locs[0], context)
  else
    LocationsToQuickfix(locs, 'TypeDefinition', context)
  endif
enddef

# ═════════════════════════════════════════════════════════
# Document Symbol (Outline)
# ═════════════════════════════════════════════════════════

export def DocumentSymbol()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  SyncDecorationDocument(bufnr())
  var id = NextId()
  RememberPopupRequest('outline', id)
  s_popup_requests.outline.document = DecorationContext(bufnr())
  s_popup_requests.outline.list_state = getloclist(0, {id: 0, changedtick: 0})
  Send({
    type: 'textDocument/documentSymbol',
    id: id,
    uri: BufUri(),
    languageId: BufFt(),
  })
enddef

def OnDocumentSymbol(ev: dict<any>)
  var request = get(s_popup_requests, 'outline', {})
  if !TakePopupRequest('outline', ev) || !LiveDecorationContext(request.document)
      || request.list_state != getloclist(0, {id: 0, changedtick: 0})
    return
  endif
  var symbols = get(ev, 'symbols', [])
  if empty(symbols)
    echo 'No symbols found'
    return
  endif
  var qf_items: list<dict<any>> = []
  FlattenSymbols(symbols, qf_items, 0)
  PublishResultList(qf_items, false, 'SimpleCC document symbols')
enddef

def FlattenSymbols(symbols: list<any>, items: list<dict<any>>, depth: number)
  var indent = repeat('  ', depth)
  for s in symbols
    var kind = get(s, 'kind', '')
    var name = get(s, 'name', '')
    add(items, {
      bufnr: bufnr(),
      lnum: get(s, 'line', 0) + 1,
      col: Utf16LineColumn(getline(get(s, 'line', 0) + 1),
          get(s, 'character', 0)),
      text: printf('%s[%s] %s', indent, kind, name),
      user_data: {character: get(s, 'character', 0)},
    })
    var children = get(s, 'children', [])
    if !empty(children)
      FlattenSymbols(children, items, depth + 1)
    endif
  endfor
enddef

# ═════════════════════════════════════════════════════════
# Workspace Symbol
# ═════════════════════════════════════════════════════════

# Both one-shot and interactive requests use the daemon's same latest-query
# channel. Keep only one owner, including during the debounce interval.
def CancelWsQuery()
  s_ws_id = 0
  s_ws_results = []
  s_ws_selected = 0
  if s_ws_timer > 0
    timer_stop(s_ws_timer)
    s_ws_timer = 0
  endif
enddef

def CloseWsSearch()
  CancelWsQuery()
  s_ws_source = {}
  s_ws_input = ''
  var popup = s_ws_popup
  s_ws_popup = 0
  if popup > 0
    popup_close(popup)
  endif
enddef

def StartWsSearch(query: string)
  CloseWsSearch()
  s_ws_source = {winid: win_getid(), bufnr: bufnr(), ft: BufFt(), tick: b:changedtick,
    remote: get(RemoteWorkspace(), 'id', -1), kind: '', needle: query}
  s_ws_input = query
enddef

def WsSourceCurrent(): bool
  return s_initialized && !empty(s_ws_source)
    && s_ws_source.winid == win_getid() && s_ws_source.bufnr == bufnr()
    && s_ws_source.ft ==# BufFt() && s_ws_source.tick == b:changedtick
    && s_ws_source.remote == get(RemoteWorkspace(), 'id', -1)
    && (s_ws_popup == 0 || s_ws_source.position == getcurpos()[1 : 2])
enddef

def SendWsSymbolQuery(timer: number = 0)
  if timer != s_ws_timer
    return
  endif
  s_ws_timer = 0
  if !WsSourceCurrent()
    CloseWsSearch()
    return
  endif
  s_ws_id = NextId()
  Send({type: 'workspace/symbol', id: s_ws_id,
    languageId: s_ws_source.ft, query: s_ws_source.needle})
enddef

export def WorkspaceSymbol(query: string = '')
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  var q = query ==# '' ? input('Symbol query: ') : query
  if q ==# ''
    return
  endif
  StartWsSearch(q)
  s_ws_source.list_state = getqflist({id: 0, changedtick: 0})
  SendWsSymbolQuery()
enddef

def OnWorkspaceSymbol(ev: dict<any>)
  # A late live response after Escape must never fall through to quickfix.
  if s_ws_id == 0 || get(ev, 'id', 0) != s_ws_id
    return
  endif
  s_ws_id = 0
  if !WsSourceCurrent()
    CloseWsSearch()
    return
  endif
  var symbols = get(ev, 'symbols', [])
  var kind = s_ws_source.kind
  s_ws_results = empty(kind) ? symbols
    : filter(copy(symbols), (_, item) => tolower(item.kind) ==# kind)
  if s_ws_popup > 0
    UpdateWsResults()
    return
  endif
  if s_ws_source.list_state != getqflist({id: 0, changedtick: 0}) || empty(s_ws_results)
    if empty(s_ws_results)
      echo 'No symbols found'
    endif
    CloseWsSearch()
    return
  endif
  ExportWsSymbols(true)
enddef

def ExportWsSymbols(workspace: bool)
  var items: list<dict<any>> = []
  for item in s_ws_results
    var uri = get(item, 'detail', get(item, 'uri', ''))
    var lnum = item.line + 1
    add(items, {filename: UriToPath(uri), lnum: lnum,
      col: UriUtf16Column(uri, lnum, item.character),
      text: printf('[%s] %s', item.kind, item.name),
      user_data: {character: item.character}})
  endfor
  var title = 'SimpleCC workspace symbols: ' .. strtrans(s_ws_input)
  var idx = s_ws_selected + 1
  CloseWsSearch()
  PublishResultList(items, workspace, title, idx)
enddef

# ═════════════════════════════════════════════════════════
# Document Highlight
# ═════════════════════════════════════════════════════════

# Buffer the currently displayed document highlights live in (-1 = none).
var s_dochighlight_bufnr: number = -1
const DOCHL_PROP_TYPES = ['SimpleCCDocHighlightText', 'SimpleCCDocHighlightRead',
    'SimpleCCDocHighlightWrite']

def CurrentHighlight(req: dict<any>): bool
  return req.bufnr == bufnr() && req.winid == win_getid()
    && req.position == getcurpos()[1 : 2] && LiveDecorationContext(req)
enddef

def RequestHighlights(select: string)
  if !s_initialized
    return
  endif
  SyncDecorationDocument(bufnr())
  var id = NextId()
  var context = DecorationContext(bufnr())
  context.winid = win_getid()
  context.position = getcurpos()[1 : 2]
  context.select = select
  s_dochl_requests = {[string(id)]: context}
  Send({
    type: select ==# 'linked' ? 'textDocument/linkedEditingRange' : 'textDocument/documentHighlight',
    id: id,
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
  })
enddef

export def DocumentHighlight()
  RequestHighlights('')
enddef

export def CompleteReferenceKind(lead: string, _line: string, _pos: number): list<string>
  return filter(['all', 'read', 'write'], (_, name) => stridx(name, lead) == 0)
enddef

def RequestSelection(kind: string)
  if !exists('*simplemulti#SelectRanges')
    echo '[SimpleCC] This command requires SimpleMulti with SelectRanges()'
  elseif !s_initialized || BufFt() ==# '' || BufUri() ==# 'file://'
    echo '[SimpleCC] Open a file with a running language server first'
  elseif !&l:modifiable || &l:readonly
    echo '[SimpleCC] This buffer is not editable'
  else
    RequestHighlights(kind)
  endif
enddef

export def LinkedEdit()
  RequestSelection('linked')
enddef

export def SelectReferences(kind: string = '')
  if index(['', 'all', 'read', 'write'], kind) < 0
    echo '[SimpleCC] Expected all, read or write'
    return
  endif
  RequestSelection(kind ==# '' ? 'all' : kind)
enddef

export def OnSelectionsChanged()
  # A manual selection wins even if neither cursor nor changedtick moved.
  filter(s_dochl_requests, (_, req) => req.select ==# '' || req.bufnr != bufnr())
enddef

export def DocumentHighlightClear()
  s_dochl_requests = {}
  if s_dochighlight_bufnr < 0
    return
  endif
  if bufexists(s_dochighlight_bufnr)
    for ptype in DOCHL_PROP_TYPES
      try
        prop_remove({type: ptype, bufnr: s_dochighlight_bufnr, all: true})
      catch
      endtry
    endfor
  endif
  s_dochighlight_bufnr = -1
enddef

# Document highlights can also describe paired keywords or whole blocks.
# Only hand off single-line ranges spelling the token under this cursor.
# Offset round trips reject truncated columns and half-surrogate positions.
def SelectHighlightRanges(raw: any, kind: string)
  if type(raw) != v:t_list || empty(raw)
    echo '[SimpleCC] No document references'
    return
  endif
  var ranges: list<dict<any>> = []
  var anchor = ''
  var seen: dict<bool> = {}
  for h in raw
    if type(h) != v:t_dict || type(get(h, 'line', '')) != v:t_number
        || type(get(h, 'end_line', '')) != v:t_number || h.line != h.end_line
        || type(get(h, 'character', '')) != v:t_number
        || type(get(h, 'end_character', '')) != v:t_number
        || h.line < 0 || h.line >= line('$') || h.character < 0
        || h.end_character <= h.character || type(get(h, 'kind', 'text')) != v:t_string
      echo '[SimpleCC] Expected single-line document references'
      return
    endif
    var lnum = h.line + 1
    var text = getline(lnum)
    var start = Utf16ToByteOffset(text, h.character)
    var stop = Utf16ToByteOffset(text, h.end_character)
    if ByteOffsetToUtf16(text, start) != h.character
        || ByteOffsetToUtf16(text, stop) != h.end_character
      echo '[SimpleCC] Invalid reference position'
      return
    endif
    var token = strpart(text, start, stop - start)
    if lnum == line('.') && col('.') > start && col('.') <= stop
      anchor = token
    endif
    var key = $'{lnum}:{start}:{stop}'
    if !has_key(seen, key) && (kind ==# 'all' || get(h, 'kind', 'text') ==# kind)
      seen[key] = true
      add(ranges, {lnum: lnum, col: start + 1, length: stop - start, text: token})
    endif
  endfor
  if empty(anchor) || empty(ranges) || !empty(filter(copy(ranges), (_, r) => r.text !=# anchor))
    echo '[SimpleCC] No matching set of references for this spelling'
  elseif !simplemulti#SelectRanges(ranges)
    echo '[SimpleCC] Cannot select these ranges. Check overlap, buffer state and the selection limit'
  else
    echo $'[SimpleCC] Selected {len(ranges)} references · :SimpleMultiReplace to edit'
  endif
enddef

def OnDocumentHighlightResult(ev: dict<any>)
  var key = string(get(ev, 'id', 0))
  if !has_key(s_dochl_requests, key)
    return
  endif
  var req = remove(s_dochl_requests, key)
  var bnr = req.bufnr
  if !CurrentHighlight(req)
    return
  endif
  DocumentHighlightClear()
  var linked = req.select ==# 'linked'
  if linked != (ev.type ==# 'linkedEditingRange')
    return
  endif
  var result = get(ev, 'result', v:null)
  var highlights = linked ? (type(result) == v:t_dict ? get(result, 'ranges', []) : [])
    : get(ev, 'highlights', [])
  if req.select !=# ''
    # Only idle Normal/Ex contexts can receive a new selection. Select,
    # blockwise Visual and operator-pending modes can keep the same cursor.
    if index(['n', 'c', 'ce', 'cv'], mode(1)) >= 0 && getcmdtype() ==# ''
        && &l:modifiable && !&l:readonly
      if linked && (type(highlights) != v:t_list || empty(highlights))
        echo '[SimpleCC] No linked editing ranges at cursor'
        return
      endif
      SelectHighlightRanges(highlights, linked ? 'all' : req.select)
    endif
    return
  endif
  if type(highlights) != v:t_list || empty(highlights)
    return
  endif
  for ptype in DOCHL_PROP_TYPES
    try
      prop_type_add(ptype, {bufnr: bnr, highlight: ptype, priority: 90})
    catch
      # Already exists
    endtry
  endfor
  for h in highlights
    var kind = get(h, 'kind', 'text')
    var ptype = 'SimpleCCDocHighlightText'
    if kind ==# 'read'
      ptype = 'SimpleCCDocHighlightRead'
    elseif kind ==# 'write'
      ptype = 'SimpleCCDocHighlightWrite'
    endif
    var sl = get(h, 'line', 0) + 1
    var el = get(h, 'end_line', 0) + 1
    var sc = Utf16LineColumn(get(getbufline(bnr, sl), 0, ''), get(h, 'character', 0))
    var ec = Utf16LineColumn(get(getbufline(bnr, el), 0, ''), get(h, 'end_character', 0))
    try
      if sl == el
        prop_add(sl, sc, {type: ptype, end_col: ec, bufnr: bnr})
      else
        prop_add(sl, sc, {type: ptype, end_lnum: el, end_col: ec, bufnr: bnr})
      endif
      s_dochighlight_bufnr = bnr
    catch
    endtry
  endfor
enddef

# ═════════════════════════════════════════════════════════
# Inlay Hints
# ═════════════════════════════════════════════════════════

var s_inlay_enabled: bool = true
var s_inlay_timer: number = 0
var s_inlay_cache: dict<dict<any>> = {}

# All position-sensitive decoration state uses the same source identity. A
# changed filetype/URI or a replaced daemon is as stale as a changedtick.
def SyncDecorationDocument(bnr: number)
  FlushDidChange(bnr)
  # A direct host action may arrive before TextChanged scheduled its debounce.
  # Bring the daemon to the captured tick even in that event ordering.
  if get(s_doc_changedticks, BufUri(bnr), -1) != getbufvar(bnr, 'changedtick', -2)
    SendDidChange(bnr)
  endif
enddef

def DecorationContext(bnr: number): dict<any>
  return {bufnr: bnr, changedtick: getbufvar(bnr, 'changedtick', -1),
    uri: BufUri(bnr), filetype: getbufvar(bnr, '&filetype'), epoch: s_daemon_generation}
enddef

def LiveDecorationContext(context: dict<any>): bool
  var bnr = get(context, 'bufnr', -1)
  return bnr > 0 && bufloaded(bnr)
    && get(context, 'changedtick', -1) == getbufvar(bnr, 'changedtick', -2)
    && get(context, 'uri', '') ==# BufUri(bnr)
    && get(context, 'filetype', '') ==# getbufvar(bnr, '&filetype')
    && get(context, 'epoch', -1) == s_daemon_generation
enddef

def ClearStaleDecorations(buffer: number)
  var key = string(buffer)
  var inlay = get(s_inlay_cache, key, {})
  var lens = get(s_code_lens_cache, 'context', {})
  if (!empty(inlay) && !LiveDecorationContext(inlay.context))
    || (get(lens, 'bufnr', -1) == buffer && !LiveDecorationContext(lens))
    ClearDecorationCaches(buffer)
  endif
enddef

def ClearInlayCaches(buffer: number = -1)
  filter(s_inlay_requests, (_, req) => buffer >= 0 && req.bufnr != buffer)
  var buffers = buffer >= 0 ? [string(buffer)] : keys(s_inlay_cache)
  for key in buffers
    if has_key(s_inlay_cache, key)
      remove(s_inlay_cache, key)
    endif
    ClearInlayHints(str2nr(key))
  endfor
enddef

def ClearDecorationCaches(buffer: number = -1)
  ClearInlayCaches(buffer)
  filter(s_codelens_requests, (_, req) => buffer >= 0 && req.bufnr != buffer)
  filter(s_codelens_executions, (_, execution) => buffer >= 0 && execution.context.bufnr != buffer)
  if buffer < 0 || get(get(s_code_lens_cache, 'context', {}), 'bufnr', -1) == buffer
    ClearCodeLens()
  endif
enddef

export def InlayHintsToggle()
  # The option is the initial/managed preference; the command must still be
  # able to enable hints when a host supplied a default of zero.
  s_inlay_enabled = !(s_inlay_enabled && !!g:simplecc_inlay_hints)
  g:simplecc_inlay_hints = s_inlay_enabled ? 1 : 0
  if s_inlay_enabled
    echo '[SimpleCC] Inlay hints ON'
    RequestInlayHints()
  else
    echo '[SimpleCC] Inlay hints OFF'
    if s_inlay_timer > 0
      timer_stop(s_inlay_timer)
      s_inlay_timer = 0
    endif
    ClearInlayCaches()
  endif
enddef

def RequestInlayHintsDebounced()
  if s_inlay_timer > 0
    timer_stop(s_inlay_timer)
  endif
  var bnr = bufnr('%')
  s_inlay_timer = timer_start(500, (_) => {
    s_inlay_timer = 0
    if !bufloaded(bnr) || bnr != bufnr('%')
      return
    endif
    RequestInlayHints()
  })
enddef

def RequestInlayHints()
  if !s_initialized || !s_inlay_enabled || !g:simplecc_inlay_hints
    return
  endif
  var ft = BufFt()
  if ft ==# '' || !BufferServable()
    return
  endif
  SyncDecorationDocument(bufnr('%'))
  var id = NextId()
  # textDocument/inlayHint takes a range, and this asked for the whole
  # document every time: in a 20k-line file the server computed — and this
  # process then decoded and turned into text properties — tens of thousands
  # of hints, of which a screenful was ever visible.  Ask for the viewport
  # plus a margin, the shape the semantic-token path already uses, and let
  # scrolling fetch the rest (OnWinScrolled re-requests).
  var margin = ConfNumber('simplecc_inlay_margin', 100)
  var top = max([0, line('w0') - 1 - margin])
  # endLine is exclusive: the daemon turns it into an LSP range ending at
  # {line: endLine, character: 0}, which stops before that line's first
  # character.  It therefore has to be one past the last line wanted, the way
  # the whole-document request used to pass line('$').  Passing the index *of*
  # the last visible line silently dropped every hint on it, including the
  # final line of every file.
  #
  # A window that is not really on screen (`vim -es`, or a buffer loaded but
  # never displayed) can report line('w$') below line('w0'); an inverted range
  # is not something a language server should be asked to make sense of.
  var bot = max([top + 1, min([line('$'), line('w$') + margin])])
  # Record which buffer snapshot this request was issued for so the async
  # reply is never rendered into whatever buffer is current at reply time.
  var bnr = bufnr('%')
  filter(s_inlay_requests, (_, req) => req.bufnr != bnr && LiveDecorationContext(req))
  s_inlay_requests[string(id)] = DecorationContext(bnr)
  Send({
    type: 'textDocument/inlayHint',
    id: id,
    uri: BufUri(),
    languageId: ft,
    startLine: top,
    endLine: bot,
  })
enddef

def ClearInlayHints(bnr: number, notify: bool = true): bool
  # Unloading a terminal also invalidates decorations. It may never have
  # received an inlay hint, so removing an unknown local type raises E971.
  if !bufloaded(bnr) || !has('textprop') || empty(prop_type_get('SimpleCCInlay', {bufnr: bnr}))
    return false
  endif
  var removed = false
  try
    removed = prop_remove({type: 'SimpleCCInlay', bufnr: bnr, all: true}) > 0
  catch
  endtry
  if removed && notify
    DecorationsChanged()
  endif
  return removed
enddef

def OnInlayHints(ev: dict<any>)
  var key = string(get(ev, 'id', 0))
  if !has_key(s_inlay_requests, key)
    return
  endif
  var req = remove(s_inlay_requests, key)
  var bnr = req.bufnr
  if !s_initialized || !s_inlay_enabled || !g:simplecc_inlay_hints
    return
  endif
  if !LiveDecorationContext(req)
    Log('inlay hints: dropped stale reply for buffer ' .. bnr)
    return
  endif
  var hints = get(ev, 'hints', [])
  if type(hints) != v:t_list
    return
  endif
  # Cache only hints that Vim accepted. A malformed first item must not hide
  # valid later hints from RestoreInlayHints, or retry failed properties on
  # every CursorHold. Empty replies retire the old snapshot as well.
  var applied = ApplyInlayHints(hints, bnr)
  s_inlay_cache[string(bnr)] = {context: req, items: applied.items}
  if applied.changed
    DecorationsChanged()
  endif
enddef

def ApplyInlayHints(hints: list<any>, bnr: number): dict<any>
  var changed = ClearInlayHints(bnr, false)
  var applied: list<dict<any>> = []
  try
    if empty(prop_type_get('SimpleCCInlay', {bufnr: bnr}))
      prop_type_add('SimpleCCInlay', {bufnr: bnr, highlight: 'SimpleCCInlayHint'})
    endif
  catch
    return {items: applied, changed: changed}
  endtry
  var info = getbufinfo(bnr)
  var line_count = empty(info) ? 0 : info[0].linecount
  for h in hints
    if type(h) != v:t_dict || type(get(h, 'line', '')) != v:t_number
      || type(get(h, 'character', '')) != v:t_number || type(get(h, 'label', 0)) != v:t_string
      continue
    endif
    if h.line < 0 || h.line >= line_count || h.character < 0 || h.label ==# ''
      continue
    endif
    var pad_l = get(h, 'padding_left', false)
    var pad_r = get(h, 'padding_right', false)
    if index([v:t_bool, v:t_number], type(pad_l)) < 0
      || index([v:t_bool, v:t_number], type(pad_r)) < 0
      continue
    endif
    var lnum = h.line + 1
    var line_text = get(getbufline(bnr, lnum), 0, '')
    # LSP positions use UTF-16 units, while Vim properties use UTF-8 byte
    # columns. Keep the shared conversion's EOL/surrogate-boundary clamping.
    var col = Utf16LineColumn(line_text, h.character)
    var text = (pad_l ? ' ' : '') .. h.label .. (pad_r ? ' ' : '')
    try
      prop_add(lnum, col, {type: 'SimpleCCInlay', text: text, bufnr: bnr})
      add(applied, {line: h.line, character: h.character, label: h.label,
        padding_left: !!pad_l, padding_right: !!pad_r})
      changed = true
    catch
    endtry
  endfor
  return {items: applied, changed: changed}
enddef

def RestoreInlayHints()
  var bnr = bufnr('%')
  var key = string(bnr)
  if !has_key(s_inlay_cache, key) || !s_inlay_enabled || !g:simplecc_inlay_hints
    return
  endif
  var cached = s_inlay_cache[key]
  if !LiveDecorationContext(cached.context)
    ClearInlayCaches(bnr)
    return
  endif
  var hints = cached.items
  if empty(hints)
    return
  endif
  var first = hints[0]
  if type(first) != v:t_dict || type(get(first, 'line', '')) != v:t_number
    return
  endif
  var check_line = first.line + 1
  var existing: list<any> = []
  try
    existing = check_line > 0 ? prop_list(check_line, {bufnr: bnr, types: ['SimpleCCInlay']}) : []
  catch
    return
  endtry
  if empty(existing)
    var applied = ApplyInlayHints(hints, bnr)
    s_inlay_cache[key] = {context: cached.context, items: applied.items}
    if applied.changed
      DecorationsChanged()
    endif
  endif
enddef

# ═════════════════════════════════════════════════════════
# Call Hierarchy
# ═════════════════════════════════════════════════════════

var s_call_hierarchy_items: list<any> = []

export def IncomingCalls()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  s_call_hierarchy_items = []
  Send({
    type: 'textDocument/prepareCallHierarchy',
    id: NextId(),
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
  })
  # Store direction for when prepare result arrives
  b:simplecc_call_direction = 'incoming'
enddef

export def OutgoingCalls()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  s_call_hierarchy_items = []
  Send({
    type: 'textDocument/prepareCallHierarchy',
    id: NextId(),
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
  })
  b:simplecc_call_direction = 'outgoing'
enddef

def OnCallHierarchyPrepare(ev: dict<any>)
  var items = get(ev, 'items', [])
  if empty(items)
    echo 'No call hierarchy item found'
    return
  endif
  s_call_hierarchy_items = items
  var item = items[0]
  var raw = get(item, 'raw', {})
  var direction = get(b:, 'simplecc_call_direction', 'incoming')
  var req_type = direction ==# 'incoming' ? 'callHierarchy/incomingCalls' : 'callHierarchy/outgoingCalls'
  Send({
    type: req_type,
    id: NextId(),
    languageId: BufFt(),
    item: raw,
  })
enddef

# Call and type hierarchies answer with the same shape — {uri, line,
# character, kind, name} — and become the same quickfix list, with the same
# <CR> as every other SimpleCC list: it carries the LSP column in user_data,
# because the byte column beside it is only an estimate while the file cannot
# be read here, and it can wait for a remote:// buffer to be filled.
def HierarchyToQuickfix(items: list<any>)
  var qf_items: list<dict<any>> = []
  for item in items
    var uri = get(item, 'uri', '')
    add(qf_items, {
      filename: UriToPath(uri),
      lnum: get(item, 'line', 0) + 1,
      col: UriUtf16Column(uri, get(item, 'line', 0) + 1,
          get(item, 'character', 0)),
      text: printf('[%s] %s', get(item, 'kind', ''), get(item, 'name', '')),
      user_data: {character: get(item, 'character', 0)},
    })
  endfor
  var source_winid = win_getid()
  setqflist(qf_items)
  copen
  w:simplecc_source_winid = source_winid
  SetupQfMappings()
enddef

def OnIncomingCallsResult(ev: dict<any>)
  var calls = get(ev, 'calls', [])
  if empty(calls)
    echo 'No incoming calls'
    return
  endif
  HierarchyToQuickfix(mapnew(calls, (_, c) => get(c, 'item', {})))
enddef

def OnOutgoingCallsResult(ev: dict<any>)
  var calls = get(ev, 'calls', [])
  if empty(calls)
    echo 'No outgoing calls'
    return
  endif
  HierarchyToQuickfix(mapnew(calls, (_, c) => get(c, 'item', {})))
enddef

# ═════════════════════════════════════════════════════════
# Selection Range (Smart Expand/Shrink)
# ═════════════════════════════════════════════════════════

var s_selection_ranges: list<any> = []
var s_selection_idx: number = 0

export def SelectionExpand()
  if !s_initialized
    return
  endif
  if empty(s_selection_ranges)
    Send({
      type: 'textDocument/selectionRange',
      id: NextId(),
      uri: BufUri(),
      languageId: BufFt(),
      positions: [{line: line('.') - 1, character: CursorUtf16()}],
    })
    return
  endif
  # Expand to next parent
  if s_selection_idx > 0
    s_selection_idx -= 1
  endif
  ApplySelectionRange()
enddef

export def SelectionShrink()
  if empty(s_selection_ranges)
    return
  endif
  if s_selection_idx < len(s_selection_ranges) - 1
    s_selection_idx += 1
  endif
  ApplySelectionRange()
enddef

def OnSelectionRange(ev: dict<any>)
  var ranges = get(ev, 'ranges', [])
  if empty(ranges)
    return
  endif
  # Flatten the nested selection range into a list (outermost first)
  s_selection_ranges = []
  var r = ranges[0]
  while type(r) == v:t_dict
    add(s_selection_ranges, r)
    r = get(r, 'parent', {})
  endwhile
  # Reverse so innermost is first
  reverse(s_selection_ranges)
  s_selection_idx = 0
  ApplySelectionRange()
enddef

def ApplySelectionRange()
  if empty(s_selection_ranges)
    return
  endif
  var r = s_selection_ranges[s_selection_idx]
  var sl = get(r, 'line', 0) + 1
  var sc = Utf16LineColumn(getline(sl), get(r, 'character', 0))
  var el = get(r, 'end_line', 0) + 1
  var end_utf16 = get(r, 'end_character', 0)
  var ends_at_next_line_start = el > sl && end_utf16 == 0
  if ends_at_next_line_start
    el -= 1
  endif
  var effective_end = ends_at_next_line_start
      ? ByteOffsetToUtf16(getline(el), strlen(getline(el))) : end_utf16
  var ec = Utf16EndCursorColumn(getline(el), effective_end)
  normal! v
  cursor(sl, sc)
  normal! o
  cursor(el, ec)
enddef

# ═════════════════════════════════════════════════════════
# Semantic Tokens
# ═════════════════════════════════════════════════════════

# `manual` separates :SimpleCCSemanticTokens from the 1000ms debounce: only a
# request the user asked for may write to the message line, or a background
# refresh over an empty buffer produces an unprompted hit-enter prompt.
export def SemanticTokens(manual: bool = true)
  if !s_initialized
    if manual
      echom '[SimpleCC] not initialized'
    endif
    return
  endif
  var uri = BufUri()
  var id = NextId()
  # Record the buffer snapshot (and clearing range) this request was issued
  # for; the reply validates against it instead of the then-current buffer.
  var req = {bufnr: bufnr('%'), changedtick: b:changedtick,
    range_mode: false, top: 0, bot: 0, manual: manual}
  if line('$') > g:simplecc_semtok_range_threshold
    # Large file: use range request for visible area + buffer
    var top = max([0, line('w0') - 1 - 100])
    var bot = min([line('$') - 1, line('w$') - 1 + 100])
    req.range_mode = true
    req.top = top + 1
    req.bot = bot + 1
    s_semtok_requests = {[string(id)]: req}
    Send({
      type: 'textDocument/semanticTokens/range',
      id: id,
      uri: uri,
      languageId: BufFt(),
      startLine: top,
      startCharacter: 0,
      endLine: bot,
      endCharacter: 0,
    })
  elseif has_key(s_semtok_has_full, uri) && s_semtok_has_full[uri]
    # Subsequent request: use delta
    s_semtok_requests = {[string(id)]: req}
    Send({
      type: 'textDocument/semanticTokens/delta',
      id: id,
      uri: uri,
      languageId: BufFt(),
    })
  else
    # First request: full
    s_semtok_requests = {[string(id)]: req}
    Send({
      type: 'textDocument/semanticTokens',
      id: id,
      uri: uri,
      languageId: BufFt(),
    })
  endif
enddef

def EnsureModifierHighlight(base_hl: string, mod_suffix: string): string
  var combined = base_hl .. mod_suffix
  if has_key(s_semtok_modifier_cache, combined)
    return combined
  endif
  # Get base highlight attributes
  var base_info = hlget(base_hl, true)
  var mod_hl = 'SimpleCCSemantic' .. mod_suffix
  var mod_info = hlget(mod_hl, true)
  if !empty(base_info) && !empty(mod_info)
    var base = base_info[0]
    var mattr = mod_info[0]
    # Merge: use base colors + modifier gui/cterm attributes
    var gui_attr = get(mattr, 'gui', {})
    var cterm_attr = get(mattr, 'cterm', {})
    var def: dict<any> = {}
    # Inherit link target's colors via base highlight
    var base_gui = get(base, 'gui', {})
    var base_cterm = get(base, 'cterm', {})
    if has_key(base, 'guifg')
      def.guifg = base.guifg
    endif
    if has_key(base, 'ctermfg')
      def.ctermfg = base.ctermfg
    endif
    # Apply modifier style attributes
    def.gui = gui_attr
    def.cterm = cterm_attr
    hlset([extend({name: combined}, def)])
  else
    # Fallback: just link to the modifier-only group
    execute 'highlight default link ' .. combined .. ' ' .. mod_hl
  endif
  s_semtok_modifier_cache[combined] = true
  return combined
enddef

def ResolveSemanticHighlight(ttype: string, mods: list<any>): list<any>
  # Capitalize first letter for highlight group name
  if empty(ttype)
    return ['SimpleCCSemanticVariable', 'SimpleCCSemanticVariable']
  endif
  var hl_suffix = toupper(ttype[0]) .. ttype[1 :]
  var base_hl = 'SimpleCCSemantic' .. hl_suffix
  var ptype = base_hl
  var hl_group = base_hl

  if !empty(mods)
    # Check modifiers in priority order
    var mod_priority = ['deprecated', 'readonly', 'static', 'defaultLibrary', 'declaration']
    for mod in mod_priority
      if index(mods, mod) >= 0
        var mod_suffix = toupper(mod[0]) .. mod[1 :]
        hl_group = EnsureModifierHighlight(base_hl, mod_suffix)
        ptype = base_hl .. mod_suffix
        break
      endif
    endfor
  endif

  return [ptype, hl_group]
enddef

def OnSemanticTokens(ev: dict<any>)
  var key = string(get(ev, 'id', 0))
  if !has_key(s_semtok_requests, key)
    return
  endif
  var req = remove(s_semtok_requests, key)
  var bnr = req.bufnr
  # Token positions are tied to the requested snapshot: drop the reply when
  # the buffer was wiped or edited during the round-trip (the change path
  # already schedules a fresh request).
  if !bufexists(bnr) || getbufvar(bnr, 'changedtick', -1) != req.changedtick
    Log('semantic tokens: dropped stale reply for buffer ' .. bnr)
    return
  endif
  # An empty reply is a real answer -- select-all-and-delete produces one --
  # so it must still run the prop_remove pass below.  Returning here left text
  # properties describing code that no longer exists.
  var tokens = get(ev, 'tokens', [])
  if empty(tokens) && get(req, 'manual', true)
    echo 'No semantic tokens'
  endif
  var uri = BufUri(bnr)
  var prio = g:simplecc_semtok_priority
  var range_mode: bool = req.range_mode

  # Every prop type this plugin may have placed: the 20 base token types plus
  # any modifier-combined types created so far.  Registering them here also
  # means the per-token loop below never has to.
  var all_ptypes = mapnew(['Namespace', 'Type', 'Class', 'Enum', 'Interface',
    'Struct', 'TypeParameter', 'Parameter', 'Variable', 'Property',
    'EnumMember', 'Function', 'Method', 'Macro', 'Keyword', 'Comment',
    'String', 'Number', 'Operator', 'Decorator'],
    (_, tt) => 'SimpleCCSemantic' .. tt) + keys(s_semtok_modifier_cache)
  var registered: dict<bool> = {}
  for ptype in all_ptypes
    try
      prop_type_add(ptype, {bufnr: bnr, highlight: ptype, priority: prio})
    catch
    endtry
    registered[ptype] = true
    # One ranged prop_remove per type instead of one call per line per type.
    try
      if range_mode
        prop_remove({type: ptype, bufnr: bnr, all: true}, req.top, req.bot)
      else
        prop_remove({type: ptype, bufnr: bnr, all: true})
      endif
    catch
    endtry
  endfor
  if !range_mode
    # Mark that full tokens have been received for delta support
    s_semtok_has_full[uri] = true
  endif

  # Positions are collected per property type and added with one
  # prop_add_list() call each instead of one prop_add() per token.  A 5k-line
  # Rust file answers with tens of thousands of tokens, and that many separate
  # calls — each inside its own try/catch — is where the pause after every
  # edit came from.  (Inlay hints cannot do this: prop_add_list() ignores the
  # "text" field, so batching them would silently drop every label.)
  var batches: dict<list<list<number>>> = {}
  for t in tokens
    var lnum = get(t, 'line', 0) + 1
    var line_text = get(getbufline(bnr, lnum), 0, '')
    var start_utf16 = get(t, 'start', 0)
    var end_utf16 = start_utf16 + get(t, 'length', 0)
    var start_byte = Utf16ToByteOffset(line_text, start_utf16)
    var end_byte = Utf16ToByteOffset(line_text, end_utf16)
    var col = start_byte + 1
    var length = max([0, end_byte - start_byte])
    var ttype = get(t, 'token_type', '')
    var mods: list<any> = get(t, 'modifiers', [])
    var resolved = ResolveSemanticHighlight(ttype, mods)
    var ptype: string = resolved[0]
    var hl_group: string = resolved[1]
    if lnum > 0 && col > 0 && length > 0
      # Only modifier-combined types created by this reply still need to be
      # registered; everything else was handled by the setup loop above.
      if !has_key(registered, ptype)
        try
          prop_type_add(ptype, {bufnr: bnr, highlight: hl_group, priority: prio})
        catch
        endtry
        registered[ptype] = true
      endif
      if !has_key(batches, ptype)
        batches[ptype] = []
      endif
      # [lnum, col, end_lnum, end_col]; a token never spans lines, and end_col
      # is the column just after the text.
      add(batches[ptype], [lnum, col, lnum, col + length])
    endif
  endfor
  for [ptype, positions] in items(batches)
    try
      prop_add_list({type: ptype, bufnr: bnr}, positions)
    catch
      # prop_add_list() is all-or-nothing, so one position the buffer no longer
      # accepts would cost every token of that type; fall back per position.
      for pos in positions
        try
          prop_add(pos[0], pos[1], {type: ptype, length: pos[3] - pos[1], bufnr: bnr})
        catch
        endtry
      endfor
    endtry
  endfor
  Log(printf('applied %d semantic tokens', len(tokens)))
enddef

# ═════════════════════════════════════════════════════════
# Code Lens
# ═════════════════════════════════════════════════════════

def ClearCodeLens()
  var bnr = get(get(s_code_lens_cache, 'context', {}), 'bufnr', -1)
  s_code_lens_cache = {}
  if bnr > 0 && bufloaded(bnr)
    try
      if prop_remove({type: 'SimpleCCCodeLens', bufnr: bnr, all: true}) > 0
        DecorationsChanged()
      endif
    catch
    endtry
  endif
enddef

export def CodeLens()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  if !BufferServable() || BufFt() ==# ''
    return
  endif
  SyncDecorationDocument(bufnr('%'))
  var id = NextId()
  # The daemon caches indices per server. Beginning another request must
  # immediately retire the previous executable snapshot, including its popup.
  ClearCodeLens()
  s_codelens_executions = {}
  var context = DecorationContext(bufnr('%'))
  context.request = id
  s_codelens_requests = {[string(id)]: context}
  Send({type: 'textDocument/codeLens', id: id,
    uri: context.uri, languageId: context.filetype})
enddef

def OnCodeLens(ev: dict<any>)
  var key = string(get(ev, 'id', 0))
  if !has_key(s_codelens_requests, key)
    return
  endif
  var req = remove(s_codelens_requests, key)
  var bnr = req.bufnr
  if !s_initialized || !LiveDecorationContext(req)
    Log('code lens: dropped stale reply for buffer ' .. bnr)
    return
  endif
  var lenses = get(ev, 'lenses', [])
  if type(lenses) != v:t_list
    return
  endif
  # A legacy daemon can still display lenses. Execution requires the echoed
  # generation and URI; old daemons ignore extra execute fields and cannot
  # safely enforce their identity, so never send them an execution request.
  var generation = get(ev, 'generation', 0)
  var executable = type(generation) == v:t_number && generation == req.request
    && get(ev, 'uri', '') ==# req.uri
  ClearCodeLens()
  var valid = filter(copy(lenses), (_, lens) => type(lens) == v:t_dict
    && type(get(lens, 'line', '')) == v:t_number
    && type(get(lens, 'index', '')) == v:t_number && lens.index >= 0)
  s_code_lens_cache = {context: req, items: deepcopy(valid),
    generation: executable ? generation : 0}
  if empty(valid)
    echo 'No code lenses'
    return
  endif
  try
    prop_type_add('SimpleCCCodeLens', {bufnr: bnr, highlight: 'Comment'})
  catch
  endtry
  var info = getbufinfo(bnr)
  var line_count = empty(info) ? 0 : info[0].linecount
  var changed = false
  for lens in valid
    var lnum = lens.line + 1
    var title = get(lens, 'command_title', '')
    if type(title) == v:t_string && !empty(title) && lnum > 0 && lnum <= line_count
      try
        prop_add(lnum, 0, {type: 'SimpleCCCodeLens', text: '  ' .. title,
          text_align: 'after', text_wrap: 'truncate', bufnr: bnr})
        changed = true
      catch
      endtry
    endif
  endfor
  if changed
    DecorationsChanged()
  endif
  echo printf('[SimpleCC] %d code lenses', len(valid))
enddef

# ═════════════════════════════════════════════════════════
# Folding Range
# ═════════════════════════════════════════════════════════

export def FoldingRange()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  Send({
    type: 'textDocument/foldingRange',
    id: NextId(),
    uri: BufUri(),
    languageId: BufFt(),
  })
enddef

def OnFoldingRange(ev: dict<any>)
  var ranges = get(ev, 'ranges', [])
  if empty(ranges)
    echo 'No folding ranges'
    return
  endif
  setlocal foldmethod=manual
  normal! zE
  for r in ranges
    var sl = get(r, 'start_line', 0) + 1
    var el = get(r, 'end_line', 0) + 1
    if el > sl
      try
        execute printf('%d,%dfold', sl, el)
      catch
      endtry
    endif
  endfor
  echo printf('[SimpleCC] Created %d folds', len(ranges))
enddef

# ═════════════════════════════════════════════════════════
# Progress
# ═════════════════════════════════════════════════════════

def UpdateProgressStatus()
  if empty(s_progress_tokens)
    return
  endif
  var frame = s_spinner_frames[s_spinner_idx % len(s_spinner_frames)]
  s_spinner_idx += 1
  var parts: list<string> = []
  for [key, info] in items(s_progress_tokens)
    var text = get(info, 'title', '')
    var msg = get(info, 'message', '')
    var pct_raw = get(info, 'percentage', -1)
    var pct = type(pct_raw) == v:t_number ? pct_raw : -1
    if msg !=# ''
      text = msg
    endif
    if pct >= 0
      text ..= ' ' .. pct .. '%'
    endif
    add(parts, get(info, 'server', '') .. ': ' .. text)
  endfor
  g:simplecc_status = frame .. ' ' .. join(parts, ' | ')
  redrawstatus
enddef

def OnProgress(ev: dict<any>)
  var kind = get(ev, 'kind', '')
  var title = get(ev, 'title', '')
  var msg = get(ev, 'message', '')
  var pct_raw = get(ev, 'percentage', -1)
  var pct = type(pct_raw) == v:t_number ? pct_raw : -1
  var server = get(ev, 'server', '')
  var token = get(ev, 'token', '')

  if kind ==# 'begin'
    s_progress_tokens[token] = {server: server, title: title, message: msg, percentage: pct}
    if s_spinner_timer == 0
      s_spinner_idx = 0
      s_spinner_timer = timer_start(100, (_) => {
        UpdateProgressStatus()
      }, {repeat: -1})
    endif
  elseif kind ==# 'report'
    if has_key(s_progress_tokens, token)
      if msg !=# ''
        s_progress_tokens[token].message = msg
      endif
      if pct >= 0
        s_progress_tokens[token].percentage = pct
      endif
    endif
  elseif kind ==# 'end'
    if has_key(s_progress_tokens, token)
      remove(s_progress_tokens, token)
    endif
    if empty(s_progress_tokens)
      if s_spinner_timer > 0
        timer_stop(s_spinner_timer)
        s_spinner_timer = 0
      endif
      g:simplecc_status = server
      redrawstatus
    endif
    if msg !=# ''
      echo printf('[SimpleCC] %s', msg)
    endif
  endif
enddef

# ═════════════════════════════════════════════════════════
# Virtual Text Diagnostics
# ═════════════════════════════════════════════════════════

def DisplayVirtualDiag(bufnr: number, items: list<dict<any>>)
  var prop_types = [
    ['SimpleCCVirtualDiagErrorProp', 'SimpleCCVirtualDiagError'],
    ['SimpleCCVirtualDiagWarnProp', 'SimpleCCVirtualDiagWarn'],
  ]
  var changed = false
  for [ptype, highlight] in prop_types
    try
      prop_type_add(ptype, {bufnr: bufnr, highlight: highlight})
    catch
    endtry
    try
      changed = prop_remove({type: ptype, bufnr: bufnr, all: true}) > 0 || changed
    catch
    endtry
  endfor
  var max_per_line = max([0, get(g:, 'simplecc_diag_max_per_line', 3)])
  if !g:simplecc_virtual_diag || max_per_line == 0
    if changed
      DecorationsChanged()
    endif
    return
  endif
  # Group diagnostics by line, sorted by severity
  var line_diags: dict<list<dict<any>>> = {}
  for item in items
    var lnum = get(item, 'line', 0) + 1
    var key = string(lnum)
    if !has_key(line_diags, key)
      line_diags[key] = []
    endif
    add(line_diags[key], item)
  endfor
  var info = getbufinfo(bufnr)
  var line_count = empty(info) ? 0 : info[0].linecount
  for [key, diags] in items(line_diags)
    var lnum = str2nr(key)
    # Sort by severity (error first)
    sort(diags, (a, b) => get(a, 'severity', 3) - get(b, 'severity', 3))
    var shown = diags[: max_per_line - 1]
    var msgs: list<string> = []
    for d in shown
      var msg = substitute(DiagnosticText(d), "\n", ' ', 'g')
      if strchars(msg) > 60
        msg = strcharpart(msg, 0, 57) .. '...'
      endif
      add(msgs, msg)
    endfor
    if len(diags) > max_per_line
      add(msgs, printf('+%d more', len(diags) - max_per_line))
    endif
    var best_sev = get(shown[0], 'severity', 3)
    var ptype = best_sev <= 1
        ? 'SimpleCCVirtualDiagErrorProp' : 'SimpleCCVirtualDiagWarnProp'
    if lnum > 0 && lnum <= line_count
      try
        prop_add(lnum, 0, {type: ptype, text: '  ' .. join(msgs, ' | '),
            text_align: 'after', text_wrap: 'truncate', bufnr: bufnr})
        changed = true
      catch
      endtry
    endif
  endfor
  if changed
    DecorationsChanged()
  endif
enddef

# ═════════════════════════════════════════════════════════
# CursorHold handler (inlay hints refresh)
# ═════════════════════════════════════════════════════════

export def OnCursorHold()
  if !s_initialized
    return
  endif
  # Restore inlay hints if they were lost (e.g. from async redraws)
  RestoreInlayHints()
  # Clear stale selection ranges
  s_selection_ranges = []
  # Show diagnostic float if enabled
  if g:simplecc_diag_float
    ShowDiagFloat(false)
  endif
enddef

def CompareDiagnosticDetail(a: dict<any>, b: dict<any>): number
  var severity = get(a, 'severity', 3) - get(b, 'severity', 3)
  if severity != 0
    return severity
  endif
  var position = CompareDiagnosticPosition(a, b)
  if position != 0
    return position
  endif
  # Vim's sort() is not stable. Use the displayed metadata as deterministic
  # tie-breakers so same-position diagnostics never flicker across refreshes.
  var asource = DiagnosticSource(a)
  var bsource = DiagnosticSource(b)
  if asource !=# bsource
    return asource <# bsource ? -1 : 1
  endif
  var acode = DiagnosticCode(a)
  var bcode = DiagnosticCode(b)
  if acode !=# bcode
    return acode <# bcode ? -1 : 1
  endif
  var atext = DiagnosticText(a)
  var btext = DiagnosticText(b)
  return atext <# btext ? -1 : atext ==# btext ? 0 : 1
enddef

def ShowDiagFloat(notify_empty: bool)
  var closed = s_diag_popup > 0
  if closed
    popup_close(s_diag_popup)
    s_diag_popup = 0
  endif
  var items = VisibleDiagnostics(BufDiagKey())
  var cur_line = line('.') - 1
  var line_items = filter(copy(items), (_, v) => get(v, 'line', -1) == cur_line)
  if empty(line_items)
    if closed
      NativePopupsChanged()
    endif
    if notify_empty
      echo 'No visible diagnostics on current line'
    endif
    return
  endif
  sort(line_items, CompareDiagnosticDetail)
  var lines: list<string> = []
  for item in line_items
    extend(lines, split(DiagMessage(item), "\n", true))
  endfor
  if !has('popupwin')
    echo join(lines, ' | ')
    return
  endif
  s_diag_popup = CreateTextPopup(lines, {
    border: [1, 1, 1, 1],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    padding: [0, 1, 0, 1],
    moved: 'any',
    maxwidth: 80,
    highlight: 'Normal',
    borderhighlight: ['SimpleCCFloatBorder'],
  }, 'diagnostic')
  NativeTextPopup(s_diag_popup)
enddef

# Show diagnostics on demand even when g:simplecc_diag_float is disabled.
# This shares the exact visibility boundary used by signs, virtual text and
# [d/]d, so hidden info/hints do not unexpectedly reappear in the inspector.
export def Diag()
  ShowDiagFloat(true)
enddef

# ═════════════════════════════════════════════════════════
# Server install
# ═════════════════════════════════════════════════════════

export def InstallServer(name: string = '')
  if !IsRunning()
    if !EnsureBackend()
      return
    endif
  endif

  var server = name
  if server ==# ''
    var servers = ['rust-analyzer', 'clangd', 'pyright', 'typescript-language-server',
        'lua-language-server', 'gopls', 'julia-lsp']
    popup_menu(servers, {
      title: ' Install Language Server ',
      border: [1, 1, 1, 1],
      borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
      padding: [0, 1, 0, 1],
      callback: (_, idx) => {
        if idx > 0
          DoInstall(servers[idx - 1])
        endif
      },
    })
    return
  endif

  DoInstall(server)
enddef

def DoInstall(server: string)
  echom printf('[SimpleCC] Installing %s...', server)
  Send({
    type: 'server/install',
    id: NextId(),
    server: server,
  })
enddef

export def ListServers()
  if !IsRunning()
    echom '[SimpleCC] not running'
    return
  endif
  Send({
    type: 'server/listInstallable',
    id: NextId(),
  })
enddef

def OnInstallProgress(ev: dict<any>)
  var server = get(ev, 'server', '')
  var stage = get(ev, 'stage', '')
  var pct = get(ev, 'percent', 0)
  echo printf('[SimpleCC] %s: %s %d%%', server, stage, pct)
  redrawstatus
enddef

def OnInstallResult(ev: dict<any>)
  var server = get(ev, 'server', '')
  var status = get(ev, 'status', '')
  if status ==# 'ok'
    var path = get(ev, 'path', '')
    if has_key(s_declined_installs, server)
      remove(s_declined_installs, server)
    endif
    echohl ModeMsg
    echom printf('[SimpleCC] %s installed successfully: %s', server, path)
    echohl None
    # Re-trigger buffer open to start the server
    var ft = &filetype
    if ft !=# '' && bufname('%') !=# ''
      SendDidOpen(bufnr('%'))
    endif
  else
    echohl ErrorMsg
    echom printf('[SimpleCC] %s install failed: %s', server, get(ev, 'message', ''))
    echohl None
  endif
enddef

def OnInstallableServers(ev: dict<any>)
  var servers = get(ev, 'servers', [])
  if empty(servers)
    echo '[SimpleCC] No installable servers'
    return
  endif
  var lines = ['Language Servers:', '']
  for s in servers
    var name = get(s, 'name', '')
    var installed = get(s, 'installed', false)
    var path = get(s, 'path', '')
    if installed
      add(lines, printf('  ✓ %s  (%s)', name, path))
    else
      add(lines, printf('  ✗ %s  (not installed)', name))
    endif
  endfor

  new
  setlocal buftype=nofile bufhidden=wipe noswapfile
  setline(1, lines)
  setlocal nomodifiable
enddef

# ═════════════════════════════════════════════════════════
# Code Lens Execution (F7)
# ═════════════════════════════════════════════════════════

export def CodeLensRun()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  var cached = deepcopy(s_code_lens_cache)
  if empty(cached) || empty(cached.items)
    echo '[SimpleCC] No code lenses cached. Run :SimpleCCCodeLens first.'
    return
  endif
  if !LiveDecorationContext(cached.context) || cached.context.bufnr != bufnr('%')
    echo '[SimpleCC] Code lenses are stale for this buffer. Run :SimpleCCCodeLens again.'
    return
  endif
  if cached.generation <= 0
    echo '[SimpleCC] Rebuild the SimpleCC daemon and run :SimpleCCRestart before executing code lenses.'
    return
  endif
  var cur_line = line('.') - 1
  var nearby = filter(copy(cached.items), (_, lens) => abs(lens.line - cur_line) <= 1)
  if empty(nearby)
    nearby = cached.items
  endif
  if len(nearby) == 1
    DoCodeLensExecute(nearby[0], cached)
  else
    var titles = mapnew(nearby, (_, lens) =>
      type(get(lens, 'command_title', 0)) == v:t_string && !empty(lens.command_title)
        ? lens.command_title : '(resolve code lens)')
    popup_menu(titles, {
      title: ' Run Code Lens ',
      border: [1, 1, 1, 1],
      borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
      padding: [0, 1, 0, 1],
      callback: (_, idx) => {
        if idx > 0 && idx <= len(nearby)
          DoCodeLensExecute(nearby[idx - 1], cached)
        endif
      },
    })
  endif
enddef

def DoCodeLensExecute(lens: dict<any>, cached: dict<any>)
  # A popup callback may run after an edit, a new request, a buffer switch or
  # a restart. Recheck both the source and the current executable generation.
  if !s_initialized || !LiveDecorationContext(cached.context)
    || cached.context.bufnr != bufnr('%') || cached.generation <= 0
    || get(s_code_lens_cache, 'generation', 0) != cached.generation
    || get(s_code_lens_cache, 'context', {}) !=# cached.context
    echo '[SimpleCC] Code lenses changed; run :SimpleCCCodeLens again.'
    return
  endif
  if len(s_codelens_executions) >= MAX_CODE_LENS_EXECUTIONS
    echo '[SimpleCC] Too many CodeLens commands are pending; wait for a result or refresh code lenses.'
    return
  endif
  var id = NextId()
  s_codelens_executions[string(id)] = {context: deepcopy(cached.context),
    generation: cached.generation}
  Send({type: 'codeLens/execute', id: id,
    languageId: cached.context.filetype, uri: cached.context.uri,
    generation: cached.generation, index: lens.index})
enddef

def OnCodeLensExecute(ev: dict<any>)
  var key = string(get(ev, 'id', 0))
  if !has_key(s_codelens_executions, key)
    return
  endif
  var execution = remove(s_codelens_executions, key)
  if !s_initialized || !LiveDecorationContext(execution.context)
    || get(ev, 'generation', 0) != execution.generation
    || get(ev, 'uri', '') !=# execution.context.uri
    Log('code lens: discarded stale execution response')
    return
  endif
  # A command's returned workspace edit has its own event. It cannot fall
  # through the generic applyEdit path after its pending context was retired.
  if has_key(ev, 'edit')
    OnApplyEdit(ev)
  endif
  Log('code lens executed')
enddef

# ═════════════════════════════════════════════════════════
# Pull Diagnostics (F12)
# ═════════════════════════════════════════════════════════

export def PullDiagnostics()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  var uri = BufUri()
  if uri ==# 'file://'
    return
  endif
  Send({
    type: 'textDocument/pullDiagnostics',
    id: NextId(),
    uri: uri,
    languageId: BufFt(),
  })
enddef

# ═════════════════════════════════════════════════════════
# Type Hierarchy (F13)
# ═════════════════════════════════════════════════════════

var s_type_hierarchy_items: list<any> = []

export def Supertypes()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  s_type_hierarchy_items = []
  Send({
    type: 'textDocument/prepareTypeHierarchy',
    id: NextId(),
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
  })
  b:simplecc_type_direction = 'supertypes'
enddef

export def Subtypes()
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  s_type_hierarchy_items = []
  Send({
    type: 'textDocument/prepareTypeHierarchy',
    id: NextId(),
    uri: BufUri(),
    languageId: BufFt(),
    line: line('.') - 1,
    character: CursorUtf16(),
  })
  b:simplecc_type_direction = 'subtypes'
enddef

def OnTypeHierarchyPrepare(ev: dict<any>)
  var items = get(ev, 'items', [])
  if empty(items)
    echo 'No type hierarchy item found'
    return
  endif
  s_type_hierarchy_items = items
  var item = items[0]
  var raw = get(item, 'raw', {})
  var direction = get(b:, 'simplecc_type_direction', 'supertypes')
  var req_type = 'typeHierarchy/' .. direction
  Send({
    type: req_type,
    id: NextId(),
    languageId: BufFt(),
    item: raw,
  })
enddef

def OnSupertypesResult(ev: dict<any>)
  var items = get(ev, 'items', [])
  if empty(items)
    echo 'No supertypes'
    return
  endif
  HierarchyToQuickfix(items)
enddef

def OnSubtypesResult(ev: dict<any>)
  var items = get(ev, 'items', [])
  if empty(items)
    echo 'No subtypes'
    return
  endif
  HierarchyToQuickfix(items)
enddef

# ═════════════════════════════════════════════════════════
# Workspace Symbol Live Search (F6)
# ═════════════════════════════════════════════════════════

export def WorkspaceSymbolLive(query: string = '')
  if !s_initialized
    echom '[SimpleCC] not initialized'
    return
  endif
  StartWsSearch(query)
  s_ws_source.position = getcurpos()[1 : 2]
  var width = max([1, &columns - 6])
  s_ws_popup = popup_create(['Type to search workspace symbols...'], {
    title: ' Workspace symbols   :kind name ',
    border: [1, 1, 1, 1],
    borderchars: ['─', '│', '─', '│', '╭', '╮', '╯', '╰'],
    padding: [0, 1, 0, 1],
    pos: 'center',
    minwidth: min([60, width]), maxwidth: min([90, width]),
    minheight: 1, maxheight: WsPageSize() + 2,
    wrap: false, mapping: false,
    filter: WsSymbolFilter,
    callback: (id, _) => {
      if id == s_ws_popup
        s_ws_popup = 0
        CloseWsSearch()
      endif
    },
  })
  prop_type_add('SimpleCCWsSelected', {bufnr: winbufnr(s_ws_popup), highlight: 'SimpleCCPmenuSel'})
  if s_ws_input !=# ''
    RefreshWsSymbols()
  endif
enddef

# Match the daemon's LSP symbol_kind_label values. Keep ordinary queries,
# including names with :: and unknown colon prefixes, intact for the server.
const WS_KINDS = split('file module namespace package class method property field constructor '
  .. 'enum interface function variable constant string number boolean array object key null '
  .. 'enummember struct event operator typeparam')

def RefreshWsSymbols(debounce: bool = false)
  # Invalidate immediately: Enter during debounce must not accept an old row.
  CancelWsQuery()
  var prefix = matchstr(s_ws_input, '^:\a\+\ze\%(\s\|$\)')
  var kind = tolower(strpart(prefix, 1))
  s_ws_source.kind = index(WS_KINDS, kind) >= 0 ? kind : ''
  s_ws_source.needle = empty(s_ws_source.kind) ? s_ws_input
    : trim(strpart(s_ws_input, strlen(prefix)), " \t", 1)
  if s_ws_source.needle ==# ''
    # Never ask a language server for an entire workspace to fill a bare filter.
    popup_settext(s_ws_popup, ['> ' .. s_ws_input, '  Type a symbol name to search...'])
    return
  endif
  popup_settext(s_ws_popup, ['> ' .. s_ws_input, '  Searching...'])
  if debounce
    s_ws_timer = timer_start(200, SendWsSymbolQuery)
  else
    SendWsSymbolQuery()
  endif
enddef

def WsPageSize(): number
  return max([1, min([20, &lines - 7])])
enddef

def WsSymbolFilter(id: number, key: string): bool
  if id != s_ws_popup
    return false
  endif
  if key ==# "\<Esc>" || key ==# "\<C-c>" || !WsSourceCurrent()
    CloseWsSearch()
    return true
  endif
  if key ==# "\<C-r>"
    RefreshWsSymbols()
    return true
  endif
  var step = 0
  if key ==# "\<C-n>" || key ==# "\<Down>"
    step = 1
  elseif key ==# "\<C-p>" || key ==# "\<Up>"
    step = -1
  elseif key ==# "\<PageDown>"
    step = WsPageSize()
  elseif key ==# "\<PageUp>"
    step = -WsPageSize()
  endif
  if step != 0
    if !empty(s_ws_results)
      s_ws_selected = max([0, min([s_ws_selected + step, len(s_ws_results) - 1])])
      UpdateWsResults()
    endif
    return true
  endif
  if key ==# "\<CR>" || key ==# "\<C-q>" || key ==# "\<C-l>"
    if empty(s_ws_results)
      return true
    endif
    if key !=# "\<CR>"
      ExportWsSymbols(key ==# "\<C-q>")
      return true
    endif
    var item = s_ws_results[s_ws_selected]
    var uri = get(item, 'detail', get(item, 'uri', ''))
    var path = UriToPath(uri)
    if path !=# '' && (filereadable(path) || path =~# '^remote://' || bufloaded(path))
      CloseWsSearch()
      JumpToLocation({uri: uri, line: item.line, character: item.character})
    endif
    return true
  endif
  if key ==# "\<BS>" || key ==# "\<C-h>"
    s_ws_input = strcharpart(s_ws_input, 0, max([0, strchars(s_ws_input, true) - 1]), true)
  elseif key ==# "\<C-u>"
    s_ws_input = ''
  elseif strchars(key) == 1 && key =~# '[[:print:]]'
    s_ws_input ..= key
  else
    return false
  endif
  RefreshWsSymbols(true)
  return true
enddef

def UpdateWsResults()
  var page = WsPageSize()
  var first = s_ws_selected / page * page
  var total = len(s_ws_results)
  var lines = ['> ' .. s_ws_input,
    total == 0 ? '  No results. Ctrl-R to retry.' : printf('  %d/%d   Enter jump   Ctrl-Q quickfix   Ctrl-L locations',
      s_ws_selected + 1, total)]
  var idx = first
  for item in s_ws_results[first : first + page - 1]
    var path = UriToPath(get(item, 'detail', get(item, 'uri', '')))
    var marker = idx == s_ws_selected ? '▸ ' : '  '
    var label = path =~# '^remote://' ? path : fnamemodify(path, ':~:.')
    add(lines, printf('%s[%s] %s  %s:%d', marker, item.kind, strtrans(item.name),
      strtrans(label), item.line + 1))
    idx += 1
  endfor
  popup_settext(s_ws_popup, lines)
  if total > 0
    var selected = 3 + s_ws_selected - first
    prop_add(selected, 1, {type: 'SimpleCCWsSelected', bufnr: winbufnr(s_ws_popup),
      length: strlen(lines[selected - 1])})
  endif
enddef

# ═════════════════════════════════════════════════════════
# Snippet Support (F9)
# ═════════════════════════════════════════════════════════

def CompletionData(ud: dict<any>): dict<any>
  var data = copy(ud)
  var generation = get(ud, 'generation', 0)
  var item_index = get(ud, 'index', -1)
  if generation <= 0 || item_index < 0
    return data
  endif

  var key = printf('%d:%d', generation, item_index)
  if !has_key(s_comp_resolved_items, key)
    return data
  endif

  var resolved = s_comp_resolved_items[key]
  var is_snippet = get(resolved, 'is_snippet', get(data, 'is_snippet', false))
  data.is_snippet = is_snippet
  data.snippet_text = is_snippet
        ? get(resolved, 'insert_text', get(data, 'snippet_text', ''))
        : ''

  var text_edit = get(resolved, 'text_edit', {})
  if !empty(text_edit)
    data.text_edit = text_edit
  endif
  var additional_edits = get(resolved, 'additional_text_edits', [])
  if !empty(additional_edits)
    data.additional_text_edits = additional_edits
  endif
  var commit_characters = get(resolved, 'commit_characters', [])
  if !empty(commit_characters)
    data.commit_characters = commit_characters
  endif
  return data
enddef

def ApplyCompletionTextEdit(edit: dict<any>): bool
  if empty(edit) || s_comp_bufnr != bufnr('%') || s_comp_line <= 0
        || s_comp_original_line ==# ''
    return false
  endif

  # Completion text edits normally replace a range on the cursor line. Restore
  # the request snapshot first because Vim's complete() has already replaced
  # its guessed prefix. Multiline source ranges remain on the safe fallback path.
  var sl = get(edit, 'line', -1)
  var el = get(edit, 'end_line', sl)
  if sl != s_comp_line - 1 || el != sl
    Log('completion: unsupported multiline textEdit, using Vim insertion')
    return false
  endif

  var start_offset = get(edit, 'character', 0)
  var start_byte = Utf16ToByteOffset(s_comp_original_line, start_offset)
  var prefix = strpart(s_comp_original_line, 0, start_byte)
  var new_text = get(edit, 'new_text', '')
  var new_lines = split(new_text, "\n", true)
  if empty(new_lines)
    new_lines = ['']
  endif

  try
    undojoin
  catch
  endtry
  setline(s_comp_line, s_comp_original_line)
  ApplyTextEdits(bufnr('%'), [edit])

  if len(new_lines) == 1
    cursor(s_comp_line, strlen(prefix .. new_lines[0]) + 1)
  else
    cursor(s_comp_line + len(new_lines) - 1, strlen(new_lines[-1]) + 1)
  endif
  return true
enddef

def CompletionEditLineDelta(edits: list<dict<any>>, anchor_line: number): number
  var delta = 0
  for edit in edits
    var sl = get(edit, 'line', 0)
    var el = get(edit, 'end_line', sl)
    if el < anchor_line
      var new_text = get(edit, 'new_text', '')
      delta += count(new_text, "\n") - (el - sl)
    endif
  endfor
  return delta
enddef

def ApplyCompletionAdditionalEdits(edits: list<dict<any>>)
  if empty(edits) || s_comp_bufnr != bufnr('%') || s_comp_line <= 0
    return
  endif

  # Completion additionalTextEdits must not overlap the main completion edit.
  # Be defensive: apply edits strictly before or after the completion line and
  # skip malformed/overlapping server responses rather than corrupting text.
  var anchor_line = s_comp_line - 1
  var safe_edits: list<dict<any>> = []
  for edit in edits
    var sl = get(edit, 'line', 0)
    var el = get(edit, 'end_line', sl)
    if el < anchor_line || sl > anchor_line
      add(safe_edits, edit)
    else
      Log('completion: skipped overlapping additionalTextEdit: ' .. json_encode(edit))
    endif
  endfor
  if empty(safe_edits)
    return
  endif

  var old_lnum = line('.')
  var old_col = col('.')
  var line_delta = CompletionEditLineDelta(safe_edits, anchor_line)
  try
    undojoin
  catch
  endtry
  ApplyTextEdits(bufnr('%'), safe_edits)

  if line_delta != 0
    cursor(max([1, old_lnum + line_delta]), old_col)
    if !empty(s_snippet_tabstops)
      for i in range(len(s_snippet_tabstops) - 1)
        s_snippet_tabstops[i].lnum += line_delta
      endfor
    endif
    if s_snippet_active
      s_snippet_lnum = max([1, s_snippet_lnum + line_delta])
    endif
  endif
enddef

export def OnCompleteDone()
  var native = s_comp_browse
  s_comp_closed_at = native ? CompletionPosition() : []
  s_comp_browse = false
  s_comp_preview = {}
  s_comp_resolve_key = ''
  s_comp_resolve_pending = {}
  if s_comp_resolve_timer > 0
    timer_stop(s_comp_resolve_timer)
    s_comp_resolve_timer = 0
  endif
  CloseCompletionDocumentation()
  if !s_initialized
    return
  endif
  var ci = v:completed_item
  if empty(ci)
    return
  endif
  var ud = get(ci, 'user_data', {})
  if type(ud) != v:t_dict
    return
  endif

  # Resolve may add textEdit/additionalTextEdits/documentation after the menu
  # was built. Merge the resolved item before applying the accepted completion.
  var data = CompletionData(ud)
  var is_snippet = get(data, 'is_snippet', false)
  if !is_snippet
    ApplyCompletionTextEdit(get(data, 'text_edit', {}))
  endif

  if is_snippet
    var snippet_text = get(data, 'snippet_text', '')
    if snippet_text !=# ''
      ExpandSnippet(ci, snippet_text)
    endif
  endif

  ApplyCompletionAdditionalEdits(get(data, 'additional_text_edits', []))
  if native
    s_comp_closed_at = CompletionPosition()
  endif
enddef

def ExpandSnippet(ci: dict<any>, snippet: string)
  # Parse snippet: extract $N, ${N:placeholder}, $0
  var tabstops: list<dict<any>> = []
  var expanded = ''
  var i = 0
  var slen = strchars(snippet)
  while i < slen
    if strcharpart(snippet, i, 1) ==# '$'
      if i + 1 < slen && strcharpart(snippet, i + 1, 1) ==# '{'
        # ${N:placeholder} or ${N}
        var j = i + 2
        var num_str = ''
        while j < slen && strcharpart(snippet, j, 1) =~ '\d'
          num_str ..= strcharpart(snippet, j, 1)
          j += 1
        endwhile
        var placeholder = ''
        if j < slen && strcharpart(snippet, j, 1) ==# ':'
          j += 1
          var depth = 1
          while j < slen && depth > 0
            if strcharpart(snippet, j, 1) ==# '}'
              depth -= 1
              if depth == 0
                break
              endif
            elseif strcharpart(snippet, j, 1) ==# '$'
                  && j + 1 < slen && strcharpart(snippet, j + 1, 1) ==# '{'
              depth += 1
            endif
            placeholder ..= strcharpart(snippet, j, 1)
            j += 1
          endwhile
        elseif j < slen && strcharpart(snippet, j, 1) ==# '}'
          # ${N} without placeholder
        endif
        if j < slen && strcharpart(snippet, j, 1) ==# '}'
          j += 1
        endif
        add(tabstops, {num: str2nr(num_str), start: strlen(expanded), text: placeholder})
        expanded ..= placeholder
        i = j
      elseif i + 1 < slen && strcharpart(snippet, i + 1, 1) =~ '\d'
        # $N
        var j = i + 1
        var num_str = ''
        while j < slen && strcharpart(snippet, j, 1) =~ '\d'
          num_str ..= strcharpart(snippet, j, 1)
          j += 1
        endwhile
        add(tabstops, {num: str2nr(num_str), start: strlen(expanded), text: ''})
        i = j
      else
        expanded ..= strcharpart(snippet, i, 1)
        i += 1
      endif
    else
      expanded ..= strcharpart(snippet, i, 1)
      i += 1
    endif
  endwhile

  if empty(tabstops)
    return
  endif

  # Sort tabstops: $1, $2, ... $0 last
  sort(tabstops, (a, b) => {
    if a.num == 0
      return 1
    endif
    if b.num == 0
      return -1
    endif
    return a.num - b.num
  })

  # Replace the completed word with expanded snippet text
  var word = get(ci, 'word', '')
  var lnum = line('.')
  var cur_col = col('.')
  var line_text = getline(lnum)
  var word_start = cur_col - strlen(word) - 1
  if word_start < 0
    word_start = 0
  endif
  var new_line = strpart(line_text, 0, word_start) .. expanded
        .. strpart(line_text, cur_col - 1)
  setline(lnum, new_line)

  # Setup tabstop navigation
  s_snippet_active = true
  s_snippet_lnum = lnum
  s_snippet_start_col = word_start + 1
  s_snippet_tabstops = []
  for ts in tabstops
    add(s_snippet_tabstops, {
      lnum: lnum,
      col: word_start + ts.start + 1,
      end_col: word_start + ts.start + len(ts.text) + 1,
      text: ts.text,
    })
  endfor
  s_snippet_idx = 0

  # Buffer-local tab navigation while the snippet is active. Insert-mode <Tab>
  # goes through the smart handler so an open completion menu still wins; the
  # expr maps also restore snippet <Tab> for users who set no_default_maps.
  # Select mode (an active placeholder) never has a popup, so it jumps directly.
  inoremap <buffer> <expr> <Tab> simplecc#SelectTabKey()
  inoremap <buffer> <expr> <S-Tab> simplecc#SelectShiftTabKey()
  snoremap <buffer> <Tab> <Cmd>call simplecc#SnippetNext()<CR>
  snoremap <buffer> <S-Tab> <Cmd>call simplecc#SnippetPrev()<CR>

  # Jump to first tabstop
  SnippetJump()
enddef

export def SnippetNext()
  if !s_snippet_active || empty(s_snippet_tabstops)
    SnippetFinish()
    return
  endif
  s_snippet_idx += 1
  if s_snippet_idx >= len(s_snippet_tabstops)
    SnippetFinish()
    return
  endif
  SnippetJump()
enddef

export def SnippetPrev()
  if !s_snippet_active || empty(s_snippet_tabstops)
    return
  endif
  if s_snippet_idx > 0
    s_snippet_idx -= 1
  endif
  SnippetJump()
enddef

def SnippetJump()
  if s_snippet_idx >= len(s_snippet_tabstops)
    SnippetFinish()
    return
  endif
  var ts = s_snippet_tabstops[s_snippet_idx]
  cursor(ts.lnum, ts.col)
  if ts.text !=# '' && ts.end_col > ts.col
    # Select the placeholder
    execute printf("normal! v%dl\<C-g>", ts.end_col - ts.col - 1)
  endif
enddef

def SnippetFinish()
  s_snippet_active = false
  s_snippet_tabstops = []
  s_snippet_idx = -1
  s_snippet_lnum = 0
  s_snippet_start_col = 0
  try
    iunmap <buffer> <Tab>
    iunmap <buffer> <S-Tab>
    sunmap <buffer> <Tab>
    sunmap <buffer> <S-Tab>
  catch
  endtry
enddef

# True while the cursor still sits within the active snippet. Snippets are
# single-line, so leaving is detected as moving to a different line or before
# the snippet's start column. No upper-column bound is enforced: editing a
# placeholder grows the line, and a strict right edge would finish the snippet
# mid-typing.
def SnippetCursorInRange(): bool
  if !s_snippet_active
    return false
  endif
  return line('.') == s_snippet_lnum && col('.') >= s_snippet_start_col
enddef

# Auto-finish the snippet once the cursor wanders out of its range. Called from
# both the insert-mode and normal-mode cursor-movement autocommands.
export def SnippetCheckRange()
  if s_snippet_active && !SnippetCursorInRange()
    SnippetFinish()
  endif
enddef

# ═════════════════════════════════════════════════════════
# Incremental Document Sync (F1)
# ═════════════════════════════════════════════════════════

def RegisterListener(bufnr: number)
  var key = string(bufnr)
  if has_key(s_listener_ids, key)
    return
  endif
  var lid = listener_add((bnr, start, end, added, changes) => {
    OnBufferChange(bnr, start, end, added)
  }, bufnr)
  s_listener_ids[key] = lid
enddef

def UnregisterListener(bufnr: number)
  var key = string(bufnr)
  if has_key(s_listener_ids, key)
    listener_remove(s_listener_ids[key])
    remove(s_listener_ids, key)
  endif
enddef

def OnBufferChange(bufnr: number, start: number, end: number, added: number)
  var uri = BufUri(bufnr)
  if !has_key(s_pending_changes, uri)
    s_pending_changes[uri] = []
  endif
  # start is 1-based first changed line, end is 1-based line after last changed (before)
  # added is lines added (negative means removed)
  var new_end = start + (end - start) + added
  if new_end < start
    new_end = start
  endif
  var text_lines = getbufline(bufnr, start, new_end - 1)
  var text = join(text_lines, "\n")
  if !empty(text_lines)
    text ..= "\n"
  endif
  add(s_pending_changes[uri], {
    range: {
      start: {line: start - 1, character: 0},
      end: {line: end - 1, character: 0},
    },
    text: text,
  })
enddef

# ═════════════════════════════════════════════════════════
# Auto Semantic Tokens (F2)
# ═════════════════════════════════════════════════════════

def RequestSemanticTokensDebounced()
  if !g:simplecc_semantic_tokens
    return
  endif
  if s_semtok_timer > 0
    timer_stop(s_semtok_timer)
  endif
  var bnr = bufnr('%')
  s_semtok_timer = timer_start(1000, (_) => {
    s_semtok_timer = 0
    if !bufexists(bnr)
      return
    endif
    SemanticTokens(false)
  })
enddef

export def OnWinScrolled()
  if !s_initialized
    return
  endif
  # Both features are scoped to the viewport, so scrolling is what fetches the
  # part that has just become visible.  Both requests are debounced, which is
  # what keeps a held <C-d> from issuing one per redraw.
  if g:simplecc_inlay_hints && s_inlay_enabled
    RequestInlayHintsDebounced()
  endif
  if g:simplecc_semantic_tokens && line('$') > g:simplecc_semtok_range_threshold
    RequestSemanticTokensDebounced()
  endif
enddef

# ═════════════════════════════════════════════════════════
# Native extension points: 'omnifunc', 'tagfunc', 'formatexpr'
# ═════════════════════════════════════════════════════════
#
# Everything here is already reachable through this plugin's own commands and
# mappings, but <C-x><C-o>, <C-]> and gq are what a Vim user reaches for
# without having read a README, and they are what the rest of Vim is built on:
# the tag stack, 'completeopt', 'formatoptions', and every plugin that drives
# completion through 'omnifunc'.
#
# Each hook falls back to what Vim would have done whenever it cannot do
# better — daemon down, no server for the filetype, capability not advertised —
# so a stopped daemon degrades to keyword completion, the tags file and
# internal formatting rather than to a dead key.

# Which running servers were configured for a filetype.  A daemon too old to
# send `filetypes` reports nothing here, and the honest answer then is "all of
# them" — the same "assume yes" this file has always used for an absent
# capability table, so an old daemon keeps working exactly as it did.
def ServersFor(ft: string): list<string>
  if ft ==# ''
    return []
  endif
  var known = filter(keys(s_server_filetypes),
    (_, name) => !empty(s_server_filetypes[name]))
  if empty(known)
    return keys(s_server_caps)
  endif
  return filter(known, (_, name) => index(s_server_filetypes[name], ft) >= 0)
enddef

# Whether a server serving this filetype advertised a feature.
#
# The filetype is not a detail: `gq` used to consult every running server, so a
# Rust session made 'formatexpr' claim the key in a markdown buffer and then
# drop the range on the floor, because rust-analyzer advertised
# range_formatting and no server had ever heard of markdown.  A feature is only
# available here if some server actually serving *this* filetype offers it.
#
# An empty capability table for a server that does serve the filetype means the
# daemon predates the capabilities field, and there the honest answer is still
# "try it".
def ServerSupports(feature: string, ft: string): bool
  var servers = ServersFor(ft)
  if empty(servers)
    return false
  endif
  for name in servers
    var caps = get(s_server_caps, name, {})
    if empty(caps) || get(caps, feature, true)
      return true
    endif
  endfor
  return false
enddef

# Native workbench reads only the running-server tables for this filetype.
# Unknown feature keys retain the provider's existing old-daemon policy;
# an explicit false, a stopped daemon or an unrelated filetype never claims it.
export def WorkbenchSupports(feature: string): bool
  if feature ==# 'clear_highlights'
    return s_dochighlight_bufnr == bufnr() && bufexists(s_dochighlight_bufnr)
  endif
  if feature ==# 'workspace_symbol' || feature ==# 'call_hierarchy'
    # Require positive primary-server support. Older daemons can handle
    # one-shot call lists but do not preserve the item needed to descend.
    var ft = BufFt()
    if !s_initialized || ft ==# '' || !BufferServable()
      return false
    endif
    for [name, filetypes] in items(s_server_primary_filetypes)
      if index(filetypes, ft) >= 0 && get(s_server_caps[name], feature, false)
        return true
      endif
    endfor
    return false
  endif
  if index(['document_highlight', 'linked_editing', 'diagnostics'], feature) < 0
    return false
  endif
  return s_initialized && ServerSupports(feature, BufFt())
enddef

# Point a buffer the daemon has just been told about at the hooks above.
#   0  never
#   1  only where the buffer has no value of its own (the default)
#   2  always, replacing whatever a filetype plugin chose
#
# Only buffers a server actually serves are touched.  Taking every buffer with
# a filetype was how markdown, gitcommit and conf buffers ended up pointing
# 'formatexpr' at a language server that had never heard of them, and mode 2
# would additionally have thrown away the formatexpr their own ftplugin set.
def SetNativeOptions(bnr: number)
  var mode = ConfNumber('simplecc_native_options', 1)
  if mode <= 0
    return
  endif
  if empty(ServersFor(getbufvar(bnr, '&filetype', '')))
    return
  endif
  for [option, value] in items({
      omnifunc: 'simplecc#OmniFunc',
      tagfunc: 'simplecc#TagFunc',
      formatexpr: 'simplecc#FormatExpr()',
      })
    if mode >= 2 || getbufvar(bnr, '&' .. option, '') ==# ''
      setbufvar(bnr, '&' .. option, value)
    endif
  endfor
enddef

# A server reports `running` after the buffers it serves were opened, so the
# didOpen that ran first had no filetype map to consult.  Re-offer the options
# to every loaded buffer; SetNativeOptions() is idempotent and skips filetypes
# this server does not serve.
def ApplyNativeOptionsForServed()
  if ConfNumber('simplecc_native_options', 1) <= 0
    return
  endif
  for info in getbufinfo({bufloaded: 1})
    SetNativeOptions(info.bufnr)
  endfor
enddef

# 'omnifunc': CTRL-X CTRL-O.
export def OmniFunc(findstart: number, base: string): any
  if findstart != 0
    # Byte offset of the keyword run before the cursor — what Vim will replace.
    # matchstr() rather than an index walk so a multi-byte identifier is not
    # cut in half.
    var before = strpart(getline('.'), 0, col('.') - 1)
    # Internal token grammar is independent of the user's search 'magic'.
    return strlen(before) - strlen(matchstr(before, '\m\k*$'))
  endif
  if !s_initialized || BufFt() ==# '' || !ServerSupports('completion', BufFt())
    # An empty list leaves Vim's own fallbacks alone.
    return []
  endif
  # The reply is asynchronous, so there is nothing to return yet: the request
  # goes out here and OnCompletion() pops the menu through complete(), the
  # same path the automatic trigger uses.
  TriggerCompletionManual()
  return []
enddef

# 'tagfunc': CTRL-], :tag, CTRL-W }.
#
# This is the one place the plugin waits on the daemon, because 'tagfunc' has
# to return the list. The wait is bounded by g:simplecc_tagfunc_timeout and
# every way out of it falls back to the tags file, so a wedged server costs a
# second rather than the key.
export def TagFunc(pattern: string, flags: string, info: dict<any>): any
  # v:null means "do what you would have done without me".
  if !s_initialized || BufFt() ==# '' || s_tagfunc_busy
    return v:null
  endif
  if !ServerSupports('definition', BufFt())
    return v:null
  endif
  # A definition is a position, not a name. Only a tag command that started
  # from the cursor ('c') describes one; `:tag Foo` typed by hand, a regexp
  # pattern ('r') and insert-mode tag completion ('i') belong to the tags file.
  if flags !~# 'c' || flags =~# '\m[ir]' || pattern !=# expand('<cword>')
    return v:null
  endif

  var timeout = ConfNumber('simplecc_tagfunc_timeout', 1000)
  if timeout <= 0
    return v:null
  endif
  var locations: list<any> = []
  var pending = true
  s_tagfunc_busy = true
  try
    # core#Request() and not SendWithCb(): the latter also runs the normal type
    # dispatch, which for a definition reply means OnDefinition() jumping —
    # and jumping out of 'tagfunc' is E1299 as well as wrong.
    simplecc#core#Request({
      type: 'textDocument/definition',
      id: NextId(),
      uri: BufUri(),
      languageId: BufFt(),
      line: line('.') - 1,
      character: CursorUtf16(),
      symbol: pattern,
    }, (ev: dict<any>) => {
      pending = false
      locations = get(ev, 'locations', [])
    }, timeout)

    # sleep is what lets the channel callback run; :sleep and not a busy loop
    # so the wait costs nothing.
    var started = reltime()
    while pending && reltimefloat(reltime(started)) * 1000 < timeout
      sleep 10m
    endwhile
  finally
    s_tagfunc_busy = false
  endtry
  if pending
    Log('tagfunc: no answer within the timeout, falling back to the tags file')
    return v:null
  endif

  var entries: list<dict<string>> = []
  for loc in locations
    var fpath = UriToPath(get(loc, 'uri', ''))
    if fpath ==# ''
      continue
    endif
    add(entries, {
      name: pattern,
      filename: fpath,
      # A line number rather than a search pattern: the server's answer is
      # already exact, and re-searching for the name would find the wrong
      # occurrence in a file that defines it more than once.
      cmd: string(get(loc, 'line', 0) + 1),
    })
  endfor
  # No definition is not the same as no answer: let the tags file try.
  return empty(entries) ? v:null : entries
enddef

# 'formatexpr': gq, gw and the 'formatoptions' auto-format.
export def FormatExpr(): number
  # A non-zero return means "Vim, do it yourself".
  if !s_initialized || BufFt() ==# '' || !ServerSupports('range_formatting', BufFt())
    return 1
  endif
  # Auto-formatting while typing — 'formatoptions' a/t, and the insert-mode
  # wrap that passes the pending character in v:char — must never take a
  # round-trip through a language server; it would reformat the paragraph
  # under the cursor on every keystroke.
  if v:char !=# '' || mode() =~# '\m^[iR]'
    return 1
  endif
  var last = min([line('$'), v:lnum + max([1, v:count]) - 1])
  Format(true, v:lnum, last)
  return 0
enddef

# ═════════════════════════════════════════════════════════
# Helpers
# ═════════════════════════════════════════════════════════

def FindProjectRoot(): string
  var remote = RemoteWorkspace()
  if !empty(remote)
    return get(remote, 'root', '')
  endif
  var dir = expand('%:p:h')
  var ts = index(['typescript', 'typescriptreact', 'javascript', 'javascriptreact'], &l:filetype) >= 0
  var root = LocalMarkerRoot(empty(dir) ? getcwd() : dir, ts, {})
  return empty(root) ? getcwd() : root
enddef

def LocalMarkerRoot(start: string, ts: bool, cache: dict<string>): string
  var markers = ['.git', 'Cargo.toml', 'package.json', 'go.mod', 'pyproject.toml',
                 'Project.toml', 'JuliaProject.toml',
                 'Makefile', 'CMakeLists.txt', '.hg', '.svn']
  if ts
    extend(markers, ['tsconfig.json', 'jsconfig.json'])
  endif
  var dir = start
  var visited: list<string> = []
  while !has_key(cache, dir)
    add(visited, dir)
    for m in markers
      if isdirectory(dir .. '/' .. m) || filereadable(dir .. '/' .. m)
        cache[dir] = dir
        break
      endif
    endfor
    if has_key(cache, dir)
      break
    endif
    var parent = fnamemodify(dir, ':h')
    if parent ==# dir
      cache[dir] = ''
      break
    endif
    dir = parent
  endwhile
  for path in visited
    cache[path] = cache[dir]
  endfor
  return cache[dir]
enddef

def ActiveConfigPath(): string
  var configured = get(g:, 'simplecc_config_path', '')
  if configured !=# ''
    return fnamemodify(expand(configured), ':p')
  endif

  var root = s_root ==# '' ? FindProjectRoot() : s_root
  for path in [root .. '/simplecc.json', root .. '/.simplecc.json']
    if filereadable(path)
      return fnamemodify(path, ':p')
    endif
  endfor

  var global = expand('~/.config/simplecc/simplecc.json')
  return filereadable(global) ? fnamemodify(global, ':p') : ''
enddef

def IsActiveConfigBuffer(): bool
  var current = expand('%:p')
  var active = ActiveConfigPath()
  return current !=# '' && active !=# ''
      && fnamemodify(current, ':p') ==# active
enddef

def NormalizeJuliaEnvironment(path: string): string
  if path ==# ''
    return ''
  endif

  var candidate = fnamemodify(expand(path), ':p')
  if filereadable(candidate)
    var name = fnamemodify(candidate, ':t')
    if name !=# 'Project.toml' && name !=# 'JuliaProject.toml'
      return ''
    endif
    candidate = fnamemodify(candidate, ':h')
  endif
  if !isdirectory(candidate)
    return ''
  endif
  if !filereadable(candidate .. '/Project.toml')
        && !filereadable(candidate .. '/JuliaProject.toml')
    return ''
  endif

  candidate = simplify(candidate)
  return candidate ==# '/' ? candidate : substitute(candidate, '/$', '', '')
enddef

def FindNearestJuliaEnvironment(): string
  var dir = expand('%:p:h')
  if dir ==# ''
    dir = getcwd()
  endif

  var previous = ''
  while dir !=# previous
    var environment = NormalizeJuliaEnvironment(dir)
    if environment !=# ''
      return environment
    endif
    previous = dir
    dir = fnamemodify(dir, ':h')
  endwhile
  return ''
enddef

# Narrow callback interface: no normal formatting/action dispatcher can apply
# these replies. The save controller alone owns their document/tick guards.
export def SaveRequest(kind: string, Cb: func, timeout: number)
  if !s_initialized || !s_save_pipeline
    Cb({type: 'error', message: 'update/start SimpleCC daemon for save pipeline'})
    return
  endif
  EnsureDocumentOpened()
  OnTextChanged()
  FlushDidChange(bufnr('%'))
  simplecc#core#Request({type: 'textDocument/' .. kind, id: NextId(),
    uri: BufUri(), languageId: BufFt(), tab_size: &tabstop,
    insert_spaces: &expandtab}, Cb, timeout)
enddef
