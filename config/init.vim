vim9script

var load_started = reltime()
g:vimrc_load_timings = []

# Resolve an absolute path to its canonical form without a trailing slash.
# Relative, empty, and root paths all collapse to '' so callers can fall back.
def NormalizePath(path: string): string
  if empty(path) || path !~# '^/'
    return ''
  endif
  return substitute(
    resolve(fnamemodify(path, ':p')),
    '[\/\\]\+$',
    '',
    '')
enddef

const HOME_DIR = NormalizePath($HOME)
if empty(HOME_DIR) || !isdirectory(HOME_DIR)
  echoerr '[JVide] HOME must resolve to an existing, non-root directory'
  finish
endif

const ROOT = g:jvide_root
const LOCAL_BEFORE = HOME_DIR .. '/.vimrc.before'
const LOCAL_AFTER = HOME_DIR .. '/.vimrc.local'

# Settings that must exist before plugins are sourced belong here.  This makes
# plugin options, the plugin directory and even leader keys genuinely
# overridable without editing the tracked vimrc.
if filereadable(LOCAL_BEFORE)
  execute 'source ' .. fnameescape(LOCAL_BEFORE)
endif

if !exists('g:mapleader')
  g:mapleader = ' '
endif
if !exists('g:maplocalleader')
  g:maplocalleader = ','
endif

# Only extra packages live here. Keep :PlugClean away from legacy checkouts.
const DEFAULT_PLUGIN_HOME = HOME_DIR .. '/.vim/jvide-plugins'
const STATE_CANDIDATE = NormalizePath($XDG_STATE_HOME)
const CONFIG_CANDIDATE = NormalizePath($XDG_CONFIG_HOME)
const PLUGIN_CANDIDATE = NormalizePath(
      get(g:, 'vimrc_plugin_home', DEFAULT_PLUGIN_HOME))
const STATE_HOME = empty(STATE_CANDIDATE)
      \ ? HOME_DIR .. '/.local/state'
      \ : STATE_CANDIDATE
const CONFIG_HOME = empty(CONFIG_CANDIDATE)
      \ ? HOME_DIR .. '/.config'
      \ : CONFIG_CANDIDATE
const PLUGIN_HOME = empty(PLUGIN_CANDIDATE)
      \ ? DEFAULT_PLUGIN_HOME
      \ : PLUGIN_CANDIDATE
const VIM_STATE = STATE_HOME .. '/vim'

g:vimrc_plugin_home = PLUGIN_HOME
g:vimrc_plugins_ready = 0
# Shared with SimpleFinder and :VimrcRoot so both walk the same markers.
if !exists('g:vimrc_root_markers')
  g:vimrc_root_markers = [
    '.git',
    '.hg',
    '.svn',
    'Cargo.toml',
    'go.mod',
    'pyproject.toml',
    'package.json',
    'Project.toml',
    'Makefile',
    'CMakeLists.txt',
    'compile_commands.json',
  ]
endif
g:vimrc_context = {
  root: ROOT,
  runtime: ROOT .. '/runtime',
  state_home: STATE_HOME,
  config_home: CONFIG_HOME,
  vim_state: VIM_STATE,
  undo_dir: VIM_STATE .. '/undo',
  swap_dir: VIM_STATE .. '/swap',
  backup_dir: VIM_STATE .. '/backup',
  session_dir: VIM_STATE .. '/session',
  simplecc_user_config: CONFIG_HOME .. '/simplecc/simplecc.json',
  plugin_home: PLUGIN_HOME,
  local_before: LOCAL_BEFORE,
  local_after: LOCAL_AFTER,
  plugins_enabled: !get(g:, 'vimrc_skip_plugins', 0)
        \ && $VIMRC_SKIP_PLUGINS !=# '1',
  plugins_ready: false,
}

# Close transient UI before replacing its script-local callbacks.
for cleanup in [
  'JVideStopColors',
  'VimrcCloseFileItems', 'VimrcCloseProblems', 'VimrcClosePeek', 'JVideCloseCalls', 'VimrcCancelRename',
  'VimrcCancelDocument', 'VimrcCloseMerge', 'VimrcCancelReplace',
  'VimrcCloseChanges', 'VimrcCloseTimeline', 'VimrcCloseGitReview',
]
  if exists('*g:' .. cleanup)
    execute 'call g:' .. cleanup .. '()'
  endif
endfor

# Each stateful controller owns its jobs and timers across reloads. Keep
# reconfiguration next to the load order so neither can drift independently.
def Load(module: string, configure: string = '')
  var started = reltime()
  if !empty(configure) && exists('*g:' .. configure)
    execute 'call g:' .. configure .. '()'
  else
    execute 'source ' .. fnameescape(ROOT .. '/config/' .. module)
  endif
  add(g:vimrc_load_timings, {
    module: module,
    ms: reltimefloat(reltime(started)) * 1000.0,
  })
enddef

Load('core/lib.vim')
Load('core/core.vim')
Load('core/plugins.vim')
Load('core/native.vim')
Load('core/terminal_host.vim')
Load('core/behavior.vim')
Load('core/colors.vim')
Load('core/compat.vim')
Load('core/workflow.vim')
Load('system/health.vim')

Load('buffers/buffers.vim')
if has('ttyin') && has('ttyout') && has('popupwin') && !has('gui_running')
    && !has('gui_starting') && !g:VimrcNativeIde()
  Load('buffers/preview_text.vim')
  Load('buffers/preview_popup.vim')
  Load('buffers/file_picker.vim')
endif
Load('buffers/save.vim')
Load('buffers/selected_save.vim')
Load('buffers/diskdiff.vim')
Load('buffers/compare.vim')

Load('git/git_status.vim', 'VimrcConfigureGitScan')
Load('git/git_diff.vim', 'VimrcConfigureGitDiff')
Load('git/git_review.vim')
Load('search/results.vim')
Load('search/search.vim', 'VimrcConfigureSearch')
Load('search/replace_scan.vim', 'VimrcConfigureReplaceScan')
Load('search/replace_edit.vim')
Load('search/replace.vim')
Load('buffers/changes.vim')

Load('workbench/remote.vim')
Load('workbench/workbench.vim')
Load('tasks/tasks.vim', 'VimrcConfigureTasks')
Load('debug/debug.vim', 'JVideConfigureDebug')
Load('workbench/source_preview.vim')
Load('search/todos.vim', 'VimrcConfigureTodos')

Load('lsp/problems.vim')
Load('lsp/peek_request.vim', 'VimrcConfigurePeekRequest')
Load('lsp/format_request.vim', 'VimrcConfigureFormatRequest')
Load('lsp/fix_request.vim', 'VimrcConfigureFixRequest')
Load('lsp/peek_target.vim')
Load('lsp/call_target.vim')
Load('lsp/peek_text.vim', 'VimrcConfigurePeekText')
Load('lsp/peek.vim')
Load('lsp/calls.vim')
Load('lsp/rename_plan.vim')
Load('lsp/rename_preview.vim')
Load('lsp/hunk_plan.vim')
Load('lsp/hunk_review.vim')
Load('lsp/document_preview.vim')

Load('git/merge_plan.vim')
Load('git/merge.vim')
Load('git/restore_git.vim', 'VimrcConfigureRestoreGit')
Load('git/restore.vim')
Load('git/timeline_git.vim', 'VimrcConfigureTimelineGit')
Load('git/timeline_undo.vim')
Load('git/timeline.vim')

Load('workbench/palette.vim')
Load('workbench/file_items.vim')
Load('workbench/quick_open.vim')
Load('workbench/inspector.vim', 'VimrcConfigureInspector')
Load('workbench/mappings.vim')
Load('system/build.vim', 'JVideConfigureBuild')
Load('system/update.vim', 'VimrcConfigureUpdates')

# Host-specific settings stay outside version control and intentionally run
# after the shared defaults.
if filereadable(LOCAL_AFTER)
  execute 'source ' .. fnameescape(LOCAL_AFTER)
  g:VimrcCheckLocalMappings()
endif

g:vimrc_load_ms = reltimefloat(reltime(load_started)) * 1000.0
