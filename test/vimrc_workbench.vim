vim9script

set nomore

const ROOT = g:vimrc_root
const PROJECT = tempname()
mkdir(PROJECT .. '/src', 'p')
mkdir(PROJECT .. '/.git', 'p')
writefile(['let alpha = 1', '中文 é 🧑‍💻'], PROJECT .. '/src/example.vim')

def Run(command: string): string
  try
    execute command
  catch
    return v:exception
  endtry
  return ''
enddef

def Act(action: string): string
  try
    g:VimrcWorkbenchAction(action)
  catch
    return v:exception
  endtry
  return ''
enddef

def Called(name: string)
  g:vimrc_workbench_called = name
enddef

assert_equal(2, exists(':VimrcWorkbench'))
assert_equal(2, exists(':VimrcAction'))
assert_equal('<Cmd>VimrcWorkbench<CR>', maparg(g:mapleader .. 'vw', 'n'))
assert_equal(':VimrcAction ', maparg(g:mapleader .. 'va', 'n'))
assert_equal('<Cmd>VimrcAction simple_plugin_status<CR>', maparg(g:mapleader .. 'Ps', 'n'))
assert_equal('<Cmd>VimrcAction simple_plugin_stop<CR>', maparg(g:mapleader .. 'Px', 'n'))
assert_equal(['simple_compare_select', 'simple_color_picker', 'simple_color_preview',
  'simple_actions', 'simple_quick_open', 'simple_workbench'], g:VimrcWorkbenchCapabilities())
assert_match('unavailable', Act('simple_files'))

# Loading an old native bridge or inheriting its startup environment does
# not claim that a GUI session has authenticated.
$JTERM_VIM9_ADDR = '127.0.0.1:43210'
$JTERM_VIM9_TOKEN = 'test-only-token'
g:jterm_vim9_bridge_loaded = true
assert_false(g:VimrcWorkbenchState().native)
g:jterm_vim9_connected = true
doautocmd User JTermVim9Ready
assert_true(g:VimrcWorkbenchState().native)
g:jterm_vim9_connected = false
doautocmd User JTermVim9Disconnected
assert_false(g:VimrcWorkbenchState().native)
$JTERM_VIM9_ADDR = ''
$JTERM_VIM9_TOKEN = ''
unlet g:jterm_vim9_bridge_loaded

execute 'edit ' .. fnameescape(PROJECT .. '/src/example.vim')
setfiletype vim
var source_window = win_getid()
var source_buffer = bufnr()
assert_equal(PROJECT, g:VimrcWorkbenchState().root)

# Metadata must stay cheap and side-effect free between lifecycle events.
# A new marker is deliberately invisible until the next workspace refresh.
mkdir(PROJECT .. '/src/.git', 'p')
assert_equal(PROJECT, g:VimrcWorkbenchState().root)
doautocmd BufEnter
assert_equal(PROJECT .. '/src', g:VimrcWorkbenchState().root)

b:simplegit_status_dict = {head: "feature/中文\nnext", ahead: 2, behind: -7,
  added: 4, changed: 8, removed: 1000001}
b:simplecc_diag_counts = {error: 2, warning: 1, info: -3, hint: 'invalid'}
var view = winsaveview()
var before_text = getline(1, '$')
var before_modified = &modified
var before_qf = getqflist({id: 0, changedtick: 0})
var snapshot = g:VimrcWorkbenchState()
assert_equal('simple', snapshot.provider)
assert_equal({head: 'feature/中文 next', ahead: 2, behind: 0,
  added: 4, changed: 8, removed: 1000000}, snapshot.git)
assert_equal({error: 2, warning: 1, info: 0, hint: 0}, snapshot.diagnostics)
snapshot.git.head = 'mutated-copy'
assert_equal("feature/中文\nnext", b:simplegit_status_dict.head)
assert_equal(before_text, getline(1, '$'))
assert_equal(before_modified, &modified)
assert_equal(before_qf, getqflist({id: 0, changedtick: 0}))
assert_equal(view, winsaveview())

# Connections and counts are read from existing plugin caches, without
# importing a plugin or touching quickfix just to obtain its diagnostics.
g:simpleremote_workspace = {kind: 'ssh', target: 'dev-host', root: '/srv/project'}
g:simpleremote_status = 'connecting ssh:dev-host'
assert_false(g:VimrcWorkbenchState().remote.connected)
g:simpleremote_status = 'ssh:dev-host'
assert_equal({connected: true, label: 'ssh:dev-host', root: '/srv/project'},
  g:VimrcWorkbenchState().remote)
g:simpleremote_status = 'disconnected'
assert_equal({connected: false, label: '', root: ''}, g:VimrcWorkbenchState().remote)
unlet g:simpleremote_workspace g:simpleremote_status

# Provider installation can happen after VimEnter. The same catalog drives
# capabilities, completion and execution, and execution rechecks live state.
command! SimpleFinderFiles call Called('files')
command! SimpleFinderRecent call Called('recent')
command! SimpleTree call Called('tree-local')
command! SimpleTreeReveal call Called('reveal-local')
command! SimpleTerminalToggle call Called('terminal-toggle')
command! SimpleTerminalNew call Called('terminal-new')
command! SimpleTerminalNext call Called('terminal-next')
command! SimpleTerminalPrev call Called('terminal-previous')
command! SimpleFinderBuffers call Called('buffers')
command! SimpleFinderIGrep call Called('grep')
command! SimpleCCDefinition call Called('definition')
command! SimpleCCHover call Called('hover')
command! SimpleCCReferences call Called('references')
command! SimpleCCFormat call Called('format')
command! SimpleCCRename call Called('rename-prompt')
command! SimpleCCAction call Called('code-action')
command! SimpleCCDiagnostics call Called('diagnostics')
command! SimpleCCNextDiag call Called('next-diagnostic')
command! SimpleCCPrevDiag call Called('previous-diagnostic')
command! SimpleCCOutline call Called('outline')
command! SimpleCCImplementation call Called('simple_implementation')
command! SimpleCCTypeDef call Called('simple_type_definition')
command! SimpleCCWorkspaceSymbolLive call Called('simple_workspace_symbols')
command! SimpleCCIncomingCalls call Called('simple_incoming_calls')
command! SimpleCCOutgoingCalls call Called('simple_outgoing_calls')
command! SimpleCCSupertypes call Called('simple_supertypes')
command! SimpleCCSubtypes call Called('simple_subtypes')
command! SimpleCCSignatureHelp call Called('simple_signature_help')
command! SimpleCCCodeLens call Called('code-lens')
command! SimpleCCCodeLensRun call Called('code-lens-run')
command! SimpleCCInlayHints call Called('inlay-hints')
command! SimpleGitStatus call Called('git-status')
command! SimpleGitDiff call Called('git-diff')
command! SimpleGitHunkPreview call Called('git-hunk')
command! SimpleMarkdown call Called('markdown')
command! SimpleWhichKey call Called('keys')

var capabilities = g:VimrcWorkbenchCapabilities()
assert_equal(59, len(capabilities), 'named source in a Git repository')
assert_true(index(capabilities, 'simple_color_picker') >= 0)
assert_true(index(capabilities, 'simple_color_preview') >= 0)
assert_true(index(capabilities, 'simple_peek_text') >= 0)
assert_true(index(capabilities, 'simple_inspector') >= 0)
assert_true(index(capabilities, 'simple_file_items') >= 0)
assert_true(index(capabilities, 'simple_test_setup') >= 0)
assert_true(index(capabilities, 'simple_todos') >= 0)
assert_true(index(capabilities, 'simple_restore_index') >= 0)
assert_true(index(capabilities, 'simple_restore_head') >= 0)
assert_equal(-1, index(capabilities, 'simple_restore_disk'))
assert_true(index(capabilities, 'simple_timeline') >= 0)
assert_true(index(capabilities, 'simple_timeline_undo') >= 0)
assert_true(index(capabilities, 'simple_replace') >= 0)
assert_true(index(capabilities, 'simple_changes') >= 0)
assert_equal(-1, index(capabilities, 'simple_disk_diff'))
assert_equal(-1, index(capabilities, 'rename'), 'typed rename must not become a prompt')
assert_true(index(capabilities, 'simple_rename') >= 0)

# Semantic navigation stays available in read-only code and rechecks providers.
const NAVIGATION = [
  {id: 'simple_implementation', command: 'SimpleCCImplementation'},
  {id: 'simple_type_definition', command: 'SimpleCCTypeDef'},
  {id: 'simple_workspace_symbols', command: 'SimpleCCWorkspaceSymbolLive'},
  {id: 'simple_incoming_calls', command: 'SimpleCCIncomingCalls'},
  {id: 'simple_outgoing_calls', command: 'SimpleCCOutgoingCalls'},
  {id: 'simple_supertypes', command: 'SimpleCCSupertypes'},
  {id: 'simple_subtypes', command: 'SimpleCCSubtypes'},
  {id: 'simple_signature_help', command: 'SimpleCCSignatureHelp'},
]
for entry in NAVIGATION
  assert_true(index(capabilities, entry.id) >= 0)
  assert_equal('', Act(entry.id))
  assert_equal(entry.id, g:vimrc_workbench_called)
  execute 'delcommand ' .. entry.command
  assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), entry.id))
  assert_match('unavailable', Act(entry.id))
  execute 'command! ' .. entry.command .. ' call Called(' .. string(entry.id) .. ')'
endfor

assert_equal(['simple_git_status', 'simple_git_review', 'simple_git_review_staged', 'simple_git_diff', 'simple_git_hunk'],
  getcompletion('VimrcAction simple_git_', 'cmdline'))
for [action, expected] in [
    ['simple_recent', 'recent'], ['simple_tree_toggle', 'tree-local'],
    ['simple_tree_reveal', 'reveal-local'], ['simple_terminal_toggle', 'terminal-toggle'],
    ['simple_terminal_new', 'terminal-new'], ['simple_terminal_next', 'terminal-next'],
    ['simple_terminal_previous', 'terminal-previous']]
  assert_equal('', Act(action))
  assert_equal(expected, g:vimrc_workbench_called)
endfor
command! SimpleRemoteTree call Called('tree-remote')
command! SimpleRemoteTreeReveal call Called('reveal-remote')
assert_equal('', Act('simple_tree_toggle'))
assert_equal('tree-remote', g:vimrc_workbench_called)
assert_equal('', Act('simple_tree_reveal'))
assert_equal('reveal-remote', g:vimrc_workbench_called)
# Installed remote wrappers must not advertise missing local providers.
delcommand SimpleTree
delcommand SimpleTreeReveal
assert_match('unavailable', Act('simple_tree_toggle'))
assert_match('unavailable', Act('simple_tree_reveal'))
g:simpleremote_workspace = {kind: 'ssh', target: 'test-host', root: '/srv/project', local_root: ''}
g:simpleremote_status = 'connecting ssh:test-host'
assert_match('unavailable', Act('simple_tree_toggle'))
g:simpleremote_status = 'ssh:test-host'
assert_equal('', Act('simple_tree_toggle'))
assert_match('unavailable', Act('simple_tree_reveal'))
g:simpleremote_workspace.local_root = '/tmp/projected'
assert_match('unavailable', Act('simple_tree_toggle'))
g:simpleremote_workspace.local_root = ''
split
enew
file remote:///srv/project/main.rs
setlocal buftype=acwrite filetype=rust
b:vimrc_remote = {path: '/srv/project/main.rs'}
assert_equal('', Act('simple_tree_reveal'))
assert_equal('reveal-remote', g:vimrc_workbench_called)
g:simpleremote_status = 'disconnected'
assert_match('unavailable', Act('simple_tree_toggle'))
assert_match('unavailable', Act('simple_tree_reveal'))
unlet g:simpleremote_workspace g:simpleremote_status
close!
command! SimpleTree call Called('tree-local')
command! SimpleTreeReveal call Called('reveal-local')
delcommand SimpleRemoteTree
delcommand SimpleRemoteTreeReveal
assert_equal('', Act('simple_tree_reveal'))
assert_equal('reveal-local', g:vimrc_workbench_called)
assert_equal('', Run('VimrcAction simple_files'))
assert_equal('files', g:vimrc_workbench_called)
assert_equal('', Act('definition'))
assert_equal('definition', g:vimrc_workbench_called)
assert_equal({items: [], total: 0}, g:VimrcWorkbenchDiagnostics())
assert_equal('', Act('simple_diagnostics'))
assert_equal('diagnostics', g:vimrc_workbench_called)
assert_equal('', Act('simple_next_diagnostic'))
assert_equal('next-diagnostic', g:vimrc_workbench_called)
assert_equal('', Act('simple_previous_diagnostic'))
assert_equal('previous-diagnostic', g:vimrc_workbench_called)
for [action, expected] in [['simple_code_lens', 'code-lens'],
    ['simple_code_lens_run', 'code-lens-run'], ['simple_inlay_hints', 'inlay-hints']]
  assert_equal('', Act(action))
  assert_equal(expected, g:vimrc_workbench_called)
endfor
assert_equal('', Act('simple_rename'))
assert_equal('rename-prompt', g:vimrc_workbench_called)
assert_match('Unknown', Act("simple_files | let g:workbench_injected = 1"))
assert_match('Unknown', Act("simple_files\nqall!"))
assert_false(exists('g:workbench_injected'))

setlocal readonly
for entry in NAVIGATION
  assert_equal('', Act(entry.id))
  assert_equal(entry.id, g:vimrc_workbench_called)
endfor
assert_match('unavailable', Act('format'))
assert_match('unavailable', Act('simple_code_lens_run'))
assert_equal('', Act('simple_code_lens'))
assert_equal('', Act('simple_inlay_hints'))
assert_true(index(g:VimrcWorkbenchCapabilities(), 'hover') >= 0)
setlocal noreadonly
setlocal nomodifiable
for entry in NAVIGATION
  assert_equal('', Act(entry.id))
endfor
assert_match('unavailable', Act('simple_code_lens_run'))
setlocal modifiable
b:vimrc_large_file = 1
assert_match('unavailable', Act('hover'))
for entry in NAVIGATION
  assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), entry.id))
  assert_match('unavailable', Act(entry.id))
endfor
for action in ['simple_code_lens', 'simple_code_lens_run', 'simple_inlay_hints']
  assert_match('unavailable', Act(action), 'large files do not start decoration work')
endfor
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_files') >= 0)
assert_true(g:VimrcWorkbenchState().large_file)
b:vimrc_large_file = 0
setlocal filetype=markdown
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_markdown_preview') >= 0)
assert_equal('', Act('simple_markdown_preview'))
assert_equal('markdown', g:vimrc_workbench_called)

# Use the provider's exact filetype policy, including user overrides, without
# autoloading it merely to populate the native palette.
for filetype in ['markdown.pandoc', 'pandoc', 'rmd', 'vimwiki', 'ghmarkdown']
  &l:filetype = filetype
  assert_equal('', Act('simple_markdown_preview'), filetype)
endfor
setlocal filetype=markdown.extra
assert_match('unavailable', Act('simple_markdown_preview'))
g:simplemarkdown_filetypes = ['quarto', 7]
setlocal filetype=quarto
assert_equal('', Act('simple_markdown_preview'))
setlocal filetype=markdown
assert_match('unavailable', Act('simple_markdown_preview'), 'custom filetypes replace the defaults')
g:simplemarkdown_filetypes = []
assert_match('unavailable', Act('simple_markdown_preview'), 'an explicit empty list stays empty')
g:simplemarkdown_filetypes = 'invalid'
assert_equal('', Act('simple_markdown_preview'), 'invalid options fall back like SimpleMarkdown')
unlet g:simplemarkdown_filetypes
split
enew
file remote:///docs/notes.QMD
setlocal buftype=acwrite filetype=
assert_equal('', Act('simple_markdown_preview'), 'untyped remote Markdown uses its extension')
setlocal filetype=text
assert_match('unavailable', Act('simple_markdown_preview'), 'an assigned filetype owns recognition')
close!
setlocal filetype=markdown

# User opt-outs are authoritative, including Boolean values and re-source.
g:simplewhichkey_enable = false
assert_match('unavailable', Act('simple_keys'))
g:vimrc_workbench_disabled_actions = ['simple_grep', 'definition'] + mapnew(NAVIGATION, (_, entry) => entry.id)
for entry in NAVIGATION
  assert_match('unavailable', Act(entry.id))
endfor
assert_match('unavailable', Act('simple_grep'))
assert_match('unavailable', Act('definition'))
g:vimrc_workbench_enable = false
assert_equal([], g:VimrcWorkbenchCapabilities())
assert_equal({}, g:VimrcWorkbenchState())
assert_match('unavailable', Act('simple_files'))
execute 'source ' .. fnameescape(ROOT .. '/.vimrc')
assert_false(g:vimrc_workbench_enable)
assert_false(g:simplewhichkey_enable)
assert_equal(['simple_grep', 'definition'] + mapnew(NAVIGATION, (_, entry) => entry.id),
  g:vimrc_workbench_disabled_actions)
assert_equal([], g:VimrcWorkbenchCapabilities())
g:vimrc_workbench_enable = true
doautocmd BufEnter
assert_equal(PROJECT .. '/src', g:VimrcWorkbenchState().root)
assert_match('unavailable', Act('simple_grep'))
for entry in NAVIGATION
  assert_match('unavailable', Act(entry.id), 'reload preserves individual opt-outs')
endfor
g:vimrc_workbench_disabled_actions = ['simple_grep', 'definition']
for entry in NAVIGATION
  assert_equal('', Act(entry.id), 'actions recover when opt-outs are removed')
endfor
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_files') >= 0)

# Context follows the active split instead of leaking another buffer's Git
# or diagnostic summary. Repeated sourcing leaves exactly one event owner.
split
enew
assert_equal('', g:VimrcWorkbenchState().git.head)
assert_equal(0, g:VimrcWorkbenchState().diagnostics.error)
close
assert_equal(source_window, win_getid())
assert_equal(source_buffer, bufnr())
var autocommands = execute('autocmd vimrc_workbench')
execute 'source ' .. fnameescape(ROOT .. '/.vimrc')
assert_equal(autocommands, execute('autocmd vimrc_workbench'))

# The inspectable fallback works in ordinary Vim with plugins absent. Opening
# it twice reuses its owned scratch window and preserves unsaved source text.
setline(1, 'unsaved work')
var source_text = getline(1, '$')
setreg('"', 'untouched-register')
var windows_before = winnr('$')
assert_equal('', Run('VimrcWorkbench'))
assert_equal(windows_before + 1, winnr('$'))
assert_true(get(b:, 'vimrc_workbench_report', false))
assert_equal('nofile', &buftype)
assert_false(&modifiable)
assert_false(&modified)
assert_false(&swapfile)
assert_false(&buflisted)
for action in ['simple_code_lens', 'simple_code_lens_run', 'simple_inlay_hints']
  assert_match('unavailable', Act(action), 'scratch reports never target source decorations')
endfor
for entry in NAVIGATION
  assert_match('unavailable', Act(entry.id), 'scratch reports never target source navigation')
endfor
assert_match('unavailable', Act('simple_tree_reveal'))
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_terminal_toggle') >= 0)
assert_equal('', Act('simple_tree_toggle'))
assert_equal('tree-local', g:vimrc_workbench_called)
assert_match('ordinary Vim / bridge disconnected', join(getline(1, '$'), "\n"))
assert_match('feature/中文 next', join(getline(1, '$'), "\n"))
assert_equal('', Run('VimrcWorkbench'))
assert_equal(windows_before + 1, winnr('$'))
close
assert_equal(source_window, win_getid())
assert_equal(source_text, getline(1, '$'))
assert_true(&modified)
assert_equal('untouched-register', getreg('"'))

# Cancelling from a right-hand split should restore that exact window.
rightbelow vsplit
var right = win_getid()
assert_equal('', Run('VimrcWorkbench'))
feedkeys('q', 'xt')
assert_equal(right, win_getid())
assert_equal(source_text, getline(1, '$'))
close
assert_equal(source_window, win_getid())

# Reports must not steal focus or overwrite another tab's action source.
assert_equal('', Run('VimrcWorkbench'))
var first_report = win_getid()
tabnew
var second_source = win_getid()
var second_tab = tabpagenr()
assert_equal('', Run('VimrcWorkbench'))
assert_equal(second_tab, tabpagenr())
assert_notequal(first_report, win_getid())
feedkeys('%', 'xt')
assert_equal(second_source, win_getid())
tabclose
assert_equal(first_report, win_getid())
assert_equal(source_window, b:vimrc_workbench_source)
feedkeys('q', 'xt')
assert_equal(source_window, win_getid())

# Protocol 6 alone cannot promise after-line text: it was first used for
# popups. Only an authenticated bridge's explicit feature flag claims it.
g:jterm_vim9_render_protocol = 6
g:jterm_vim9_connected = true
assert_equal('', Run('VimrcWorkbench'))
assert_match('Virtual text: Vim compatibility view', join(getline(1, '$'), "\n"))
assert_notmatch('Native results:', join(getline(1, '$'), "\n"))
assert_match('% Buffers', getline(2))
feedkeys('%', 'xt')
assert_equal('buffers', g:vimrc_workbench_called)
assert_equal(source_window, win_getid())
assert_equal(source_text, getline(1, '$'))
assert_false(get(maparg('%', 'n', 0, 1), 'buffer', false))

g:jterm_vim9_quick_results = 1
g:jterm_vim9_file_results = true
g:jterm_vim9_popup_keys = true
assert_equal('', Run('VimrcWorkbench'))
assert_match('Native results: Ctrl+Shift+P  %name', getline(3))
assert_match('Ctrl+Enter preview', getline(3))
assert_match('Space vf  ·  native picker', join(getline(1, '$'), "\n"))
assert_match(b:vimrc_workbench_rows[0], getline(b:vimrc_workbench_first))
close
unlet g:jterm_vim9_file_results g:jterm_vim9_popup_keys
g:vimrc_workbench_disabled_actions = ['simple_grep', 'definition', 'simple_buffers']
assert_equal('', Run('VimrcWorkbench'))
assert_notmatch('% Buffers', getline(2))
assert_notmatch('%name', getline(3))
feedkeys('%', 'xt')
assert_true(get(b:, 'vimrc_workbench_report', false))
close
g:vimrc_workbench_disabled_actions = ['simple_grep', 'definition', 'simple_quick_open']
assert_equal('', Run('VimrcWorkbench'))
assert_notmatch('Native results:', join(getline(1, '$'), "\n"))
close
g:vimrc_workbench_disabled_actions = ['simple_grep', 'definition']
g:simpleremote_workspace = {kind: 'ssh', target: 'server', root: '/src'}
g:simpleremote_status = 'connected'
assert_equal('', Run('VimrcWorkbench'))
assert_notmatch('Native results:', join(getline(1, '$'), "\n"))
close
unlet g:simpleremote_workspace g:simpleremote_status
g:jterm_vim9_virtual_text_after = true
assert_equal('', Run('VimrcWorkbench'))
assert_match('Virtual text: native after-line CodeLens and diagnostics',
  join(getline(1, '$'), "\n"))
close
# After-line support does not imply inline support. Each capability is
# advertised by the authenticated bridge and must disappear on disconnect.
assert_equal('', Run('VimrcWorkbench'))
assert_match('Inline hints: Vim compatibility view', join(getline(1, '$'), "\n"))
close
g:jterm_vim9_virtual_text_inline = true
assert_equal('', Run('VimrcWorkbench'))
assert_match('Inline hints: native single-line hints in nowrap views; complex layouts use Vim compatibility',
  join(getline(1, '$'), "\n"))
assert_match('Toggle inline type and parameter hints', join(getline(1, '$'), "\n"))
close
assert_equal('', Run('VimrcWorkbench'))
assert_match('Soft wrap: nowrap native view; this host predates native wrapped rows',
  join(getline(1, '$'), "\n"))
close
g:jterm_vim9_render_protocol = 9
assert_equal('', Run('VimrcWorkbench'))
assert_match('Soft wrap: native wrapped rows with smoothscroll', join(getline(1, '$'), "\n"))
close
g:jterm_vim9_render_protocol = 6
g:jterm_vim9_virtual_text_inline = 'untrusted value'
assert_equal('', Run('VimrcWorkbench'))
assert_match('Inline hints: Vim compatibility view', join(getline(1, '$'), "\n"))
close
g:jterm_vim9_virtual_text_inline = true
g:jterm_vim9_connected = false
assert_equal('', Run('VimrcWorkbench'))
assert_match('Virtual text: Vim compatibility view', join(getline(1, '$'), "\n"))
assert_match('Inline hints: Vim compatibility view', join(getline(1, '$'), "\n"))
assert_match('Soft wrap: Vim view', join(getline(1, '$'), "\n"))
assert_notmatch('Native results:', join(getline(1, '$'), "\n"))
close
unlet g:jterm_vim9_quick_results
unlet g:jterm_vim9_render_protocol g:jterm_vim9_virtual_text_after g:jterm_vim9_virtual_text_inline

# Saved-hunk operations and service controls use the same live guards in
# ordinary Vim as in the native palette, including late provider installation.
command! SimpleGitHunkNext call Called('hunk-next')
command! SimpleGitHunkStage call Called('hunk-stage')
command! SimpleGitHunkUndo call Called('hunk-undo')
command! SimpleCC call Called('lsp-status')
command! PlugStatus call Called('plugin-status')
command! PlugUpdate call Called('plugin-update')
command! PlugStop call Called('plugin-stop')
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_plugin_update') >= 0)
assert_false(g:VimrcWorkbenchState().plugins.known, 'old plugin must not invent idle progress')
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_plugin_stop') < 0)
b:simplegit_status_dict = {changed: 1}
setlocal modifiable noreadonly nomodified
assert_equal('', Act('simple_git_next_hunk'))
assert_equal('hunk-next', g:vimrc_workbench_called)
assert_equal('', Act('simple_git_stage_hunk'))
setlocal modified
assert_match('unavailable', Act('simple_git_stage_hunk'))
assert_equal('', Act('simple_git_next_hunk'))
setlocal nomodified readonly
assert_match('unavailable', Act('simple_git_undo_hunk'))
assert_equal('', Act('simple_lsp_status'))
setlocal noreadonly

delete(PROJECT, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
