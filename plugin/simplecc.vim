vim9script noclear
# noclear: a plugin manager sources plugin/ again when the vimrc is reloaded.
# Without it Vim deletes every script-local function and variable below before
# the guard gets to `finish`, while the commands, autocommands and g: functions
# that use them stay defined -- and fail with E933/E117 from then on.

# simplecc - Rust-powered LSP client for Vim
# Requires Vim 9.0+

if exists('g:loaded_simplecc')
  finish
endif
g:loaded_simplecc = 1

if v:version < 900
  echohl ErrorMsg
  echom '[SimpleCC] requires Vim 9.0+'
  echohl None
  finish
endif

# ─── Options ──────────────────────────────────────────────
g:simplecc_auto_start      = get(g:, 'simplecc_auto_start', 1)
g:simplecc_remote_auto_restart = get(g:, 'simplecc_remote_auto_restart', 1)
g:simplecc_python_path     = get(g:, 'simplecc_python_path', '')
g:simplecc_python_lsp_path = get(g:, 'simplecc_python_lsp_path', '')
g:simplecc_python_state_file = get(g:, 'simplecc_python_state_file', '')
g:simplecc_no_default_maps = get(g:, 'simplecc_no_default_maps', 0)
g:simplecc_config_path     = get(g:, 'simplecc_config_path', '')
g:simplecc_daemon_path     = get(g:, 'simplecc_daemon_path', '')
# Restart a daemon that died unexpectedly, with exponential backoff and a
# crash-loop breaker that gives up loudly instead of spinning.
g:simplecc_auto_restart    = get(g:, 'simplecc_auto_restart', 1)
g:simplecc_max_restarts    = get(g:, 'simplecc_max_restarts', 5)
# Milliseconds before a request with a registered callback is answered with an
# error instead of waiting on a wedged daemon forever. 0 disables the timeout.
g:simplecc_request_timeout = get(g:, 'simplecc_request_timeout', 30000)
# Apply the create/rename/delete steps of a workspace edit. Set to 0 to accept
# only the text half; the server is then told the whole edit was rejected, so a
# refactor that moves files reports failure instead of half-applying.
g:simplecc_resource_operations = get(g:, 'simplecc_resource_operations', 1)
# Point Vim's own extension points at the language server in every buffer the
# daemon serves: 'omnifunc' (<C-x><C-o>), 'tagfunc' (<C-]>, :tag) and
# 'formatexpr' (gq). 0 never, 1 only where the buffer set none of its own
# (the default), 2 always — replacing whatever a filetype plugin chose.
g:simplecc_native_options  = get(g:, 'simplecc_native_options', 1)
# Milliseconds 'tagfunc' waits for the server. It is the only synchronous wait
# in the plugin, because CTRL-] has to be answered with a list; running out
# falls back to the tags file.
g:simplecc_tagfunc_timeout = get(g:, 'simplecc_tagfunc_timeout', 1000)
g:simplecc_auto_complete   = get(g:, 'simplecc_auto_complete', 1)
g:simplecc_change_delay    = get(g:, 'simplecc_change_delay', 120)
g:simplecc_complete_delay  = get(g:, 'simplecc_complete_delay', 80)
g:simplecc_complete_min_chars = get(g:, 'simplecc_complete_min_chars', 1)
g:simplecc_complete_max_items = get(g:, 'simplecc_complete_max_items', 100)
g:simplecc_complete_resolve_delay = get(g:, 'simplecc_complete_resolve_delay', 120)
# Honour the server's ranking hints: sortText decides the menu order (applied
# in the daemon, before the g:simplecc_complete_max_items cut, so the relevant
# candidates are the ones kept), filterText keeps an item whose inserted text
# is not what the user types, and preselect selects the server's own answer.
# Set to 0 for the raw order the server happened to send.
g:simplecc_complete_sort   = get(g:, 'simplecc_complete_sort', 1)
# Supplement LSP results with keyword matches from open buffers. Useful before a
# server is ready, in files with no server, or for local identifiers the server
# does not know about yet.
g:simplecc_complete_buffer_words = get(g:, 'simplecc_complete_buffer_words', 1)
g:simplecc_complete_buffer_max_items = get(g:, 'simplecc_complete_buffer_max_items', 20)
# Upper bound on how many lines of the current buffer are scanned for
# completion words, counted outward from the cursor. Unbounded scanning cost
# about a second per keystroke in a 60k-line file whenever the prefix matched
# nothing, which is exactly what happens while typing a new identifier.
g:simplecc_complete_buffer_max_lines = get(g:, 'simplecc_complete_buffer_max_lines', 2000)
# Automatically show signature help when typing '(' or ',' in insert mode.
g:simplecc_signature_help  = get(g:, 'simplecc_signature_help', 1)
g:simplecc_sign_error      = get(g:, 'simplecc_sign_error', 'E>')
g:simplecc_sign_warn       = get(g:, 'simplecc_sign_warn', 'W>')
g:simplecc_sign_info       = get(g:, 'simplecc_sign_info', 'I>')
g:simplecc_sign_hint       = get(g:, 'simplecc_sign_hint', 'H>')
g:simplecc_auto_install    = get(g:, 'simplecc_auto_install', 0)
g:simplecc_inlay_hints     = get(g:, 'simplecc_inlay_hints', 1)
# Lines above and below the viewport that inlay hints are requested for.
# textDocument/inlayHint takes a range; asking for the whole document made a
# large file pay for tens of thousands of hints to render a screenful.
g:simplecc_inlay_margin    = get(g:, 'simplecc_inlay_margin', 100)
g:simplecc_virtual_diag    = get(g:, 'simplecc_virtual_diag', 1)
g:simplecc_diag_max_per_line = get(g:, 'simplecc_diag_max_per_line', 3)
g:simplecc_popup_cards = get(g:, 'simplecc_popup_cards', 1)
g:simplecc_diag_float      = get(g:, 'simplecc_diag_float', 0)
g:simplecc_diag_min_severity = get(g:, 'simplecc_diag_min_severity', 4)
# Server names whose diagnostics are shown. Empty (the default) means all of
# them; naming one or more is how a second server for a filetype — ruff-lsp
# next to pyright, say — gets silenced without being stopped.
g:simplecc_diag_sources    = get(g:, 'simplecc_diag_sources', [])
g:simplecc_semantic_tokens = get(g:, 'simplecc_semantic_tokens', 0)
g:simplecc_semtok_priority = get(g:, 'simplecc_semtok_priority', 100)
g:simplecc_semtok_range_threshold = get(g:, 'simplecc_semtok_range_threshold', 5000)
g:simplecc_pull_diagnostics = get(g:, 'simplecc_pull_diagnostics', 0)
g:simplecc_status          = ''

# ─── Commands ─────────────────────────────────────────────
command! -nargs=0 SimpleCC              simplecc#Status()
command! -nargs=0 SimpleCCStart         simplecc#Start()
command! -nargs=0 SimpleCCStop          simplecc#Stop()
command! -nargs=0 SimpleCCRestart       simplecc#Restart()
command! -nargs=0 SimpleCCConfig        simplecc#OpenConfig()
command! -nargs=0 SimpleCCReloadConfig  simplecc#ReloadConfiguration()
command! -nargs=* -complete=file SimpleCCPython simplecc#PythonEnvironment(<f-args>)
command! -nargs=? -complete=dir SimpleCCJuliaActivate simplecc#JuliaActivateEnvironment(<q-args>)
command! -nargs=0 SimpleCCJuliaRefresh  simplecc#JuliaRefreshLanguageServer()
command! -nargs=1 SimpleCCPopupScroll simplecc#PopupScrollCommand(<q-args>)
command! -nargs=0 SimpleCCPopupClose simplecc#PopupClose()
command! -nargs=0 SimpleCCDocPin simplecc#DocPin()
highlight default link SimpleCCActiveParameter IncSearch
highlight default link SimpleCCPopupCard Pmenu
command! -nargs=0 SimpleCCHover         simplecc#Hover()
command! -nargs=0 SimpleCCDefinition    simplecc#Definition()
command! -nargs=0 SimpleCCReferences    simplecc#References()
command! -nargs=0 SimpleCCRename        simplecc#Rename()
# -range so a visual selection reaches the language server: rangeFormatting for
# :SimpleCCFormat, and a real code-action range, which is what makes
# refactor.extract available at all.  <range> is the number of range items the
# user actually supplied, so a plain :SimpleCCFormat still formats the whole
# document rather than the cursor line.
command! -range -nargs=0 SimpleCCFormat  simplecc#Format(<range> > 0 ? v:true : v:false, <line1>, <line2>)
command! -range -nargs=0 SimpleCCAction  simplecc#CodeAction(<range> > 0 ? v:true : v:false, <line1>, <line2>)
command! -bang -nargs=? -complete=customlist,simplecc#CompleteDiagnosticSeverity SimpleCCDiagnostics simplecc#DiagList('<bang>' ==# '!', <q-args>)
command! -nargs=? -complete=customlist,simplecc#CompleteDiagnosticSeverity SimpleCCProjectDiagnostics simplecc#ProjectDiagnostics(<q-args>)
command! -bang SimpleCCNextProjectDiag simplecc#ProjectDiagJump(false, '<bang>' ==# '!')
command! -bang SimpleCCPrevProjectDiag simplecc#ProjectDiagJump(true, '<bang>' ==# '!')
nnoremap <silent> <Plug>(simplecc-next-project-diagnostic) <Cmd>SimpleCCNextProjectDiag<CR>
nnoremap <silent> <Plug>(simplecc-prev-project-diagnostic) <Cmd>SimpleCCPrevProjectDiag<CR>
command! -nargs=* SimpleCCPickDiagnostics simplecc#PickDiagnostics(<q-args>)
nnoremap <silent> <Plug>(simplecc-pick-diagnostics) <Cmd>SimpleCCPickDiagnostics<CR>
command! -nargs=? -complete=customlist,simplecc#CompleteDiagnosticSeverity SimpleCCNextDiag simplecc#DiagNext(<q-args>)
command! -nargs=? -complete=customlist,simplecc#CompleteDiagnosticSeverity SimpleCCPrevDiag simplecc#DiagPrev(<q-args>)
command! -nargs=0 SimpleCCDiag          simplecc#Diag()
command! -nargs=0 SimpleCCSignatureHelp simplecc#SignatureHelp()
command! -nargs=0 SimpleCCLog           simplecc#ShowLog()
command! -nargs=0 SimpleCCHealth        simplecc#Health()
command! -nargs=0 SimpleCCImplementation  simplecc#Implementation()
command! -nargs=0 SimpleCCTypeDef       simplecc#TypeDefinition()
command! -nargs=0 SimpleCCOutline       simplecc#DocumentSymbol()
command! -nargs=? SimpleCCWorkspaceSymbol simplecc#WorkspaceSymbol(<q-args>)
command! -nargs=0 SimpleCCHighlight     simplecc#DocumentHighlight()
command! -nargs=? -complete=customlist,simplecc#CompleteReferenceKind SimpleCCSelectReferences simplecc#SelectReferences(<q-args>)
command! SimpleCCLinkedEdit simplecc#LinkedEdit()
nnoremap <silent> <Plug>(simplecc-linked-edit) <Cmd>SimpleCCLinkedEdit<CR>
command! -nargs=0 SimpleCCHighlightClear simplecc#DocumentHighlightClear()
command! -nargs=0 SimpleCCInlayHints    simplecc#InlayHintsToggle()
command! -nargs=0 SimpleCCIncomingCalls simplecc#IncomingCalls()
command! -nargs=0 SimpleCCOutgoingCalls simplecc#OutgoingCalls()
# -range only so that repeating the command from the visual selection the last
# one created does not abort with E481; the range itself is not used.
command! -range -nargs=0 SimpleCCSelExpand simplecc#SelectionExpand()
command! -range -nargs=0 SimpleCCSelShrink simplecc#SelectionShrink()
command! -nargs=0 SimpleCCSemanticTokens simplecc#SemanticTokens()
command! -nargs=0 SimpleCCCodeLens      simplecc#CodeLens()
command! -nargs=0 SimpleCCFold          simplecc#FoldingRange()
command! -nargs=0 SimpleCCCodeLensRun  simplecc#CodeLensRun()
command! -nargs=0 SimpleCCPullDiag     simplecc#PullDiagnostics()
command! -nargs=0 SimpleCCSupertypes   simplecc#Supertypes()
command! -nargs=0 SimpleCCSubtypes     simplecc#Subtypes()
g:simplecc_workspace_symbol_live_query = 1
command! -nargs=* SimpleCCWorkspaceSymbolLive simplecc#WorkspaceSymbolLive(<q-args>)
command! -nargs=? -complete=custom,SimpleCCInstallComplete SimpleCCInstall simplecc#InstallServer(<q-args>)
command! -nargs=0 SimpleCCServers       simplecc#ListServers()

def SimpleCCInstallComplete(arglead: string, cmdline: string, cursorpos: number): string
  return "rust-analyzer\nclangd\npyright\ntypescript-language-server\nlua-language-server\ngopls\njulia-lsp"
enddef

# ─── Keymaps ──────────────────────────────────────────────
# Stable <Plug> targets let users opt into individual actions without coupling
# their configuration to command names.
nnoremap <silent> <Plug>(simplecc-definition) <Cmd>SimpleCCDefinition<CR>
nnoremap <silent> <Plug>(simplecc-references) <Cmd>SimpleCCReferences<CR>
nnoremap <silent> <Plug>(simplecc-hover) <Cmd>SimpleCCHover<CR>
nnoremap <silent> <Plug>(simplecc-rename) <Cmd>SimpleCCRename<CR>
nnoremap <silent> <Plug>(simplecc-code-action) <Cmd>SimpleCCAction<CR>
nnoremap <silent> <Plug>(simplecc-format) <Cmd>SimpleCCFormat<CR>
# `:` and not `<Cmd>`: <Cmd> does not leave Visual mode, so '< and '> still
# describe the *previous* selection and the command aborts with E20.  Leaving
# Visual mode is what sets them, and Vim then inserts the '<,'> range itself.
xnoremap <silent> <Plug>(simplecc-code-action) :SimpleCCAction<CR>
xnoremap <silent> <Plug>(simplecc-format) :SimpleCCFormat<CR>
nnoremap <silent> <Plug>(simplecc-selection-expand) <Cmd>SimpleCCSelExpand<CR>
nnoremap <silent> <Plug>(simplecc-selection-shrink) <Cmd>SimpleCCSelShrink<CR>
xnoremap <silent> <Plug>(simplecc-selection-expand) :SimpleCCSelExpand<CR>
xnoremap <silent> <Plug>(simplecc-selection-shrink) :SimpleCCSelShrink<CR>
# Every remaining command that is worth a key.  Without these, taking control
# of the mappings with g:simplecc_no_default_maps means reaching half the
# plugin only by typing command names in full.
nnoremap <silent> <Plug>(simplecc-signature-help) <Cmd>SimpleCCSignatureHelp<CR>
nnoremap <silent> <Plug>(simplecc-document-highlight) <Cmd>SimpleCCHighlight<CR>
nnoremap <silent> <Plug>(simplecc-select-references) <Cmd>SimpleCCSelectReferences<CR>
nnoremap <silent> <Plug>(simplecc-document-highlight-clear) <Cmd>SimpleCCHighlightClear<CR>
nnoremap <silent> <Plug>(simplecc-incoming-calls) <Cmd>SimpleCCIncomingCalls<CR>
nnoremap <silent> <Plug>(simplecc-outgoing-calls) <Cmd>SimpleCCOutgoingCalls<CR>
nnoremap <silent> <Plug>(simplecc-supertypes) <Cmd>SimpleCCSupertypes<CR>
nnoremap <silent> <Plug>(simplecc-subtypes) <Cmd>SimpleCCSubtypes<CR>
nnoremap <silent> <Plug>(simplecc-code-lens) <Cmd>SimpleCCCodeLens<CR>
nnoremap <silent> <Plug>(simplecc-code-lens-run) <Cmd>SimpleCCCodeLensRun<CR>
nnoremap <silent> <Plug>(simplecc-fold) <Cmd>SimpleCCFold<CR>
nnoremap <silent> <Plug>(simplecc-semantic-tokens) <Cmd>SimpleCCSemanticTokens<CR>
nnoremap <silent> <Plug>(simplecc-pull-diagnostics) <Cmd>SimpleCCPullDiag<CR>
nnoremap <silent> <Plug>(simplecc-diagnostics) <Cmd>SimpleCCDiagnostics<CR>
nnoremap <silent> <Plug>(simplecc-diagnostics-workspace) <Cmd>SimpleCCDiagnostics!<CR>
# Not <Cmd>: both prompt with input(), which is forbidden while a <Cmd> mapping
# runs (E1105 / textlock).
nnoremap <silent> <Plug>(simplecc-workspace-symbol) :SimpleCCWorkspaceSymbol<CR>
nnoremap <silent> <Plug>(simplecc-workspace-symbol-live) :SimpleCCWorkspaceSymbolLive<CR>
nnoremap <silent> <Plug>(simplecc-health) <Cmd>SimpleCCHealth<CR>
nnoremap <silent> <Plug>(simplecc-restart) <Cmd>SimpleCCRestart<CR>
nnoremap <silent> <Plug>(simplecc-prev-diagnostic) <Cmd>SimpleCCPrevDiag<CR>
nnoremap <silent> <Plug>(simplecc-next-diagnostic) <Cmd>SimpleCCNextDiag<CR>
nnoremap <silent> <Plug>(simplecc-show-diagnostic) <Cmd>SimpleCCDiag<CR>
nnoremap <silent> <Plug>(simplecc-implementation) <Cmd>SimpleCCImplementation<CR>
nnoremap <silent> <Plug>(simplecc-type-definition) <Cmd>SimpleCCTypeDef<CR>
nnoremap <silent> <Plug>(simplecc-outline) <Cmd>SimpleCCOutline<CR>
nnoremap <silent> <Plug>(simplecc-inlay-hints) <Cmd>SimpleCCInlayHints<CR>
inoremap <silent> <expr> <Plug>(simplecc-select-tab) simplecc#SelectTabKey()
inoremap <silent> <expr> <Plug>(simplecc-select-shift-tab) simplecc#SelectShiftTabKey()
inoremap <silent> <expr> <Plug>(simplecc-select-down) simplecc#SelectDownKey()
inoremap <silent> <expr> <Plug>(simplecc-select-up) simplecc#SelectUpKey()
inoremap <silent> <expr> <Plug>(simplecc-select-enter) simplecc#SelectEnterKey()

if !g:simplecc_no_default_maps
  if maparg('gd', 'n') ==# '' | nmap <silent> gd <Plug>(simplecc-definition)| endif
  if maparg('gr', 'n') ==# '' | nmap <silent> gr <Plug>(simplecc-references)| endif
  if maparg('K', 'n') ==# '' | nmap <silent> K <Plug>(simplecc-hover)| endif
  if maparg('<leader>rn', 'n') ==# '' | nmap <silent> <leader>rn <Plug>(simplecc-rename)| endif
  if maparg('<leader>ca', 'n') ==# '' | nmap <silent> <leader>ca <Plug>(simplecc-code-action)| endif
  if maparg('<leader>fm', 'n') ==# '' | nmap <silent> <leader>fm <Plug>(simplecc-format)| endif
  if maparg('<leader>ca', 'x') ==# '' | xmap <silent> <leader>ca <Plug>(simplecc-code-action)| endif
  if maparg('<leader>fm', 'x') ==# '' | xmap <silent> <leader>fm <Plug>(simplecc-format)| endif
  if maparg('[d', 'n') ==# '' | nmap <silent> [d <Plug>(simplecc-prev-diagnostic)| endif
  if maparg(']d', 'n') ==# '' | nmap <silent> ]d <Plug>(simplecc-next-diagnostic)| endif
  if maparg('gi', 'n') ==# '' | nmap <silent> gi <Plug>(simplecc-implementation)| endif
  if maparg('gy', 'n') ==# '' | nmap <silent> gy <Plug>(simplecc-type-definition)| endif
  if maparg('<leader>o', 'n') ==# '' | nmap <silent> <leader>o <Plug>(simplecc-outline) | endif
  if maparg('<leader>ih', 'n') ==# '' | nmap <silent> <leader>ih <Plug>(simplecc-inlay-hints) | endif
  if maparg('<Tab>', 'i') ==# ''
    imap <silent> <Tab> <Plug>(simplecc-select-tab)
  endif
  if maparg('<S-Tab>', 'i') ==# ''
    imap <silent> <S-Tab> <Plug>(simplecc-select-shift-tab)
  endif
  if maparg('<Down>', 'i') ==# ''
    imap <silent> <Down> <Plug>(simplecc-select-down)
  endif
  if maparg('<Up>', 'i') ==# ''
    imap <silent> <Up> <Plug>(simplecc-select-up)
  endif
  if maparg('<CR>', 'i') ==# ''
    imap <silent> <CR> <Plug>(simplecc-select-enter)
  endif
endif

# ─── Signs ────────────────────────────────────────────────
def DefineSimpleCCSign(name: string, text: string, texthl: string, fallback: string)
  try
    sign_define(name, {text: text, texthl: texthl})
  catch
    sign_define(name, {text: fallback, texthl: texthl})
  endtry
enddef

DefineSimpleCCSign('SimpleCCError', g:simplecc_sign_error, 'ErrorMsg', 'E>')
DefineSimpleCCSign('SimpleCCWarn', g:simplecc_sign_warn, 'WarningMsg', 'W>')
DefineSimpleCCSign('SimpleCCInfo', g:simplecc_sign_info, 'Normal', 'I>')
DefineSimpleCCSign('SimpleCCHint', g:simplecc_sign_hint, 'Comment', 'H>')

# ─── Highlights ───────────────────────────────────────────
highlight default link SimpleCCErrorHL   SpellBad
highlight default link SimpleCCWarnHL    SpellCap
highlight default link SimpleCCInfoHL    SpellLocal
highlight default link SimpleCCHintHL    SpellRare
highlight default link SimpleCCFloatBorder FloatBorder
highlight default link SimpleCCPmenuSel  PmenuSel
highlight default SimpleCCInlayHint guifg=#7f848e ctermfg=245
highlight default link SimpleCCDocHighlightRead Search
highlight default link SimpleCCDocHighlightWrite IncSearch
highlight default link SimpleCCDocHighlightText CursorLine
highlight default link SimpleCCVirtualDiagError DiagnosticVirtualTextError
highlight default link SimpleCCVirtualDiagWarn  DiagnosticVirtualTextWarn
# Semantic token highlights
highlight default link SimpleCCSemanticNamespace Include
highlight default link SimpleCCSemanticType      Type
highlight default link SimpleCCSemanticClass     Type
highlight default link SimpleCCSemanticEnum      Type
highlight default link SimpleCCSemanticInterface Type
highlight default link SimpleCCSemanticStruct    Type
highlight default link SimpleCCSemanticTypeParameter Type
highlight default link SimpleCCSemanticParameter Identifier
highlight default link SimpleCCSemanticVariable  Identifier
highlight default link SimpleCCSemanticProperty  Identifier
highlight default link SimpleCCSemanticEnumMember Constant
highlight default link SimpleCCSemanticFunction  Function
highlight default link SimpleCCSemanticMethod    Function
highlight default link SimpleCCSemanticMacro     Macro
highlight default link SimpleCCSemanticKeyword   Keyword
highlight default link SimpleCCSemanticComment   Comment
highlight default link SimpleCCSemanticString    String
highlight default link SimpleCCSemanticNumber    Number
highlight default link SimpleCCSemanticOperator  Operator
highlight default link SimpleCCSemanticDecorator PreProc
# Modifier-only semantic token highlights
highlight default SimpleCCSemanticDeprecated gui=strikethrough cterm=strikethrough
highlight default SimpleCCSemanticReadonly gui=italic cterm=italic
highlight default SimpleCCSemanticStatic gui=bold cterm=bold
highlight default SimpleCCSemanticDefaultLibrary gui=italic cterm=italic
highlight default SimpleCCSemanticDeclaration gui=bold cterm=bold

# ─── Autocmds ─────────────────────────────────────────────
augroup simplecc
  autocmd!
  autocmd VimEnter * if g:simplecc_auto_start | simplecc#Start() | endif
  autocmd VimLeavePre * simplecc#Stop()
  autocmd BufNewFile,BufReadPost * simplecc#OnBufOpen()
  autocmd FileType * simplecc#OnBufOpen()
  autocmd BufEnter * simplecc#OnBufEnter()
  autocmd BufWritePost * simplecc#OnBufSave()
  autocmd BufUnload * simplecc#OnBufClose(str2nr(expand('<abuf>')))
  autocmd BufLeave * simplecc#OnBufLeave()
  autocmd WinLeave * simplecc#OnPopupContextLeave()
  autocmd TextChanged,TextChangedI * simplecc#OnTextChanged()
  autocmd CursorMovedI * simplecc#OnCursorMovedI()
  autocmd CursorMoved * simplecc#OnCursorMoved()
  autocmd User SimpleMultiChanged simplecc#OnSelectionsChanged()
  autocmd InsertLeave * simplecc#OnInsertLeave()
  # CTRL-C leaves insert mode without firing InsertLeave; ModeChanged still
  # fires and OnInsertLeave is idempotent for the Esc path.
  autocmd ModeChanged i*:n* simplecc#OnInsertLeave()
  autocmd CompleteChanged * simplecc#OnCompleteChanged()
  autocmd CompleteDone * simplecc#OnCompleteDone()
  autocmd CursorHold * simplecc#OnCursorHold()
  autocmd WinScrolled * simplecc#OnWinScrolled()
  autocmd InsertCharPre * simplecc#OnInsertCharPre()
  # SimpleRemote integration.  Harmless without SimpleRemote: nothing fires
  # User SimpleRemote* events, and every handler reads its payload from
  # g:simpleremote_event.  SimpleCC owns its own lifecycle in a remote
  # workspace — SimpleRemote only announces; see |simplecc-remote|.
  autocmd User SimpleRemoteConnected,SimpleRemoteDisconnected if g:simplecc_remote_auto_restart | simplecc#OnRemoteWorkspace() | endif
  # A projection being mounted (SimpleRemoteWorkspaceChanged) changes how
  # paths are spelled, not where the servers run: deliberately no restart.
  autocmd User SimpleRemoteBufferRead simplecc#OnRemoteBufferRead()
  autocmd User SimpleRemoteConfigChanged simplecc#OnRemoteConfigChanged()
  autocmd User SimpleRemoteFilesChanged simplecc#OnRemoteFilesChanged()
  autocmd User SimpleRemoteRuntimeReady simplecc#OnRemoteRuntimeReady()
augroup END

command! -nargs=0 SimpleCCTrustProject simplecc#TrustProject()
command! -nargs=0 SimpleCCUntrustProject simplecc#UntrustProject()
