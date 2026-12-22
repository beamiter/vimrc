vim9script

set nomore
const TMP = tempname()
mkdir(TMP .. '/autoload', 'p')
execute 'set runtimepath^=' .. fnameescape(TMP)

def Has(action: string): bool
  return index(g:VimrcWorkbenchCapabilities(), 'simple_' .. action) >= 0
enddef

def Lines(): list<string>
  var panels = filter(popup_list(), (_, win) => getwinvar(win, 'vimrc_actions', false))
  assert_equal(1, len(panels))
  return getbufline(winbufnr(panels[0]), 1, '$')
enddef

enew
file example.md
setlocal filetype=markdown commentstring=#%s
command! SimpleStartifySessions echo 'sessions'
command! SimpleGitPickStatus echo 'status'
command! SimpleMarkdownPickTask echo 'tasks'
command! SimpleMarkdownToggleTask echo 'toggle'
command! SimplePairsChange echo 'change'
command! SimpleEditUnicode echo 'symbol'
command! SimpleEditAlign g:aligned = true
command! SimpleMultiNumber echo 'number'
command! -nargs=? SimpleMultiAdjust g:amount = <q-args>
command! -bang SimpleEditSortField g:descending = <bang>0 ? 'desc' : 'asc'
command! SimpleCopyPaste echo 'paste'
command! SimpleFinderGrepBuffers echo 'grep'
command! SimpleMultiFilter echo 'filter'
command! SimpleMultiUnique echo 'unique'
command! SimpleMultiLines echo 'lines'
command! SimpleCommentSelections echo 'comment'
command! SimpleCCLinkedEdit echo 'linked'
command! SimpleCCHighlight echo 'highlight'
command! -nargs=? SimpleCCSelectReferences g:reference_kind = <q-args>
command! -nargs=1 SimpleMinimapOverlay g:overlay_name = <q-args>
command! SimpleTreeMarkedQuickfix echo 'quickfix'
command! SimpleMotionLoclist echo 'diagnostics'
assert_false(Has('motion_loclist'))
command! SimpleGitHunkList echo 'hunks'
command! SimpleCCProjectDiagnostics echo 'project'
command! SimpleCCPickDiagnostics echo 'pick'
command! SimpleMarkdownCopySection echo 'copy'
command! SimpleMarkdownSectionPath echo 'headings'
command! SimpleWhichKeyOverrides echo 'overrides'
command! PlugFailures echo 'failures'
assert_false(Has('plugin_failures'))
assert_false(Has('markdown_copy_section'))
assert_true(Has('markdown_section_path'))
assert_true(Has('key_overrides'))
command! SimpleCopyYank echo 'clipboard'
assert_true(Has('markdown_copy_section'))
command! SimpleMultiLoclist echo 'export'
command! -nargs=1 SimpleMultiTransform g:transform = <q-args>
command! SimpleMultiFromLoclist echo 'restore'
command! PlugRetry echo 'retry'
assert_false(Has('plugin_retry'))
assert_false(Has('multi_restore'))
assert_false(Has('git_hunk_list'))
assert_true(Has('project_diagnostics'))
g:simpleremote_workspace = {kind: 'ssh', root: '/remote', target: 'test'}
assert_false(Has('project_diagnostics'))
unlet g:simpleremote_workspace

writefile(['vim9script', 'g:finder_loaded = true', 'export def GrepBuffers(pattern: string)',
  '  g:finder_pattern = pattern', 'enddef'], TMP .. '/autoload/simplefinder.vim')
for name in ['start_sessions', 'git_pick_status', 'markdown_tasks', 'edit_unicode',
    'multi_filter', 'multi_comment', 'multi_linked', 'tree_marked']
  assert_false(Has(name), name)
endfor
command! SimpleFinderFiles echo 'files'
assert_false(Has('pick_diagnostics'))
g:simplefinder_pick_validate = 1
assert_true(Has('pick_diagnostics'))
for name in ['start_sessions', 'git_pick_status', 'markdown_tasks', 'edit_unicode',
    'pairs_change', 'markdown_toggle_task', 'copy_paste', 'finder_buffers_grep']
  assert_true(Has(name), name)
endfor
assert_false(exists('g:finder_loaded'))

# Prefix filters constrain both literal and fuzzy results, even after a miss.
VimrcActions @SimpleGit
assert_equal(1, len(Lines()))
assert_match('SimpleGitPickStatus', Lines()[0])
feedkeys("\<C-U>@finder GrpBff", 'xt')
assert_equal(1, len(Lines()))
assert_match('SimpleFinderGrepBuffers', Lines()[0])
feedkeys("\<C-U>@no-such git", 'xt')
assert_match('无匹配', Lines()[0])
feedkeys("\<C-U>@finder GrepBuffers\<CR>中|let g:injected=1\<CR>", 'xt')
assert_equal('中|let g:injected=1', get(g:, 'finder_pattern', ''))
assert_false(exists('g:injected'))
VimrcActions @finder
assert_match('^\* .*SimpleFinderGrepBuffers', Lines()[0])
feedkeys("\<Esc>", 'xt')
VimrcActions
var panel = popup_list()[0]
feedkeys("\<PageDown>", 'xt')
assert_true(line('.', panel) > 1)
feedkeys("\<PageUp>", 'xt')
assert_equal(1, line('.', panel))
feedkeys("\<Esc>", 'xt')
VimrcAction simple_minimap_quickfix
assert_equal('quickfix', g:overlay_name)
VimrcAction simple_minimap_selections
assert_equal('selections', g:overlay_name)

writefile(['vim9script', 'export def WorkbenchSupports(feature: string): bool',
  "  return feature ==# 'document_highlight'", 'enddef',
  'export def DiagnosticEntries()', 'enddef'], TMP .. '/autoload/simplecc.vim')
writefile(['vim9script', 'export def SelectRanges(ranges: list<any>)', 'enddef',
  'export def Summary(): dict<any>', "  return get(b:, 'selections', {})", 'enddef',
  'export def CompleteTransform(lead: string, cmd: string, pos: number): list<string>',
  "  return get(g:, 'transforms', [])", 'enddef',
  'export def Filter(query: string): bool', '  g:filter_pattern = query',
  '  return true', 'enddef'], TMP .. '/autoload/simplemulti.vim')
writefile(['vim9script', 'export def MarkedCount(): number',
  '  return 1', 'enddef', 'export def FilterSource(): string',
  "  return get(g:, 'filter_source', '')", 'enddef'], TMP .. '/autoload/simpletree.vim')
for provider in ['simplecc', 'simplemulti', 'simpletree']
  execute 'source ' .. fnameescape(TMP .. '/autoload/' .. provider .. '.vim')
endfor
assert_true(Has('tree_marked'))
assert_true(Has('motion_loclist'))
assert_false(Has('multi_linked'))
assert_true(Has('multi_references'))
VimrcAction simple_multi_writes
assert_equal('write', g:reference_kind)
assert_false(Has('multi_filter'))
assert_false(Has('multi_number'))
b:selections = {count: 2, kind: 'vertical'}
assert_true(Has('multi_lines'))
assert_true(Has('multi_number'))
assert_true(Has('edit_align'))
assert_false(Has('multi_increment'), 'cannot adjust vertical cursors')
VimrcAction simple_edit_sort_field
assert_equal('asc', g:descending)
VimrcAction simple_edit_sort_field_desc
assert_equal('desc', g:descending)
# Keep sibling actions available when undo is disabled.
var saved_undo = &l:undolevels
setlocal undolevels=-1
assert_false(Has('multi_number'))
assert_false(Has('edit_align'))
assert_false(Has('edit_sort_field'))
assert_false(Has('edit_sort_field_desc'))
assert_true(Has('multi_lines'))
assert_true(Has('edit_unicode'))
try
  VimrcAction simple_edit_align
  assert_report('alignment must not run with undo disabled')
catch /Workbench action is unavailable/
endtry
assert_false(exists('g:aligned'))
&l:undolevels = saved_undo
assert_true(Has('multi_number'))
assert_true(Has('edit_align'))
for name in ['multi_filter', 'multi_unique', 'multi_loclist', 'multi_upper', 'multi_swapcase']
  assert_false(Has(name), name)
endfor
b:selections = {count: 3}
VimrcAction simple_multi_increment
assert_equal('', g:amount)
VimrcAction simple_multi_decrement
assert_equal('-1', g:amount)
assert_false(Has('multi_sort'))
assert_false(Has('multi_snake'), 'older SimpleMulti')
g:transforms = ['sort', 'snake']
feedkeys(g:mapleader .. 'xT', 'xt')
assert_true(len(Lines()) >= 10)
assert_true(empty(filter(Lines(), (_, item) => item !~# 'SimpleMultiTransform')))
feedkeys(" camel\<CR>", 'xt')
assert_equal('camel', get(g:, 'transform', ''))
for name in ['snake', 'camel', 'pascal', 'kebab', 'constant']
  assert_true(Has('multi_' .. name))
  assert_true(g:VimrcWorkbenchAction('simple_multi_' .. name))
  assert_equal(name, g:transform)
endfor
setlocal readonly
assert_false(Has('multi_kebab'))
assert_false(Has('multi_increment'))
assert_false(Has('multi_decrement'))
setlocal noreadonly
assert_true(Has('multi_sort'))
assert_true(Has('multi_reverse'))
VimrcAction simple_multi_reverse
assert_equal('reverse', g:transform)
assert_true(Has('multi_loclist'))
VimrcAction simple_multi_swapcase
assert_equal('swapcase', g:transform)
assert_true(Has('multi_filter'))
assert_true(Has('multi_lines'))
assert_true(Has('multi_unique'))
assert_true(Has('multi_comment'))
feedkeys(":VimrcAction simple_multi_filter\<CR>needle\<CR>", 'xt')
assert_equal('needle', get(g:, 'filter_pattern', ''))
# An input mapping can replace the active set without editing the buffer.
def ChangeSelections(): string
  b:simplemulti_revision = 1
  return 'stale'
enddef
cnoremap <expr> <F6> <SID>ChangeSelections()
feedkeys("\<F6>\<CR>", 't')
try
  g:VimrcWorkbenchAction('simple_multi_filter')
  assert_report('a selection change during input must cancel the action')
catch /输入期间源文件或选区已变化/
endtry
cunmap <F6>
assert_equal('needle', g:filter_pattern)
setlocal readonly
assert_true(Has('multi_loclist'))
assert_false(Has('multi_lower'))
assert_true(Has('highlight_symbol'))
assert_true(Has('markdown_tasks'))
for name in ['multi_references', 'multi_comment', 'multi_filter', 'multi_lines', 'multi_unique', 'edit_unicode', 'pairs_change',
    'markdown_toggle_task', 'copy_paste']
  assert_false(Has(name), name)
endfor
setlocal noreadonly
b:simplepairs_disable = 1
assert_false(Has('pairs_change'))
b:vimrc_large_file = 1
assert_false(Has('multi_filter'))
assert_false(Has('finder_buffers_grep'))

unlet b:vimrc_large_file

# Filter actions require an actual tree in this tab and a nonempty source.
command! -bang SimpleTreeFilterQuickfix g:filter_source = <bang>0 ? 'location' : 'quickfix'
command! SimpleTreeClearFilter g:filter_source = ''
command! -bang SimpleTreeFilterGit g:filter_source = <bang>0 ? 'staged' : 'git'
assert_false(Has('tree_filter_quickfix'))
assert_false(Has('tree_filter_git'))
var edit_window = win_getid()
new
setlocal buftype=nofile filetype=simpletree
var tree_window = win_getid()
# Both a local source and the tree itself can request a Git filter.
assert_true(Has('tree_filter_git'))
VimrcAction simple_tree_filter_git
assert_equal('git', g:filter_source)
win_gotoid(edit_window)
VimrcAction simple_tree_filter_staged
assert_equal('staged', g:filter_source)
VimrcAction simple_tree_clear_filter
g:simpleremote_status = 'connecting host'
assert_false(Has('tree_filter_git'))
unlet g:simpleremote_status
b:vimrc_remote_read = {generation: 1}
assert_false(Has('tree_filter_staged'))
unlet b:vimrc_remote_read
noautocmd new
noautocmd file test+ssh://host/a.md
assert_false(Has('tree_filter_git'))
assert_false(Has('tree_filter_staged'))
noautocmd bwipeout!
assert_true(Has('tree_filter_staged'))
setqflist([], 'f')
setloclist(0, [], 'f')
assert_false(Has('tree_filter_quickfix'))
assert_false(Has('tree_filter_locations'))
assert_false(Has('tree_clear_filter'))
setqflist([{bufnr: bufnr(), lnum: 1, text: 'qf'}])
assert_true(Has('tree_filter_quickfix'))
VimrcAction simple_tree_filter_quickfix
assert_equal('quickfix', get(g:, 'filter_source', ''))
assert_true(Has('tree_clear_filter'))
setloclist(0, getqflist())
VimrcAction simple_tree_filter_locations
assert_equal('location', get(g:, 'filter_source', ''))
VimrcAction simple_tree_clear_filter
assert_equal('', g:filter_source)
win_execute(tree_window, 'close')
assert_false(Has('tree_filter_locations'))
assert_false(Has('tree_filter_quickfix'))
assert_false(Has('tree_filter_staged'))

# Global remote state is not enough to identify a local file's project.
mkdir(TMP .. '/.git', 'p')
writefile(['abc'], TMP .. '/local.txt')
command! SimpleGitProjectHunks g:hunks = true
command! SimpleGitGrepChanged g:grep_changed = true
execute 'edit! ' .. fnameescape(TMP .. '/local.txt')
assert_true(Has('git_project_hunks'))
assert_true(Has('git_grep_changed'))
VimrcAction simple_git_project_hunks
assert_true(get(g:, 'hunks', false))
# A new connection or a pending remote read can precede root-cache refresh.
g:simpleremote_status = 'connecting host'
assert_false(Has('git_project_hunks'))
assert_false(Has('git_grep_changed'))
try
  VimrcAction simple_git_grep_changed
  assert_report('local Git search ran during remote connection')
catch /unavailable/
endtry
assert_false(exists('g:grep_changed'))
unlet g:simpleremote_status
b:vimrc_remote_read = {generation: 1}
assert_false(Has('git_project_hunks'))
assert_false(Has('git_grep_changed'))
unlet b:vimrc_remote_read
assert_true(Has('git_grep_changed'))
command! -bang SimpleTerminalProject echo 'project'
writefile(['vim9script', 'g:terminal_loaded = true',
  'export def HasProject(root: string, workspace: dict<any>): bool',
  '  g:checked_root = root', '  return root ==# g:terminal_root && empty(workspace)', 'enddef',
  'export def Project(query: string, pick: bool): bool',
  '  g:terminal_action = [query, pick]', '  return true', 'enddef'], TMP .. '/autoload/simpleterminal.vim')
assert_false(Has('terminal_project'))
assert_false(exists('g:terminal_loaded'), 'catalog must not start terminal provider')
execute 'source ' .. fnameescape(TMP .. '/autoload/simpleterminal.vim')
g:terminal_root = TMP
def g:SimpleRemoteProjectRoot(path: string): string
  return '/remote'
enddef
g:simpleremote_workspace = {id: 1, root: '/remote', kind: 'ssh', target: 'test'}
doautocmd <nomodeline> BufEnter
assert_equal('/remote', g:VimrcCachedRoot())
assert_false(Has('git_project_hunks'))
assert_true(Has('terminal_project'))
assert_equal(TMP, g:checked_root)
VimrcAction simple_terminal_project
assert_equal(['', false], get(g:, 'terminal_action', []))
VimrcAction simple_terminal_project_pick
assert_equal(['', true], get(g:, 'terminal_action', []))
g:terminal_root = '/different'
assert_false(Has('terminal_project_pick'))
delfunction g:SimpleRemoteProjectRoot

# Only the matching live remote connection may reload a clean virtual file.
enew!
file remote:///src/a.md
setlocal buftype=acwrite filetype=markdown
command! SimpleRemoteReload echo 'reload'
command! SimpleRemoteCancelReload echo 'cancel'
g:simpleremote_workspace = {id: 2, root: '/src', kind: 'ssh', target: 'test'}
g:simpleremote_status = 'ready'
b:vimrc_remote = {path: '/src/a.md', uri: bufname(), generation: 1}
assert_false(Has('remote_reload'))
b:vimrc_remote.generation = 2
assert_true(Has('remote_reload'))
assert_false(Has('git_pick_status'))
assert_false(Has('finder_buffers_grep'))
setlocal modified
assert_false(Has('remote_reload'))
setlocal nomodified
b:vimrc_remote_write_state = {status: 'pending'}
assert_false(Has('remote_reload'))
unlet b:vimrc_remote_write_state
b:vimrc_remote_read = {reload: true, generation: 2}
assert_false(Has('remote_reload'))
assert_true(Has('remote_cancel_reload'))
g:simpleremote_status = 'disconnected'
assert_false(Has('remote_cancel_reload'))

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
