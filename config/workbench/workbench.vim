vim9script

import './catalog.vim' as Catalog

var roots: dict<dict<string>> = {}

def Flag(name: string, fallback: bool = true): bool
  var value = get(g:, name, fallback)
  if type(value) == v:t_bool
    return value
  endif
  return type(value) == v:t_number ? value != 0 : fallback
enddef

def BoundedString(value: any, limit: number): string
  if type(value) != v:t_string
    return ''
  endif
  # Metadata is plain text. Strip terminal/control bytes before it reaches a
  # GUI label or a scratch report; preserve Unicode and ordinary punctuation.
  return substitute(strcharpart(value, 0, limit), '[[:cntrl:]]', ' ', 'g')
enddef

def Count(value: any): number
  return type(value) == v:t_number ? min([1000000, max([0, value])]) : 0
enddef

def Dictionary(value: any): dict<any>
  return type(value) == v:t_dict ? value : {}
enddef

def Boolean(value: any): bool
  return type(value) == v:t_bool ? value : type(value) == v:t_number && value != 0
enddef

# Optional providers expose cached data; checking for an already defined
# function is essential here. Reading a GUI snapshot must never autoload a
# plugin, start a daemon, inspect checkouts, or create a progress window.
def Cached(name: string, args: list<any> = []): any
  if exists('*' .. name)
    try
      return call(name, args)
    catch
      return {}
    endtry
  endif
  return {}
enddef

def PluginState(): dict<any>
  var cached = Dictionary(Cached('simpleplug#WorkbenchState'))
  var known = Boolean(get(cached, 'known', false))
  return {
    available: exists(':PlugStatus') == 2,
    known: known,
    running: known && Boolean(get(cached, 'running', false)),
    operation: known ? BoundedString(get(cached, 'operation', ''), 32) : '',
    total: known ? Count(get(cached, 'total', 0)) : 0,
    completed: known ? Count(get(cached, 'completed', 0)) : 0,
    installed: known ? Count(get(cached, 'installed', 0)) : 0,
    updated: known ? Count(get(cached, 'updated', 0)) : 0,
    errors: known ? Count(get(cached, 'errors', 0)) : 0,
  }
enddef

def TreeVisible(): bool
  for buf in tabpagebuflist()
    if getbufvar(buf, '&filetype') ==# 'simpletree'
      return true
    endif
  endfor
  return false
enddef

def CachedHunks(): bool
  var git = Dictionary(get(b:, 'simplegit_status_dict', {}))
  return Count(get(git, 'added', 0)) + Count(get(git, 'changed', 0))
    + Count(get(git, 'removed', 0)) > 0
enddef

def FileBuffer(): bool
  return (&buftype ==# '' || &buftype ==# 'acwrite')
        && &filetype !~# '^\%(startify\|simple\|vimrcreport\)'
enddef

# Match SimpleMarkdown's supported filetypes without loading a plugin or
# starting its daemon while a host reads the action catalog. An explicit
# list (including []) replaces defaults, just as the provider's Setting().
def MarkdownBuffer(): bool
  if !FileBuffer()
    return false
  endif
  const defaults = ['markdown', 'markdown.pandoc', 'pandoc', 'rmd', 'vimwiki', 'ghmarkdown']
  var configured: any = get(g:, 'simplemarkdown_filetypes', defaults)
  var filetypes = type(configured) == v:t_list
    ? filter(copy(configured), (_, item) => type(item) == v:t_string) : defaults
  return index(filetypes, &filetype) >= 0
    || (&filetype ==# '' && bufname() =~? '\.\(md\|markdown\|mdown\|mkd\|mkdn\|rmd\|qmd\)$')
enddef

# Resolve only the fixed commands from this catalog; prefer the remote-aware
# wrapper when installed, which also handles ordinary local workspaces.
def ActionCommand(entry: dict<string>): string
  if !has_key(entry, 'fallback')
    return exists(':' .. entry.command) == 2 ? entry.command : ''
  endif
  var fallback = entry.fallback
  var fallback_available = exists(':' .. fallback) == 2
  if exists(':' .. entry.command) != 2
    return fallback_available ? fallback : ''
  endif
  if fallback_available
    return entry.command
  endif
  # A remote wrapper alone cannot service ordinary local buffers. Read only
  # its already-published connection state; never autoload or probe a host.
  var workspace = Dictionary(get(g:, 'simpleremote_workspace', {}))
  var status = get(g:, 'simpleremote_status', 'disconnected')
  var ready = !empty(workspace) && type(status) == v:t_string
    && !empty(status) && status !=# 'disconnected' && status !~# '^connecting '
  if !ready
    return ''
  endif
  if entry.id ==# 'simple_tree_toggle'
    return empty(get(workspace, 'local_root', '')) ? entry.command : ''
  endif
  var remote = Dictionary(get(b:, 'vimrc_remote', {}))
  var path = get(remote, 'path', '')
  return entry.id ==# 'simple_tree_reveal' && bufname() =~# '^remote://'
    && type(path) == v:t_string && !empty(path) ? entry.command : ''
enddef

def g:VimrcSourceWorkspace(number: number = bufnr()): dict<any>
  var name = bufname(number)
  if name =~# '^remote://'
    var source = Dictionary(getbufvar(number, 'vimrc_remote', {}))
    var workspace = Dictionary(get(g:, 'simpleremote_workspace', {}))
    var status = get(g:, 'simpleremote_status', '')
    var generation = get(source, 'generation', -1)
    var connection = get(workspace, 'id', -2)
    var path = get(source, 'path', '')
    var root = get(workspace, 'root', '')
    var uri = get(source, 'uri', '')
    if type(status) != v:t_string || empty(status) || status ==# 'disconnected'
        || status =~# '^connecting ' || empty(workspace)
        || type(generation) != v:t_number || generation < 0
        || type(connection) != v:t_number || generation != connection
        || type(path) != v:t_string || empty(path)
        || type(root) != v:t_string || root !~# '^/'
        || type(get(workspace, 'kind', 0)) != v:t_string || empty(workspace.kind)
        || type(get(workspace, 'target', 0)) != v:t_string || empty(workspace.target)
        || type(uri) != v:t_string || uri !=# name || name !=# 'remote://' .. path
        || (path !=# root && stridx(path, root ==# '/' ? '/' : substitute(root, '/\+$', '', '') .. '/') != 0)
      return {invalid: true}
    endif
    return workspace
  endif
  # An unproven acwrite/provider buffer is not local source evidence.
  return getbufvar(number, '&buftype') ==# '' ? {} : {invalid: true}
enddef

def TerminalRoot(): string
  return get(get(roots, string(win_getid()), {}), 'terminal', '')
enddef

def TerminalTarget(): dict<any>
  return Dictionary(Cached('simpleterminal#WorkbenchTarget',
    [TerminalRoot(), g:VimrcSourceWorkspace()]))
enddef

def LiveCode(entry: dict<string>, cache: dict<any>): bool
  if !has_key(cache, entry.feature)
    cache[entry.feature] = Boolean(Cached('simplecc#WorkbenchSupports', [entry.feature]))
  endif
  return cache[entry.feature]
enddef

# Read at most one row while building the menu. SimpleMulti checks every
# range and the exported revision again before it changes the active set.
def RestorableSelections(): bool
  var first = get(getloclist(0, {items: 0, idx: 1}), 'items', [])
  if empty(first)
    return false
  endif
  var data = Dictionary(get(first[0], 'user_data', {}))
  return Boolean(get(data, 'simplemulti', false))
    && get(data, 'winid', 0) is win_getid()
    && get(data, 'bufnr', 0) is bufnr()
    && get(data, 'changedtick', 0) is b:changedtick
enddef

def CanFollowTheme(): bool
  return exists('*g:VimrcCanFollowTerminalTheme') && g:VimrcCanFollowTerminalTheme()
enddef

def InScope(entry: dict<string>, cache: dict<any>): bool
  var scope = entry.scope
  if scope ==# 'zoom'
    return winnr('$') > 1 && empty(getcmdwintype())
  elseif scope ==# 'inspector' || scope ==# 'file-items'
    return cache.file && !&diff && g:VimrcLocalProjectSource()
      && (scope !=# 'file-items' || (has('popupwin') && exists('*sha256') && exists(':VimrcInspector') == 2))
  elseif scope ==# 'windows'
    return empty(get(g:, 'vimrc_remote_workspace', {})) && empty(get(g:, 'simpleremote_workspace', {}))
      && get(g:, 'simpleremote_status', '') !~# '^connecting '
  elseif scope ==# 'launcher'
    return has('popupwin')
  elseif scope ==# 'arguments'
    return argc() > 0 && buflisted(bufnr()) && empty(&buftype) && empty(win_gettype()) && !&previewwindow && !&diff
  elseif scope ==# 'closed-files'
    return g:VimrcDirectTerminal() && g:VimrcCanReopenBuffer() && buflisted(bufnr())
      && empty(&buftype) && empty(win_gettype()) && !&previewwindow && !&diff
  elseif scope ==# 'host-theme'
    return g:VimrcCanPickTerminal() && CanFollowTheme()
  elseif scope ==# 'host-shell'
    return g:VimrcCanPickTerminal()
  elseif scope ==# 'host-location'
    return g:VimrcCanCopyLocation()
  elseif scope ==# 'host-sessions'
    return g:VimrcHasLocalSessions()
  elseif scope ==# 'keys'
    return Flag('simplewhichkey_enable')
  elseif scope ==# 'local-project' || scope ==# 'bookmarks' || scope ==# 'todos'
    if !has_key(cache, 'local_project')
      cache.local_project = cache.file && g:VimrcLocalProjectSource()
    endif
    return cache.local_project && (scope !=# 'bookmarks' || has('signs'))
      && (scope !=# 'todos' || has('popupwin'))
  elseif stridx(scope, 'compare-') == 0
    if !has_key(cache, 'compare')
      cache.compare = g:VimrcCompareState()
    endif
    return cache.compare[strpart(scope, strlen('compare-'))]
  elseif scope ==# 'problems'
    return cache.file && has('popupwin') && exists('*simplecc#DiagnosticSnapshot')
      && !get(g:VimrcSourceWorkspace(), 'invalid', false)
  elseif scope ==# 'peek-text'
    return cache.file && has('popupwin') && g:VimrcLocalProjectSource()
  elseif scope ==# 'resume-peek'
    return cache.file && has('popupwin') && exists('*g:VimrcCanResumePeek')
      && g:VimrcCanResumePeek(g:VimrcCachedRoot())
  elseif scope ==# 'peek'
    return cache.file && g:VimrcCanPeek()
  elseif scope ==# 'rename-preview'
    return cache.file && g:VimrcCanRenamePreview()
  elseif stridx(scope, 'document-') == 0
    return cache.file && g:VimrcCanDocumentPreview(strpart(scope, strlen('document-')))
  elseif scope ==# 'git-local' || scope ==# 'git-compare'
    if scope ==# 'git-compare' && (!has('diff') || !has('job') || index(['', 'utf-8'], &fileencoding) < 0)
      return false
    endif
    var state = get(roots, string(win_getid()), {})
    return cache.file && g:VimrcLocalProjectSource() && !empty(get(state, 'git', ''))
      && get(state, 'existing', '') ==# expand('%:p')
  elseif scope ==# 'git-grep'
    return cache.file && g:VimrcLocalProjectSource(false)
      && !empty(get(get(roots, string(win_getid()), {}), 'git', ''))
  elseif scope ==# 'git-review'
    return g:VimrcCanReviewGit(get(get(roots, string(win_getid()), {}), 'git', ''))
  elseif scope ==# 'merge'
    return g:VimrcCanMerge() && (g:VimrcConflictSelected()
      || get(get(roots, string(win_getid()), {}), 'existing', '') ==# expand('%:p'))
  elseif scope ==# 'timeline' || scope ==# 'timeline-undo'
    return g:VimrcCanTimeline(scope ==# 'timeline-undo')
  elseif stridx(scope, 'restore-') == 0
    var kind = strpart(scope, strlen('restore-'))
    var entryRoot = get(roots, string(win_getid()), {})
    return !empty(get(entryRoot, 'existing', '')) && entryRoot.existing ==# expand('%:p')
      && (kind ==# 'disk' || !empty(get(entryRoot, 'git', ''))) && g:VimrcCanRestore(kind)
  elseif stridx(scope, 'replace-') == 0
    if !has_key(cache, 'replace')
      cache.replace = g:VimrcReplaceState()
    endif
    return cache.replace[strpart(scope, strlen('replace-'))]
  elseif stridx(scope, 'changes-') == 0
    if !has_key(cache, 'changes')
      cache.changes = g:VimrcChangesState()
    endif
    return cache.changes[strpart(scope, strlen('changes-'))]
  elseif stridx(scope, 'debug-') == 0
    if !has_key(cache, 'debug')
      cache.debug = g:JVideDebugActions()
    endif
    return get(cache.debug, strpart(scope, 6), false)
  elseif scope ==# 'test-setup'
    return cache.file && g:VimrcCanSetupTests()
  elseif stridx(scope, 'test-') == 0
    if !has_key(cache, 'tests')
      cache.tests = g:VimrcTestState()
    endif
    return get(cache.tests, strpart(scope, 5), false)
  elseif stridx(scope, 'task-') == 0
    if !has_key(cache, 'task')
      cache.task = g:VimrcTaskState()
    endif
    if scope ==# 'task-log'
      return cache.task.has_log
    elseif scope ==# 'task-history'
      return cache.task.has_history
    elseif scope ==# 'task-results'
      return cache.task.can_export
    elseif scope ==# 'task-failed'
      return !cache.task.running && get(cache.task, 'can_rerun_failed', false)
    elseif scope ==# 'task-stop'
      # The explicit :VimrcTaskStop command remains global.
      return get(cache.task, 'can_stop', false)
    endif
    return !cache.task.running && (scope ==# 'task-rerun' ? cache.task.can_rerun : cache.task.configured)
  elseif scope ==# 'marked'
    return Count(Cached('simpletree#MarkedCount')) > 0
  elseif scope ==# 'tree-cursor'
    return &filetype ==# 'simpletree'
  elseif scope ==# 'editorconfig-all'
    return Flag('simpleeditorconfig_enable')
  elseif scope ==# 'connected'
    var status = get(g:, 'simpleremote_status', '')
    return type(status) == v:t_string && !empty(status)
      && status !=# 'disconnected' && status !~# '^connecting '
      && !empty(Dictionary(get(g:, 'simpleremote_workspace', {})))
  elseif scope ==# 'remote-picker'
    return exists('*g:SimpleRemoteOpenWorkspace')
      && (exists('*g:SimpleRemoteRecentWorkspaces') || exists('*g:SimpleRemoteProfiles'))
  elseif scope ==# 'qf-history'
    return get(getqflist({nr: '$'}), 'nr', 0) > 0
  elseif scope ==# 'll-history'
    return get(getloclist(0, {nr: '$'}), 'nr', 0) > 0
  elseif scope ==# 'qf-source' || scope ==# 'll-source'
    return g:VimrcHasResultSource(scope ==# 'll-source')
  elseif scope ==# 'qf-delta'
    return get(getqflist({nr: 0}), 'nr', 0) > 1
  elseif scope ==# 'll-delta'
    return get(getloclist(0, {nr: 0}), 'nr', 0) > 1
  elseif scope ==# 'quickfix'
    return get(getqflist({size: 0}), 'size', 0) > 0
  elseif scope ==# 'loclist'
    return get(getloclist(0, {size: 0}), 'size', 0) > 0
  elseif scope ==# 'tree'
    return TreeVisible()
  elseif scope ==# 'tree-quickfix' || scope ==# 'tree-locations'
    return get(scope ==# 'tree-quickfix' ? getqflist({size: 0}) : getloclist(0, {size: 0}), 'size', 0) > 0 && TreeVisible()
  elseif scope ==# 'tree-git'
    # SimpleTree checks the Git executable and root on explicit invocation.
    return has('job') && has('channel') && bufname() !~# '^\a[[:alnum:]+.-]*://'
      && TreeVisible() && empty(get(g:, 'simpleremote_workspace', {}))
      && empty(get(g:, 'vimrc_remote_workspace', {})) && g:VimrcProjectBuffer(bufnr())
      && get(g:, 'simpleremote_status', '') !~# '^connecting '
  elseif scope ==# 'tree-filtered'
    return TreeVisible() && (!empty(Cached('simpletree#FilterSource'))
      || Boolean(Cached('simpletree#GitFilterPending')))
  elseif scope ==# 'terminal-project'
    return Boolean(Cached('simpleterminal#HasProject', [TerminalRoot(), g:VimrcSourceWorkspace()]))
  elseif scope ==# 'plugin-retry'
    return Boolean(Cached('simpleplug#CanRetry'))
  elseif scope ==# 'plugin-failures'
    return Count(Cached('simpleplug#FailureCount')) > 0
  elseif scope ==# 'clipboard'
    return exists(':SimpleCopyYank') == 2 || exists('*simpleclipboard#CopyText')
  elseif scope ==# 'minimap-nav'
    return Boolean(Cached('simpleminimap#CanMoveMarker'))
  elseif scope ==# 'plugin-running' || scope ==# 'plugin-idle'
    if !has_key(cache, 'plugins')
      cache.plugins = PluginState()
    endif
    # Older managers guard concurrency themselves. Stop requires positive
    # evidence of a running job.
    return scope ==# 'plugin-running' ? cache.plugins.running : !cache.plugins.running
  elseif scope ==# 'preview-running'
    var preview = Dictionary(Cached('simplepreview#Status'))
    return BoundedString(get(preview, 'state', ''), 16) ==# 'running'
      || Boolean(get(preview, 'restart_pending', false))
  elseif scope ==# 'media-running' || scope ==# 'image' || scope ==# 'video'
    if !has_key(cache, 'media')
      var media = Dictionary(Cached('simplepreview_media#Status'))
      cache.media = BoundedString(get(media, 'state', 'idle'), 16)
    endif
    if scope ==# 'media-running'
      return cache.media ==# 'running'
    endif
    # SimplePreview checks the real path and player only on explicit launch.
    if !cache.file || &buftype !=# '' || &modified || bufname() =~# '^\a[[:alnum:]+.-]*://'
          || index(['idle', 'exited', 'failed'], cache.media) < 0
      return false
    endif
    return scope ==# 'image' ? bufname() =~? '\.\(png\|jpe\?g\|webp\|bmp\)$'
          : bufname() =~? '\.\(mp4\|m4v\|mov\|mkv\|webm\|avi\)$'
  endif

  if !cache.file
    return false
  endif
  if scope ==# 'file'
    return !empty(bufname())
  elseif scope ==# 'remote-loading' || scope ==# 'remote-clean'
    if bufname() !~# '^remote://' || get(g:VimrcSourceWorkspace(), 'invalid', false)
      return false
    endif
    var pending = Dictionary(get(b:, 'vimrc_remote_read', {}))
    return scope ==# 'remote-loading' ? Boolean(get(pending, 'reload', false))
      : empty(pending) && !&modified && &buftype ==# 'acwrite' && &modifiable && !&readonly
        && get(Dictionary(get(b:, 'vimrc_remote_write_state', {})), 'status', '') !=# 'pending'
  elseif scope ==# 'multi'
    return !empty(get(Dictionary(get(b:, 'simplemulti_state', {})), 'items', []))
  elseif get(b:, 'vimrc_large_file', 0)
    return false
  endif

  var writable = &modifiable && !&readonly
  if scope ==# 'text'
    return true
  elseif scope ==# 'visible-diagnostics'
    return exists('*simplecc#DiagnosticEntries') == 1
  elseif scope ==# 'multi-qf' || scope ==# 'multi-ll'
    return writable && get(scope ==# 'multi-qf' ? getqflist({size: 0}) : getloclist(0, {size: 0}), 'size', 0) > 0
  elseif scope ==# 'motion-quickfix'
    return get(getqflist({size: 0}), 'size', 0) > 0
  elseif scope ==# 'motion-locations'
    return get(getloclist(0, {size: 0}), 'size', 0) > 0
  elseif scope ==# 'undo-selection'
    return Boolean(Cached('simplemulti#CanUndoSelection'))
  elseif scope ==# 'selection-restore'
    return writable && RestorableSelections()
  elseif scope ==# 'project-diagnostics'
    return g:VimrcLocalProjectSource()
  elseif scope ==# 'git-hunk-list'
    var existing = get(get(roots, string(win_getid()), {}), 'existing', '')
    return !empty(existing) && existing ==# expand('%:p')
  elseif scope ==# 'edit'
    return writable
  elseif scope ==# 'local-text'
    return &buftype ==# '' && bufname() !~# '^\a[[:alnum:]+.-]*://'
  elseif scope ==# 'terminal-local'
    return &buftype ==# '' && empty(g:VimrcSourceWorkspace()) && !empty(TerminalTarget())
  elseif scope ==# 'pairs'
    var disabled = get(g:, 'simplepairs_disabled_filetypes', [])
    return writable && !&paste && !get(b:, 'simplepairs_disable', false)
      && (type(disabled) != v:t_list || index(disabled, &filetype) < 0)
  elseif scope ==# 'last-search'
    return writable && !empty(@/)
  elseif scope ==# 'selections' || stridx(scope, 'selection-') == 0
    if !has_key(cache, 'selections')
      cache.selections = Dictionary(Cached('simplemulti#Summary'))
    endif
    if empty(cache.selections)
      return false
    endif
    if scope ==# 'selection-shift'
      return writable && exists('*simplemulti#EditLines')
        && !empty(maparg('<Plug>(simpleedit-move-selections-up)', 'n'))
    endif
    if scope ==# 'selection-name'
      if !writable || get(cache.selections, 'kind', '') ==# 'vertical'
        return false
      endif
      var names = Cached('simplemulti#CompleteTransform', ['snake', '', 0])
      return type(names) == v:t_list && index(names, 'snake') >= 0
    endif
    if scope ==# 'selection-order'
      if !writable || get(cache.selections, 'kind', '') ==# 'vertical'
          || Count(get(cache.selections, 'count', 0)) < 2
        return false
      endif
      var choices = Cached('simplemulti#CompleteTransform', ['sort', '', 0])
      return type(choices) == v:t_list && index(choices, 'sort') >= 0
    endif
    if scope ==# 'selection-text' || scope ==# 'selection-edit-text'
      return (scope ==# 'selection-text' || writable)
        && get(cache.selections, 'kind', '') !=# 'vertical'
    endif
    return scope ==# 'selections'
      || (writable && (scope ==# 'selection-write' || stridx(&commentstring, '%s') >= 0))
  elseif scope ==# 'select-code'
    return writable && !empty(&filetype) && !empty(bufname())
      && exists('*simplemulti#SelectRanges') && LiveCode(entry, cache)
  elseif scope ==# 'comment'
    return writable && stridx(&commentstring, '%s') >= 0
  elseif scope ==# 'editorconfig'
    return !empty(bufname()) && Flag('simpleeditorconfig_enable')
      && (&buftype ==# '' || (bufname() =~# '^remote://' && Flag('simpleeditorconfig_remote')
        && !get(g:VimrcSourceWorkspace(), 'invalid', false)))
  elseif scope ==# 'markdown' || scope ==# 'markdown-write'
    if !has_key(cache, 'markdown')
      cache.markdown = MarkdownBuffer()
    endif
    return cache.markdown && (scope !=# 'markdown-write' || writable)
  elseif scope ==# 'terminal_send'
    var text = getline('.')
    return strlen(text) <= 4096 && !empty(trim(text))
      && substitute(text, "\t", '', 'g') !~# '[[:cntrl:]]'
      && !empty(TerminalTarget())
  elseif scope ==# 'hunk' || scope ==# 'hunk-write'
    # Navigation follows cached live hunks, including unsaved edits.
    return !empty(bufname()) && CachedHunks()
      && (scope !=# 'hunk-write' || (!&modified && writable && &buftype ==# ''))
  endif

  if empty(&filetype)
    return false
  endif
  if scope ==# 'treesitter'
    var types: any = get(g:, 'simpletreesitter_auto_enable_filetypes', [])
    return !get(b:, 'simpletreesitter_disable', 0)
      && (type(types) == v:t_string ? types ==# &filetype : type(types) == v:t_list && index(types, &filetype) >= 0)
  elseif scope ==# 'errors'
    var diagnostics = Dictionary(get(b:, 'simplecc_diag_counts', {}))
    return Count(get(diagnostics, 'error', 0)) > 0
  elseif scope ==# 'live_code'
    return LiveCode(entry, cache)
  endif
  return scope ==# 'code' || (scope ==# 'write' && writable)
enddef

# A single pass shares the availability of each scope, including the manager
# and preview snapshots. Dispatch always starts a fresh pass. Live LSP actions
# depend on individual server features, so they cannot share a single result.
def AvailableActions(entries: list<dict<string>> = Catalog.ACTIONS, cache: dict<any> = {}): list<dict<string>>
  if !Flag('vimrc_workbench_enable')
    return []
  endif
  var disabled: any = get(g:, 'vimrc_workbench_disabled_actions', [])
  var filter_ids = type(disabled) == v:t_list && !empty(disabled)
  var allowed: dict<bool> = {any: true}
  var finder = exists(':SimpleFinderFiles') == 2 || exists('*simplefinder#Pick')
  var result: list<dict<string>> = []
  cache.file = FileBuffer()
  for entry in entries
    if filter_ids && (index(disabled, entry.id) >= 0
        || (entry.id ==# 'simple_file_items' && index(disabled, 'simple_inspector') >= 0)
        || (entry.id ==# 'simple_resume_peek' && index(disabled, 'simple_peek_text') >= 0))
      continue
    endif
    var requires = get(entry, 'requires', '')
    if (requires ==# 'undo' && &undolevels < 0)
        || (!finder && requires ==# 'finder')
        || (requires ==# 'validated-picker' && (!finder || !Flag('simplefinder_pick_validate', false)))
        || (requires ==# 'clipboard' && !exists('*simpleclipboard#CopyToSystemClipboard')
          && exists(':SimpleCopyYank') != 2)
      continue
    endif
    var command = ActionCommand(entry)
    if empty(command)
      continue
    endif
    # Selection actions have stronger write guards than highlighting, even
    # when the language server feature is the same.
    var key = has_key(entry, 'feature') ? entry.scope .. ':' .. entry.feature : entry.scope
    if !has_key(allowed, key)
      allowed[key] = InScope(entry, cache)
    endif
    if allowed[key]
      # Resolve each command once per catalog read. A fallback must never
      # overwrite the private wrapper preference for future dispatches.
      add(result, command ==# entry.command ? entry : extend(copy(entry), {command: command}))
    endif
  endfor
  return result
enddef

# Reading a snapshot never probes the filesystem or starts a plugin daemon.
# Project discovery is refreshed only at workspace/window lifecycle events.
def RefreshRoot()
  if !Flag('vimrc_workbench_enable')
    return
  endif
  var key = string(win_getid())
  if FileBuffer() || !has_key(roots, key)
    var project = BoundedString(g:VimrcProjectRoot(), 4096)
    var local = g:VimrcLocalSource()
    var file = local ? expand('%:p') : ''
    # A global remote connection can override the workbench's project root
    # while the current file still belongs to a local terminal.
    var terminal = project
    if &buftype !=# '' || bufname() =~# '^\a[[:alnum:]+.-]*://'
      terminal = ''
    elseif !empty(get(g:, 'simpleremote_workspace', {}))
      terminal = BoundedString(g:VimrcProjectRoot('', true), 4096)
    endif
    roots[key] = {project: project, terminal: terminal, git: local ? g:VimrcGitRoot(project) : '',
      existing: local && getftype(file) ==# 'file' ? file : ''}
  endif
enddef

def OnWrite()
  if get(get(roots, string(win_getid()), {}), 'existing', '') !=# expand('%:p')
    RefreshRoot()
  endif
enddef

def ForgetWindow(window: string)
  if has_key(roots, window)
    remove(roots, window)
  endif
enddef

def g:VimrcCachedRoot(): string
  return get(get(roots, string(win_getid()), {}), 'project', '')
enddef

def g:VimrcWorkbenchGit(): dict<any>
  var git = Dictionary(get(b:, 'simplegit_status_dict', {}))
  return {
    head: BoundedString(get(git, 'head', ''), 128),
    ahead: Count(get(git, 'ahead', 0)), behind: Count(get(git, 'behind', 0)),
    added: Count(get(git, 'added', 0)), changed: Count(get(git, 'changed', 0)),
    removed: Count(get(git, 'removed', 0)),
  }
enddef

def CaptureState(): dict<any>
  var diagnostics = Dictionary(get(b:, 'simplecc_diag_counts', {}))
  var workspace = Dictionary(get(g:, 'simpleremote_workspace', {}))
  var remote_status = get(g:, 'simpleremote_status', 'disconnected')
  var connected = !empty(workspace) && type(remote_status) == v:t_string
        && remote_status !=# 'disconnected' && remote_status !~# '^connecting '
  var kind = BoundedString(get(workspace, 'kind', ''), 32)
  var target = BoundedString(get(workspace, 'target', ''), 224)
  return {
    provider: 'simple',
    root: g:VimrcCachedRoot(),
    native: Flag('jterm_vim9_connected', false),
    large_file: !!get(b:, 'vimrc_large_file', 0),
    git: g:VimrcWorkbenchGit(),
    diagnostics: {
      error: Count(get(diagnostics, 'error', 0)),
      warning: Count(get(diagnostics, 'warning', 0)),
      info: Count(get(diagnostics, 'info', 0)),
      hint: Count(get(diagnostics, 'hint', 0)),
    },
    remote: {
      connected: connected,
      label: connected ? kind .. ':' .. target : '',
      root: connected ? BoundedString(get(workspace, 'root', ''), 4096) : '',
    },
    lsp: {
      available: exists(':SimpleCC') == 2,
      status: BoundedString(get(g:, 'simplecc_status', ''), 256),
    },
    plugins: PluginState(),
    task: Dictionary(Cached('g:VimrcTaskSummary')),
    debug: Dictionary(Cached('g:JVideDebugSummary')),
    tree: {
      available: exists(':SimpleTree') == 2 || exists(':SimpleRemoteTree') == 2,
      visible: TreeVisible(),
      root: BoundedString(Cached('simpletree#GetRoot'), 4096),
    },
    statusline: {
      available: exists(':SimpleLineToggle') == 2,
      enabled: Boolean(Cached('simpleline#IsEnabled')),
    },
  }
enddef

# These hooks are the optional jterm_core contract. They also work in
# ordinary Vim; an inherited JTERM_VIM9_ADDR alone never claims a connection.
var by_id: dict<dict<string>> = {}

# The bridge requests the whole catalog. The quick-open router needs only
# a few IDs. Cache just the private definitions, never the result of an
# availability check (which depends on the live buffer and providers).
def g:VimrcWorkbenchCapabilities(only: list<string> = []): list<string>
  if !empty(only)
    if empty(by_id)
      for entry in Catalog.ACTIONS
        by_id[entry.id] = entry
      endfor
    endif
    var candidates: list<dict<string>> = []
    for id in only
      if has_key(by_id, id)
        add(candidates, by_id[id])
      endif
    endfor
    return mapnew(AvailableActions(candidates), (_, entry) => entry.id)
  endif
  var offered = mapnew(AvailableActions(), (_, entry) => entry.id)
  if len(offered) <= 128
    return offered
  endif
  var bridge: list<string> = []
  var extended: list<string> = []
  var local: list<string> = []
  for id in offered
    if stridx(id, 'simple_debug_') == 0 || id ==# 'simple_peek_text' || id ==# 'simple_resume_peek'
      # Newer hosts read 144 IDs. Leave the original 128 undisturbed.
      add(extended, id)
    else
      add(has_key(Catalog.BRIDGE_IDS, id) ? bridge : local, id)
    endif
  endfor
  return bridge + extended + local
enddef

# Index the fixed set of possible shortcut targets, including commands
# that only become available later. Do not run any availability probes here.
def g:VimrcShortcutTargets(): dict<bool>
  var targets: dict<bool> = {}
  for entry in Catalog.ACTIONS
    targets['<Cmd>VimrcAction ' .. entry.id .. '<CR>'] = true
    if entry.id !=# 'simple_terminal_send_line'
      var suffix = trim(get(entry, 'bang', '') .. ' ' .. get(entry, 'argument', ''), ' ', 2) .. '<CR>'
      targets['<Cmd>' .. entry.command .. suffix] = true
      if has_key(entry, 'fallback')
        targets['<Cmd>' .. entry.fallback .. suffix] = true
      endif
    endif
  endfor
  return targets
enddef

# Return presentation data only. Callers must dispatch via the ID, which is
# resolved again against the private catalog and the current editing context.
def g:VimrcWorkbenchActions(): list<dict<string>>
  return mapnew(AvailableActions(), (_, entry) => ({
    id: entry.id, label: entry.label, title: entry.title, command: entry.command .. get(entry, 'bang', ''),
    argument: get(entry, 'argument', ''),
  }))
enddef

def g:VimrcWorkbenchState(): dict<any>
  return Flag('vimrc_workbench_enable') ? CaptureState() : {}
enddef

# exists() deliberately avoids autoloading or starting a provider on read.
def g:VimrcWorkbenchDiagnostics(): dict<any>
  if !Flag('vimrc_workbench_enable') || !FileBuffer()
        || !exists('*simplecc#DiagnosticSnapshot')
    return {items: [], total: 0}
  endif
  try
    var snapshot: any = call('simplecc#DiagnosticSnapshot', [bufnr()])
    return type(snapshot) == v:t_dict ? snapshot : {items: [], total: 0}
  catch
    return {items: [], total: 0}
  endtry
enddef

def g:VimrcWorkbenchDidRun()
  # A channel callback can open a mapping:false picker in the middle of
  # a mapped Normal-mode read. Restart that read before the first real
  # key, so a prefix like z reaches the filter as text, not a mapping.
  if g:VimrcNativeIde() && mode() ==# 'n' && has('popupwin')
    for id in popup_list()
      if get(popup_getpos(id), 'visible', 0) && !get(popup_getoptions(id), 'mapping', 1)
        feedkeys("\<Ignore>", 'in')
        break
      endif
    endfor
  endif
  # In particular, a SimpleLine toggle has no provider event of its own.
  # Tell native hosts to refresh once; do not add a polling timer.
  if exists('#User#VimrcWorkbenchChanged')
    try
      silent doautocmd <nomodeline> User VimrcWorkbenchChanged
    catch
      g:VimrcWarn('动作已执行，工作台刷新失败 ' .. v:exception)
    endtry
  endif
enddef

def g:VimrcWorkbenchAction(action: string, diagnostic: dict<any> = {}): bool
  for entry in Catalog.ACTIONS
    if entry.id ==# action
      if empty(AvailableActions([entry]))
        throw '[JVide] Workbench action is unavailable in this buffer: ' .. action
      endif
      if action ==# 'simple_git_undo_hunk'
        var source = [bufnr(), win_getid(), b:changedtick, line('.'), col('.')]
        if confirm('[SimpleGit] Discard the saved Git hunk at the cursor?', "&Cancel\n&Discard", 1) != 2
          return false
        endif
        if source !=# [bufnr(), win_getid(), b:changedtick, line('.'), col('.')]
            || empty(AvailableActions([entry]))
          throw '[JVide] The source changed during confirmation; reopen the action menu'
        endif
      endif
      if !empty(diagnostic)
        if !exists('*simplecc#DiagnosticCurrent') || !call('simplecc#DiagnosticCurrent', [diagnostic, bufnr()])
          throw '[JVide] 诊断已变化，请重新打开问题面板'
        elseif action ==# 'simple_code_action'
          if !call('simplecc#CodeActionForDiagnostic', [diagnostic])
            return false
          endif
        elseif action ==# 'simple_fix_preview'
          if !g:VimrcDocumentPreview('fix', 0, 0, diagnostic)
            return false
          endif
        else
          throw '[JVide] 此操作不接受诊断'
        endif
      elseif has_key(entry, 'result')
        if !g:VimrcResultAction(entry.stack ==# 'll', entry.result)
          return false
        endif
      elseif has_key(entry, 'refine')
        if !g:VimrcRefineResults(entry.scope ==# 'loclist', entry.refine ==# 'files')
          return false
        endif
      elseif has_key(entry, 'prompt')
        # Prompt values are data. In particular a Vim pattern can contain
        # quotes, command separators and backslashes. Never :execute it.
        var origin = [win_getid(), bufnr(), bufname(), b:changedtick, line('.'), col('.')]
        # A selection can change without changing text. SimpleMulti increments
        # the revision even if the user restores the same spans before Enter.
        var revision = get(b:, 'simplemulti_revision', 0)
        var value = input(entry.prompt .. ' ')
        if empty(value)
          return false
        endif
        if origin !=# [win_getid(), bufnr(), bufname(), b:changedtick, line('.'), col('.')]
            || (action ==# 'simple_multi_filter' && revision != get(b:, 'simplemulti_revision', 0))
            || empty(AvailableActions([entry]))
          throw '[JVide] 输入期间源文件或选区已变化，请重新执行'
        endif
        if action ==# 'simple_multi_filter'
          if !call(entry.handler, [value])
            return false
          endif
        else
          call(entry.handler, [value])
        endif
      elseif action ==# 'simple_terminal_send_line'
        call('simpleterminal#SendWorkbenchLine',
          [TerminalRoot(), g:VimrcSourceWorkspace(), getline('.')])
      elseif action ==# 'simple_file_items'
        if !g:JVideFile()
          return false
        endif
      elseif stridx(entry.scope, 'debug-') == 0
        if !g:JVideDebug(entry.argument)
          return false
        endif
      elseif action ==# 'simple_inspector'
        if !g:VimrcInspector()
          return false
        endif
      elseif stridx(entry.scope, 'test-') == 0
        if !g:VimrcTest(strpart(entry.scope, 5))
          return false
        endif
      elseif action ==# 'simple_task_run' || action ==# 'simple_task_rerun'
        if !g:VimrcStartTask(action ==# 'simple_task_rerun')
          return false
        endif
      elseif entry.scope ==# 'task-failed'
        if !g:VimrcRerunFailedTask()
          return false
        endif
      elseif entry.scope ==# 'task-stop'
        # The file may have moved since the cached root was published.
        if g:VimrcProjectRoot('', true) !=# g:VimrcTaskState().root
          return false
        endif
        VimrcTaskStop
      elseif entry.scope ==# 'multi-qf' || entry.scope ==# 'multi-ll'
        if !call('simplemulti#FromQuickfix', [entry.scope ==# 'multi-ll'])
          return false
        endif
      elseif entry.scope ==# 'terminal-project'
        if !call('simpleterminal#Project', ['', action ==# 'simple_terminal_project_pick'])
          return false
        endif
      elseif action ==# 'simple_todos'
        if !g:VimrcTodos()
          return false
        endif
      elseif action ==# 'simple_task_find'
        if !g:VimrcTaskFind()
          return false
        endif
      elseif entry.scope ==# 'task-history'
        if !g:VimrcTaskHistory()
          return false
        endif
      elseif entry.scope ==# 'task-results'
        if !g:VimrcTaskResults(action ==# 'simple_task_locations')
          return false
        endif
      elseif action ==# 'simple_replace'
        if !g:VimrcReplacePrompt()
          return false
        endif
      elseif action ==# 'simple_changes' || action ==# 'simple_changes_replace'
        if !g:VimrcOpenChanges(action ==# 'simple_changes_replace')
          return false
        endif
      elseif action ==# 'simple_compare_select' || action ==# 'simple_compare_show'
        if !g:VimrcCompare(action ==# 'simple_compare_select')
          return false
        endif
      elseif action ==# 'simple_window_zoom'
        if !g:VimrcZoom()
          return false
        endif
      elseif action ==# 'simple_disk_diff'
        if !g:VimrcDiskDiff()
          return false
        endif
      elseif action ==# 'simple_rename_preview'
        if !g:VimrcRenamePreview()
          return false
        endif
      elseif stridx(entry.scope, 'document-') == 0
        if !g:VimrcDocumentPreview(strpart(entry.scope, strlen('document-')))
          return false
        endif
      elseif entry.scope ==# 'peek-text' || entry.scope ==# 'resume-peek'
        if !g:JVidePeek('', entry.scope ==# 'resume-peek')
          return false
        endif
      elseif action ==# 'simple_incoming_calls' || action ==# 'simple_outgoing_calls'
        if !g:JVideCalls(action ==# 'simple_incoming_calls' ? 'incoming' : 'outgoing')
          return false
        endif
      elseif entry.scope ==# 'peek'
        if !g:VimrcPeek(entry.argument)
          return false
        endif
      elseif entry.scope ==# 'git-review'
        if !g:VimrcGitReview(get(entry, 'argument', ''))
          return false
        endif
      elseif entry.scope ==# 'merge'
        if !g:VimrcMerge()
          return false
        endif
      elseif entry.scope ==# 'timeline' || entry.scope ==# 'timeline-undo'
        if !g:VimrcTimeline(get(entry, 'argument', ''))
          return false
        endif
      elseif stridx(entry.scope, 'restore-') == 0
        if !g:VimrcRestore(get(entry, 'argument', ''))
          return false
        endif
      else
        execute ActionCommand(entry) .. get(entry, 'bang', '') .. (has_key(entry, 'argument') ? ' ' .. entry.argument : '')
      endif
      g:VimrcWorkbenchDidRun()
      return true
    endif
  endfor
  throw '[JVide] Unknown workbench action: ' .. action
enddef

def CompleteAction(lead: string, _line: string, _position: number): list<string>
  return filter(g:VimrcWorkbenchCapabilities(), (_, action) => stridx(action, lead) == 0)
enddef

# Match the five native launchers. Other rows only preselect an action in
# the palette, so Enter in a read-only report never writes or runs a task.
const REPORT_VIEWS = [
  ['simple_quick_open', 'f Quick Open'], ['simple_actions', '> Actions'],
  ['simple_buffers', '% Buffers'], ['simple_problems', '= Problems'],
  ['simple_finder_windows', '~ Windows'],
  ['simple_changes', 'c Changes'],
  ['simple_file_items', '[ This file'], ['simple_inspector', 'i Inspector'],
]

# :close alone can focus a neighbouring split instead of the window that
# opened the report. A cancelled report must never reload a replaced buffer.
def CloseReport()
  var source = b:vimrc_workbench_source
  var buffer = b:vimrc_workbench_buffer
  var report = win_getid()
  close
  if win_getid() != report && win_id2win(source) > 0 && winbufnr(source) == buffer
    win_gotoid(source)
  endif
enddef

# A report is a separate scratch window. Never search or run a provider
# against that buffer, or against a source window reused for another file.
def FromReport(view: string = '')
  var actions = get(b:, 'vimrc_workbench_rows', [])
  if empty(view) && line('.') < b:vimrc_workbench_first
    return
  endif
  var action = empty(view) ? get(actions, line('.') - b:vimrc_workbench_first, '') : view
  if empty(action) || index(actions, action) < 0
    return
  endif
  var source = get(b:, 'vimrc_workbench_source', 0)
  var buffer = get(b:, 'vimrc_workbench_buffer', -1)
  var original = b:vimrc_workbench_origin
  if source <= 0 || win_id2win(source) == 0 || winbufnr(source) != buffer
      || original !=# [getbufvar(buffer, 'changedtick')] + getcurpos(source)[1 : 2]
    g:VimrcWarn('源窗口、内容或光标已变化，请重新打开工作台')
    return
  endif
  CloseReport()
  if win_getid() != source || bufnr() != buffer
      || original !=# [b:changedtick, line('.'), col('.')]
      || empty(g:VimrcWorkbenchCapabilities([action]))
    g:VimrcWarn('来源或动作已变化，请重新打开工作台')
    return
  endif
  try
    if !empty(view) || action ==# 'simple_actions'
      g:VimrcWorkbenchAction(action)
    else
      g:VimrcOpenActions(action)
    endif
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

# Read the source window before creating the report split. A normal shell
# has no bridge to negotiate and the report buffer has its own mappings.
def EditorReport(native: bool): list<string>
  if !native && g:VimrcDirectTerminal()
    var wheel = exists('*g:VimrcTerminalWheel')
    var rows = [
      'Editor: terminal Vim  ·  ' .. BoundedString(&term, 64),
      'Mouse: ' .. (empty(&mouse) ? 'off' : empty(&ttymouse) ? 'Vim default' : &ttymouse),
      'Vertical wheel: ' .. (wheel && g:VimrcTerminalWheel(false) ? 'one row per report' : 'Vim or user mapping'),
      'Horizontal wheel: ' .. (!(wheel && g:VimrcTerminalWheel(true)) ? 'Vim or user mapping'
        : &wrap ? 'use :setlocal nowrap to pan' : 'one cell per report'),
      'Line preview: :VimrcGoLine  ·  Tab / Shift-Tab select characters',
      'File views: ' .. (Flag('jvide_terminal_views') ? 'remembered per split' : 'Vim defaults'),
    ]
    var title = exists('*g:VimrcTerminalTitle') && g:VimrcTerminalTitle()
    var focus = &esckeys && !empty(&t_fe) && !empty(&t_fd)
    add(rows, 'Host title: ' .. (title ? 'file and edits' : 'Vim or user settings')
      .. '  ·  Focus reports: ' .. (focus ? 'requested' : 'off'))
    if g:VimrcLocalTerminal()
      add(rows, 'Project shell: :JVideTerminal [host]  ·  ! for file directory  ·  Space vT to choose')
      var offered = g:VimrcTerminalBackground()
      add(rows, 'Background: ' .. &background .. '  ·  Host at shell startup: '
        .. (empty(offered) ? 'unspecified' : offered)
        .. (exists('*g:VimrcFollowTerminalTheme') && g:VimrcFollowTerminalTheme()
          ? '  ·  Refresh on focus' : CanFollowTheme() ? '  ·  :JVideFollowTheme' : ''))
    endif
    if argc() > 1
      var browse = exists(':JVideArgs') == 2 ? ':JVideArgs' : ':args'
      add(rows, printf('Arguments: %d files  ·  %s   :next   :previous', argc(), browse))
    endif
    if g:VimrcCanCopyLocation()
      add(rows, 'Copy command for current location: Space vT y  ·  :JVideCopyLocation')
    endif
    if g:VimrcHasLocalSessions()
      add(rows, 'Hidden embedded shells: Space vT h  ·  :SimpleTerminalLocal')
    endif
    return rows
  endif
  var render_protocol: any = get(g:, 'jterm_vim9_render_protocol', 0)
  var native_popups = native && type(render_protocol) == v:t_number && render_protocol >= 6
  var native_cards = native && Flag('jterm_vim9_popup_cards', false)
    && Flag('simplecc_popup_cards')
  var native_picker = native && Flag('jterm_vim9_popup_keys', false)
    && Flag('vimrc_native_picker')
  # This is an explicit, authenticated capability. Older protocol-6 bridges
  # support popups but still fall back for every virtual text property.
  var native_after = native && Flag('jterm_vim9_virtual_text_after', false)
  var native_inline = native && Flag('jterm_vim9_virtual_text_inline', false)
  var native_wrap = native && type(render_protocol) == v:t_number && render_protocol >= 9
  return [
    'Render protocol: ' .. (native && type(render_protocol) == v:t_number && render_protocol > 0
      ? string(render_protocol) : 'not negotiated'),
    'Editor: ' .. (native ? 'authenticated native Vim bridge' : 'ordinary Vim / bridge disconnected'),
    'This file: :JVideFile  ·  Space vf  ·  ' .. (native_picker ? 'native picker' : 'Vim picker'),
    'Popups: ' .. (native_popups ? 'native text surfaces from opted-in plugins; complex popups use Vim compatibility'
      : 'Vim compatibility view'),
    'LSP cards: ' .. (native_cards ? 'native rounded documentation cards; Ctrl-F/Ctrl-B scroll, Space lq closes'
      : 'classic popup presentation'),
    'Virtual text: ' .. (native_after ? 'native after-line CodeLens and diagnostics'
      : 'Vim compatibility view'),
    'Inline hints: ' .. (native_inline ? 'native single-line hints in nowrap views; complex layouts use Vim compatibility'
      : 'Vim compatibility view'),
    'Soft wrap: ' .. (native_wrap ? 'native wrapped rows with smoothscroll; virtual text on long lines uses Vim compatibility'
      : native ? 'nowrap native view; this host predates native wrapped rows' : 'Vim view'),
  ]
enddef

def g:VimrcWorkbenchReport()
  var source = get(b:, 'vimrc_workbench_source', 0)
  if source > 0 && win_id2win(source) > 0
    win_gotoid(source)
  endif
  RefreshRoot()
  var state = CaptureState()
  var available = AvailableActions(Catalog.ACTIONS, {plugins: state.plugins})
  var origin = win_getid()
  var source_buffer = bufnr()
  var source_position = [b:changedtick, line('.'), col('.')]
  var action_ids = mapnew(available, (_, entry) => entry.id)
  var views = filter(copy(REPORT_VIEWS), (_, item) => index(action_ids, item[0]) >= 0)
  var lines = [
    'JVide Workbench — Enter to inspect an action  ·  q close',
    join(mapnew(views, (_, item) => item[1]), '   '),
    '',
    'Integration: ' .. (Flag('vimrc_workbench_enable') ? 'enabled' : 'disabled'),
    'Terminal: ' .. (empty(g:VimrcTerminalHost()) ? 'other / unspecified' : g:VimrcTerminalHost()),
  ] + EditorReport(state.native) + [
    'Quick open: :VimrcGo  ·  : line   > actions   @ document   # project   = problems   + changes   & results   ^ TODO',
    "            ~ windows   , edits   * related   ] compare   $ commits   ; tasks   ! text   !! peek   % buffers   ' recent   ? keys",
    'Workspace: ' .. state.root,
    'Buffer: ' .. BoundedString(bufname(), 4096),
    'Large file: ' .. (state.large_file ? 'protected' : 'no'),
    'Git: ' .. (empty(state.git.head) ? 'no cached branch' : state.git.head)
      .. printf('  +%d ~%d -%d  ahead %d / behind %d', state.git.added,
        state.git.changed, state.git.removed, state.git.ahead, state.git.behind),
    printf('Diagnostics: %d errors / %d warnings / %d info / %d hints',
      state.diagnostics.error, state.diagnostics.warning,
      state.diagnostics.info, state.diagnostics.hint),
    'Remote: ' .. (state.remote.connected ? state.remote.label .. '  ' .. state.remote.root : 'disconnected'),
    'Project task: ' .. (empty(state.task) ? 'none'
      : state.task.phase ==# 'idle' ? 'ready · :VimrcTask'
      : printf('#%d %s [%s] · :VimrcTaskLog', state.task.id, state.task.name, state.task.phase)),
    'SimpleCC: ' .. (!state.lsp.available ? 'unavailable'
      : empty(state.lsp.status) ? 'no server status published' : state.lsp.status),
    'SimplePlug: ' .. (!state.plugins.available ? 'unavailable'
      : !state.plugins.known ? 'state unknown — no SimplePlug progress yet'
      : empty(state.plugins.operation) ? 'ready; no operation in this session'
      : printf('%s%s  %d/%d completed  %d installed / %d updated / %d errors',
        state.plugins.operation, state.plugins.running ? ' running' : ' finished',
        state.plugins.completed, state.plugins.total, state.plugins.installed,
        state.plugins.updated, state.plugins.errors)),
    'SimpleTree: ' .. (!state.tree.available ? 'unavailable'
      : (state.tree.visible ? 'visible' : 'closed')
        .. (empty(state.tree.root) ? '' : '  ' .. state.tree.root)),
    'SimpleLine: ' .. (!state.statusline.available ? 'unavailable'
      : state.statusline.enabled ? 'enabled' : 'disabled'),
    '',
    'Available actions for the source buffer:',
    'Press Enter on a row to review it in the source window.',
    '',
  ]
  # The render protocol is independent of Quick Open support. A disconnected
  # or remote session can still use the ordinary Vim pickers above.
  if state.native && !state.remote.connected && Flag('jterm_vim9_quick_results', false)
      && index(action_ids, 'simple_quick_open') >= 0 && exists('*g:VimrcWorkbenchQuery')
    var filters: list<string> = []
    if index(action_ids, 'simple_buffers') >= 0
      add(filters, '%name')
    endif
    if index(action_ids, 'simple_problems') >= 0
      add(filters, '=text')
    endif
    if Flag('jterm_vim9_quickfix_results', false) && g:VimrcWorkbenchResultsV2()
        && index(action_ids, 'simple_finder_quickfix') >= 0
      add(filters, '&text')
    endif
    if Flag('jterm_vim9_file_results', false) && g:VimrcWorkbenchFileItemsEnabled()
      add(filters, '[test')
      if index(action_ids, 'simple_treesitter_pick') >= 0
        add(filters, '@symbol')
      endif
      if Flag('jterm_vim9_popup_keys', false)
        add(filters, '·  Ctrl+Enter preview')
      endif
    endif
    if !empty(filters)
      insert(lines, 'Native results: Ctrl+Shift+P  ' .. join(filters, '  ') .. '  ·  Ctrl-O back', 2)
    endif
  endif
  var first_action = len(lines) + 1
  for entry in available
    add(lines, printf('  %-30s %s', entry.id, entry.title))
  endfor
  if empty(available)
    add(lines, '  none — integration is disabled or no provider is available')
  endif
  extend(lines, ['', 'Counts read plugin caches; Git/diagnostic zero may mean the provider has not reported yet.',
    'SimplePlug manages optional packages. Use :JVideUpdate for the built-in runtime.',
    'Space P for extra packages: s status / c check / i install / u update / x stop / d diff / p profile / h health.',
    'Git navigation uses cached buffer hunks, including unsaved edits.',
    'Git stage/discard require a saved writable file and cached hunks; discard asks for confirmation.',
    'Existing Space leader bindings still call your simple* plugins directly.'])

  # Each tab owns its visible report. Jumping to another tab's report
  # would make the captured source window unreachable to FromReport().
  var report = 0
  for info in getwininfo()
    if info.tabnr == tabpagenr() && getbufvar(info.bufnr, 'vimrc_workbench_report', false)
      report = info.winid
      break
    endif
  endfor
  if report > 0
    win_gotoid(report)
  else
    botright new
    # Do not reuse a real file that happens to have the same display name.
    var names = getbufinfo()->mapnew((_, info) => info.name)
    var name = '[simple-workbench]'
    var suffix = 1
    while index(names, fnamemodify(name, ':p')) >= 0
      name = '[simple-workbench-' .. suffix .. ']'
      suffix += 1
    endwhile
    execute 'file ' .. fnameescape(name)
    b:vimrc_workbench_report = true
  endif
  b:vimrc_workbench_source = origin
  b:vimrc_workbench_buffer = source_buffer
  b:vimrc_workbench_origin = source_position
  b:vimrc_workbench_rows = action_ids
  b:vimrc_workbench_first = first_action
  setlocal modifiable
  silent! :%delete _
  setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted
  setlocal filetype=vimrcreport nowrap nonumber norelativenumber nolist signcolumn=no
  setlocal foldmethod=manual nofoldenable
  setline(1, lines)
  setlocal nomodified nomodifiable
  nnoremap <buffer> <silent> q <ScriptCmd>CloseReport()<CR>
  nnoremap <buffer> <silent> f <ScriptCmd>FromReport('simple_quick_open')<CR>
  nnoremap <buffer> <silent> > <ScriptCmd>FromReport('simple_actions')<CR>
  nnoremap <buffer> <silent> % <ScriptCmd>FromReport('simple_buffers')<CR>
  nnoremap <buffer> <silent> = <ScriptCmd>FromReport('simple_problems')<CR>
  nnoremap <buffer> <silent> ~ <ScriptCmd>FromReport('simple_finder_windows')<CR>
  nnoremap <buffer> <silent> c <ScriptCmd>FromReport('simple_changes')<CR>
  nnoremap <buffer> <silent> [ <ScriptCmd>FromReport('simple_file_items')<CR>
  nnoremap <buffer> <silent> i <ScriptCmd>FromReport('simple_inspector')<CR>
  nnoremap <buffer> <silent> <CR> <ScriptCmd>FromReport()<CR>
enddef

command! VimrcWorkbench call g:VimrcWorkbenchReport()
command! -nargs=1 -complete=customlist,CompleteAction VimrcAction
      \ call g:VimrcWorkbenchAction(<q-args>)

augroup vimrc_workbench
  autocmd!
  autocmd BufEnter,WinEnter,DirChanged * call RefreshRoot()
  autocmd BufWritePost * call OnWrite()
  autocmd WinClosed * call ForgetWindow(expand('<amatch>'))
  autocmd User SimpleRemoteConnected,SimpleRemoteWorkspaceChanged,SimpleRemoteTreeRootChanged,SimpleRemoteDisconnected
        \ call RefreshRoot()
  autocmd User JTermVim9Ready,JTermVim9Disconnected call RefreshRoot()
  autocmd User SimplePlugStateChanged,SimplePlugComplete,SimpleTreeOpen,SimpleTreeClose,SimpleTreeRootChanged
        \ silent doautocmd <nomodeline> User VimrcWorkbenchChanged
augroup END

# Reload may run from a tool window. Restore the source caches as well,
# without focusing each file or issuing a provider request.
for info in getwininfo()
  if info.winid == win_getid()
    RefreshRoot()
  elseif getbufvar(info.bufnr, '&buftype') ==# ''
    win_execute(info.winid, 'call ' .. expand('<SID>') .. 'RefreshRoot()')
  endif
endfor
