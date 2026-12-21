vim9script

var load_started = reltime()
g:vimrc_load_timings = []

# Vim 9.1 is the common baseline for this configuration and the simple*
# workbench.  Stop before loading modules that use newer options.
if v:version < 901
  echoerr '[vimrc] Vim 9.1 or newer is required'
  finish
endif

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
  echoerr '[vimrc] HOME must resolve to an existing, non-root directory'
  finish
endif

const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h')
const LOCAL_BEFORE = HOME_DIR .. '/.vimrc.before'
const LOCAL_AFTER = HOME_DIR .. '/.vimrc.local'
g:vimrc_root = ROOT

# Settings that must exist before plugins are sourced belong here.  This makes
# plugin options, the plugin directory and even leader keys genuinely
# overridable without editing the tracked vimrc.
if filereadable(LOCAL_BEFORE)
  execute 'source ' .. fnameescape(LOCAL_BEFORE)
endif

# Close the picker while its filter and pending refresh still belong to the
# current script. Re-sourcing a Vim9 script discards script-local state.
if exists('*g:VimrcCloseProblems')
  execute 'call g:VimrcCloseProblems()'
endif
if exists('*g:VimrcClosePeek')
  execute 'call g:VimrcClosePeek()'
endif
if exists('*g:VimrcCancelRename')
  execute 'call g:VimrcCancelRename()'
endif
if exists('*g:VimrcCancelDocument')
  execute 'call g:VimrcCancelDocument()'
endif
if exists('*g:VimrcCloseMerge')
  execute 'call g:VimrcCloseMerge()'
endif
if exists('*g:VimrcCancelReplace')
  execute 'call g:VimrcCancelReplace()'
endif
if exists('*g:VimrcCloseChanges')
  execute 'call g:VimrcCloseChanges()'
endif
if exists('*g:VimrcCloseTimeline')
  execute 'call g:VimrcCloseTimeline()'
endif
if exists('*g:VimrcCloseGitReview')
  execute 'call g:VimrcCloseGitReview()'
endif

if !exists('g:mapleader')
  g:mapleader = ' '
endif
if !exists('g:maplocalleader')
  g:maplocalleader = ','
endif

const DEFAULT_PLUGIN_HOME = HOME_DIR .. '/.vim/plugged'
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

for module in [
  'lib.vim',
  'core.vim',
  'bootstrap.vim',
  'plughelp.vim',
  'plugins.vim',
  'behavior.vim',
  'compat.vim',
  'health.vim',
  'workflow.vim',
  'results.vim',
  'buffers.vim',
  'save.vim',
  'selected_save.vim',
  'diskdiff.vim',
  'compare.vim',
  'git_status.vim',
  'git_diff.vim',
  'git_review.vim',
  'search.vim',
  'replace_scan.vim',
  'replace_edit.vim',
  'replace.vim',
  'changes.vim',
  'remote.vim',
  'workbench.vim',
  'tasks.vim',
  'source_preview.vim',
  'problems.vim',
  'todos.vim',
  'peek_request.vim',
  'format_request.vim',
  'fix_request.vim',
  'peek_target.vim',
  'peek.vim',
  'rename_plan.vim',
  'rename_preview.vim',
  'hunk_plan.vim',
  'hunk_review.vim',
  'document_preview.vim',
  'merge_plan.vim',
  'merge.vim',
  'restore_git.vim',
  'restore.vim',
  'timeline_git.vim',
  'timeline_undo.vim',
  'timeline.vim',
  'palette.vim',
  'quick_open.vim',
  'mappings.vim',
  'update.vim',
]
  var module_started = reltime()
  # bootstrap.vim owns live job/timer callbacks.  Re-sourcing that Vim9 script
  # would delete functions still on a callback stack, so reload only its
  # autocmd wiring once the controller has been initialized.  remote.vim has
  # the same ownership rule for transport callbacks; its autocmd function also
  # makes a reload disconnect deliberately instead of orphaning the old job.
  if module ==# 'bootstrap.vim'
        && exists('*g:VimrcConfigureSimplePlugBootstrap') == 1
    execute 'call g:VimrcConfigureSimplePlugBootstrap()'
  elseif module ==# 'remote.vim'
        && exists('*g:VimrcConfigureRemote') == 1
    execute 'call g:VimrcConfigureRemote()'
  elseif module ==# 'search.vim'
        && exists('*g:VimrcConfigureSearch') == 1
    execute 'call g:VimrcConfigureSearch()'
  elseif module ==# 'replace_scan.vim'
        && exists('*g:VimrcConfigureReplaceScan') == 1
    execute 'call g:VimrcConfigureReplaceScan()'
  elseif module ==# 'todos.vim'
        && exists('*g:VimrcConfigureTodos') == 1
    execute 'call g:VimrcConfigureTodos()'
  elseif module ==# 'tasks.vim'
        && exists('*g:VimrcConfigureTasks') == 1
    execute 'call g:VimrcConfigureTasks()'
  elseif module ==# 'peek_request.vim'
        && exists('*g:VimrcConfigurePeekRequest') == 1
    execute 'call g:VimrcConfigurePeekRequest()'
  elseif module ==# 'format_request.vim'
        && exists('*g:VimrcConfigureFormatRequest') == 1
    execute 'call g:VimrcConfigureFormatRequest()'
  elseif module ==# 'fix_request.vim'
        && exists('*g:VimrcConfigureFixRequest') == 1
    execute 'call g:VimrcConfigureFixRequest()'
  elseif module ==# 'git_status.vim'
        && exists('*g:VimrcConfigureGitScan') == 1
    execute 'call g:VimrcConfigureGitScan()'
  elseif module ==# 'git_diff.vim'
        && exists('*g:VimrcConfigureGitDiff') == 1
    execute 'call g:VimrcConfigureGitDiff()'
  elseif module ==# 'restore_git.vim'
        && exists('*g:VimrcConfigureRestoreGit') == 1
    execute 'call g:VimrcConfigureRestoreGit()'
  elseif module ==# 'timeline_git.vim'
        && exists('*g:VimrcConfigureTimelineGit') == 1
    execute 'call g:VimrcConfigureTimelineGit()'
  elseif module ==# 'update.vim'
        && exists('*g:VimrcConfigureUpdates') == 1
    execute 'call g:VimrcConfigureUpdates()'
  else
    execute 'source ' .. fnameescape(ROOT .. '/config/' .. module)
  endif
  add(g:vimrc_load_timings, {
    module: module,
    ms: reltimefloat(reltime(module_started)) * 1000.0,
  })
endfor

# Host-specific settings stay outside version control and intentionally run
# after the shared defaults.
if filereadable(LOCAL_AFTER)
  execute 'source ' .. fnameescape(LOCAL_AFTER)
  g:VimrcCheckLocalMappings()
endif

g:vimrc_load_ms = reltimefloat(reltime(load_started)) * 1000.0
