vim9script

set nomore
const ROOT = g:vimrc_root

def Panel(): number
  var id = get(filter(popup_list(), (_, win) => getwinvar(win, 'vimrc_actions', false)), 0, 0)
  assert_true(id > 0 && !empty(popup_getpos(id)), 'expected a visible palette')
  return id
enddef

def Lines(): list<string>
  return getbufline(winbufnr(Panel()), 1, '$')
enddef

def Called(name: string)
  g:palette_called = name
enddef

assert_equal(2, exists(':VimrcActions'))
assert_equal('<Cmd>VimrcActions<CR>', maparg(g:mapleader .. 'vA', 'n'))

enew
file source.txt
setline(1, ['unsaved', 'two'])
cursor(2, 2)
setreg('"', 'intact')
redraw
var before = winsaveview()
command! SimpleFinderFiles call Called('files')
command! SimpleFinderLines call Called('lines')
command! SimpleFinderJumps call Called('jumps')
command! SimpleFinderQuickfix call Called('quickfix')
command! SimpleFinderLoclist call Called('loclist')
command! SimpleGitStatus call Called('git')
command! SimpleCCDefinition call Called('definition')

nnoremap <leader>ff <Cmd>SimpleFinderFiles<CR>
nnoremap <leader>fJ <Cmd>VimrcAction simple_finder_jumps<CR>
nnoremap <leader>fl <Cmd>SimpleFinderLines<CR>
nnoremap <buffer> <expr> <leader>fl g:unreadable_mapping
VimrcActions
assert_equal(19, len(Lines()))
assert_match('动作面板.*F1.*1/19', popup_getoptions(Panel()).title)
assert_match('JVideColor\s\+Space co', join(Lines()))
assert_match('JVideColorToggle\s\+Space cO', join(Lines()))
assert_match('JVidePeek\s\+Space sP', join(Lines()))
assert_match('JVideFile\s\+Space vf', join(Lines()))
assert_match('VimrcTestSetup\s\+Space Ts', join(Lines()))
assert_match('VimrcInspector\s\+Space vi', join(Lines()))
assert_match('VimrcTodos', join(Lines()))
assert_match('VimrcTimeline\s\+Space gT', join(Lines()))
assert_match('VimrcTimeline undo\s\+Space fU', join(Lines()))
assert_notmatch('VimrcRestore', join(Lines()), 'unsaved new files have no disk version')
assert_match('VimrcChanges\s\+Space fc', join(Lines()))
assert_match('VimrcDiff\s\+Space fD', join(Lines()))
assert_match('VimrcReplace\s\+Space sr', join(Lines()))
assert_match('SimpleFinderFiles\s\+Space ff$', Lines()[0])
assert_notmatch('Space fl', join(Lines()), 'shadowed mapping must not be suggested')
feedkeys("\<Esc>", 'xt')
nunmap <buffer> <leader>fl
VimrcActions
assert_match('Space fl', join(Lines()), 'cached presentation observes a removed override')
feedkeys("\<Esc>", 'xt')
nnoremap <buffer> <expr> <leader>fl g:unreadable_mapping
VimrcActions
assert_notmatch('Space fl', join(Lines()), 'the new expression must never be evaluated')
assert_match('SimpleFinderJumps\s\+Space fJ$', Lines()[2])
feedkeys("\<Esc>", 'xt')

# Pin and unpin before any history exists. Neither the fuzzy ranking nor
# a promoted marker may leak into the original order or the next opening.
VimrcActions finder
var original_finder = Lines()
assert_equal(3, len(original_finder))
feedkeys("\<End>\<C-F>", 'xt')
var pinned_finder = '+' .. strpart(original_finder[-1], 1)
assert_equal(pinned_finder, Lines()[0])
assert_match('finder.*1/3', popup_getoptions(Panel()).title)
feedkeys("\<C-U>+@finder Fndr", 'xt')
assert_equal([pinned_finder], Lines())
feedkeys("\<C-F>", 'xt')
assert_equal([], g:vimrc_action_favorites)
assert_match('无匹配收藏', Lines()[0])
assert_false(popup_getoptions(Panel()).cursorline)
feedkeys("\<F1>\<End>\<Esc>", 'xt')
assert_match('无匹配收藏', Lines()[0])
assert_equal([], g:vimrc_action_favorites)
feedkeys("\<C-U>finder", 'xt')
assert_equal(original_finder, Lines())
feedkeys("\<Esc>", 'xt')
unlet g:vimrc_action_favorites
VimrcActions finder
assert_equal(original_finder, Lines())
feedkeys("\<Esc>", 'xt')

VimrcActions
feedkeys("git 状态", 'xt')
assert_equal(1, len(Lines()))
assert_match('SimpleGitStatus', Lines()[0])
feedkeys("\<CR>", 'xt')
assert_equal('git', get(g:, 'palette_called', ''))
assert_equal([], popup_list())
assert_equal(before, winsaveview())
assert_equal('intact', getreg('"'))
assert_equal(['unsaved', 'two'], getline(1, '$'))
assert_true(&modified)

VimrcActions
assert_match('^\* .*SimpleGitStatus', Lines()[0])
feedkeys("SfF", 'xt')
assert_match('SimpleFinderFiles', Lines()[0])
feedkeys("\<C-U>查文 PROJECT", 'xt')
assert_match('SimpleFinderFiles', Lines()[0])
feedkeys(" bogus\<C-W>", 'xt')
assert_match('SimpleFinderFiles', Lines()[0])
feedkeys("\<C-U>Fndr\<End>", 'xt')
assert_equal(3, len(filter(Lines(), (_, row) => row =~# 'SimpleFinder')))
assert_equal(len(Lines()), line('.', Panel()))
feedkeys("\<Home>", 'xt')
assert_equal(1, line('.', Panel()))
feedkeys("\<Esc>", 'xt')
VimrcActions finder
assert_equal(3, len(Lines()))
feedkeys("\<C-N>\<CR>", 'xt')
assert_equal('lines', get(g:, 'palette_called', ''))

# Search text is always data. No result must never accept the last selection.
VimrcActions git | g:palette_called = 'injected'
assert_match('无匹配', Lines()[0])
feedkeys("\<CR>", 'xt')
assert_equal('lines', g:palette_called)
feedkeys("\<C-U>JumpS中\<BS>", 'xt')
assert_equal(1, len(Lines()))
feedkeys("\<CR>", 'xt')
assert_equal('jumps', g:palette_called)
VimrcActions finder
assert_match('^\* .*SimpleFinderJumps', Lines()[0])
assert_match('^\* .*SimpleFinderLines', Lines()[1])
feedkeys("\<Tab>\<Tab>\<S-Tab>\<Esc>", 'xt')
assert_equal('jumps', g:palette_called)
assert_equal([], popup_list())
VimrcActions ff
assert_match('SimpleFinderFiles', Lines()[0], 'initials beat a recent literal like "buffer"')
feedkeys("\<Esc>", 'xt')
VimrcActions Space fJ
assert_match('SimpleFinderJumps', Lines()[0])
feedkeys("\<Esc>", 'xt')
command! PlugStatus call Called('plug')
VimrcActions git 状态
assert_equal(1, len(Lines()), 'literal results suppress weak fuzzy matches')
assert_match('SimpleGitStatus', Lines()[0])
feedkeys("\<Esc>", 'xt')
delcommand PlugStatus

# A new menu recomputes availability. An old menu must never bypass the
# dispatcher's guard, or target a changed source, even in another split.
VimrcActions git
g:vimrc_workbench_disabled_actions = ['simple_git_status']
feedkeys("\<CR>", 'xt')
assert_equal('jumps', g:palette_called)
VimrcActions git
assert_match('无匹配', Lines()[0])
unlet g:vimrc_workbench_disabled_actions
VimrcActions git
assert_equal(1, len(popup_list()))
setline(1, 'changed')
feedkeys("\<CR>", 'xt')
assert_equal('jumps', g:palette_called)
VimrcActions git
split
feedkeys("\<CR>", 'xt')
assert_equal('jumps', g:palette_called)
close
VimrcActions git
delcommand SimpleGitStatus
feedkeys("\<CR>", 'xt')
assert_equal('jumps', g:palette_called)
assert_equal([], popup_list())

# History reflects successful dispatch, not stale, failed or cancelled actions.
command! SimpleFinderFiles throw 'dispatch failed'
VimrcActions simple_files
feedkeys("\<CR>", 'xt')
command! SimpleGitHunkUndo call Called('unexpected discard')
b:simplegit_status_dict = {changed: 1}
setlocal nomodified
VimrcActions simple_git_undo_hunk
feedkeys("\<CR>", 'xt')
assert_equal('jumps', g:palette_called, 'confirmation defaults to cancel')
VimrcActions
assert_match('^\* .*SimpleFinderJumps', Lines()[0])
assert_equal(2, len(filter(Lines(), (_, row) => row =~# '^\*')))
feedkeys("\<Esc>", 'xt')
setlocal modified
unlet b:simplegit_status_dict

# Distinguish variants of one command, even when a longer match is recent.
setlocal filetype=python
b:simplecc_diag_counts = {error: 1}
command! -nargs=? SimpleCCDiagnostics call Called('diag' .. <q-args>)
nnoremap <leader>de <Cmd>SimpleCCDiagnostics<CR>
VimrcActions simple_diagnostics_errors
assert_match('SimpleCCDiagnostics error', Lines()[0])
assert_notmatch('Space de', Lines()[0])
feedkeys("\<CR>", 'xt')
assert_equal('diagerror', g:palette_called)
VimrcActions SIMPLECCDIAGNOSTICS
assert_match('SimpleCCDiagnostics\s\+Space de$', Lines()[0])
assert_match('^\* .*SimpleCCDiagnostics error', Lines()[1])
feedkeys("\<Esc>", 'xt')
VimrcActions simple_diagnostics
assert_match('SimpleCCDiagnostics\s\+Space de$', Lines()[0])
feedkeys("\<Esc>", 'xt')
for action in ['definition', 'simple_diagnostics', 'simple_finder_lines', 'simple_finder_jumps']
  execute 'VimrcActions ' .. action
  feedkeys("\<CR>", 'xt')
endfor
VimrcActions
assert_equal(5, len(filter(Lines(), (_, row) => row =~# '^\*')), 'recent IDs are unique')
assert_match('^\* .*SimpleFinderJumps', Lines()[0])
feedkeys("\<Esc>", 'xt')
command! SimpleFinderFiles call Called('files')
VimrcActions simple_files
feedkeys("\<CR>", 'xt')
VimrcActions
assert_equal(5, len(filter(Lines(), (_, row) => row =~# '^\*')), 'only five recent IDs retained')
assert_match('^\* .*SimpleFinderFiles', Lines()[0])
assert_equal(-1, match(Lines(), '^\* .*SimpleCCDiagnostics error'))
feedkeys("\<Esc>", 'xt')

# Favorites never execute text from user configuration. They are kept by ID
# even when the provider disappears, and remain subject to current scope.
assert_equal('<Cmd>VimrcActions +<CR>', maparg(g:mapleader .. 'vF', 'n'))
feedkeys(g:mapleader .. 'vF', 'xt')
assert_match('无匹配收藏', Lines()[0])
feedkeys("\<C-F>\<CR>\<Esc>", 'xt')
assert_false(exists('g:vimrc_action_favorites'))
g:vimrc_action_favorites = ['simple_files', 'simple_files', 'bad | let g:injected=1', 88]
VimrcActions
assert_match('^+ .*SimpleFinderFiles', Lines()[0])
assert_equal(1, len(filter(Lines(), (_, text) => text =~# 'SimpleFinderFiles')))
feedkeys("\<C-U>simple_finder_lines\<C-F>", 'xt')
assert_match('^+ .*SimpleFinderLines', Lines()[0])
assert_equal(['simple_finder_lines', 'simple_files'], g:vimrc_action_favorites)
feedkeys("\<Esc>", 'xt')
VimrcActions +@finder
assert_equal(2, len(Lines()))
feedkeys("\<End>\<C-F>", 'xt')
assert_equal(1, len(Lines()))
assert_match('SimpleFinderLines', Lines()[0])
feedkeys("\<CR>", 'xt')
assert_equal('lines', g:palette_called)
assert_false(exists('g:injected'))
VimrcActions +
g:vimrc_workbench_disabled_actions = ['simple_finder_lines']
g:palette_called = 'unchanged'
feedkeys("\<CR>", 'xt')
assert_equal('unchanged', g:palette_called)
VimrcActions +
assert_match('无匹配收藏', Lines()[0])
feedkeys("\<C-C>", 'xt')
unlet g:vimrc_workbench_disabled_actions
VimrcActions +
feedkeys("\<C-F>", 'xt')
assert_match('无匹配收藏', Lines()[0])
assert_equal([], g:vimrc_action_favorites)
feedkeys("\<C-U>", 'xt')
assert_notmatch('^+', Lines()[0])
feedkeys("\<Esc>", 'xt')
unlet g:vimrc_action_favorites

# Exercise the normal shortcut cache even when a test runner enables logging.
var logging = [&verbose, &verbosefile]
set verbose=0 verbosefile=

# Replacing a mapping at the same key, or shadowing it with a local
# expression whose RHS is identical, must not leave a stale hint.
nnoremap <buffer> ; <Cmd>VimrcAction simple_files<CR>
VimrcActions simple_files
assert_match(' ;$', Lines()[0])
feedkeys("\<Esc>", 'xt')
nnoremap <buffer> <expr> ; <Cmd>VimrcAction simple_files<CR>
VimrcActions simple_files
assert_notmatch(' ;$', Lines()[0])
feedkeys("\<Esc>", 'xt')
nnoremap <buffer> ; <Cmd>VimrcAction simple_finder_lines<CR>
VimrcActions simple_finder_lines
assert_match(' ;$', Lines()[0])
feedkeys("\<Esc>", 'xt')
nunmap <buffer> ;

# A local override must not hide a later global change in another buffer.
nnoremap ; <Cmd>SimpleFinderJumps<CR>
nnoremap <buffer> ; <Cmd>SimpleFinderLines<CR>
VimrcActions simple_finder_lines
assert_match(' ;$', Lines()[0])
feedkeys("\<Esc>", 'xt')
nnoremap ; <Cmd>SimpleFinderFiles<CR>
noautocmd new
VimrcActions simple_files
assert_match(' ;$', Lines()[0])
feedkeys("\<Esc>", 'xt')
noautocmd bwipeout!
VimrcActions simple_files
assert_notmatch(' ;$', Lines()[0])
feedkeys("\<Esc>", 'xt')
nunmap <buffer> ;
VimrcActions simple_files
assert_match(' ;$', Lines()[0])
feedkeys("\<Esc>", 'xt')
nunmap ;

# Changing only the width of the Chinese label must reflow cached rows.
if exists('*getcellwidths') && exists('*setcellwidths')
  var original_widths = getcellwidths()
  try
    for width in [1, 2]
      setcellwidths([[0x4e00, 0x9fff, width]])
      VimrcActions simple_files
      assert_equal(32, strdisplaywidth(matchstr(Lines()[0], '^.\{-}\zeSimpleFinderFiles')))
      feedkeys("\<Esc>", 'xt')
    endfor
  finally
    setcellwidths(original_widths)
  endtry
endif

# A fixed-width format alone can crop the binding after a wide Chinese
# label. Reflow the same filtered menu in place without losing the cursor.
var dimensions = [&lines, &columns]
try
  set lines=28 columns=110
  VimrcActions
  assert_match('JVideFile\s\+Space vf', join(Lines()))
  assert_true(max(mapnew(Lines(), (_, row) => strwidth(row))) <= 75)
  feedkeys("\<End>", 'xt')
  var chosen = line('.', Panel())
  assert_true(chosen > 4)
  for size in [[9, 49], [12, 20], [28, 110]]
    [&lines, &columns] = size
    doautocmd VimResized
    redraw
    var options = popup_getoptions(Panel())
    var pos = popup_getpos(Panel())
    var width = min([75, &columns - 5])
    assert_equal(width, options.maxwidth)
    assert_equal(min([16, &lines - 5]), options.maxheight)
    assert_equal(min([options.maxheight, chosen]), pos.core_height)
    assert_equal(chosen - pos.core_height + 1, pos.firstline)
    assert_true(max(mapnew(Lines(), (_, row) => strwidth(row))) <= width)
    assert_equal(chosen, line('.', Panel()))
    assert_match('Space vf', join(Lines()))
    if width >= 44
      assert_match('JVideFile\s\+Space vf', join(Lines()))
    endif
  endfor
  set columns=20
  doautocmd VimResized
  feedkeys('abcdef0123456789中文', 'xt')
  var title = popup_getoptions(Panel()).title
  assert_match('中文$', title)
  assert_true(strwidth(title) <= 15)
  assert_match('无匹配', Lines()[0])
  assert_true(strwidth(Lines()[0]) <= 15)
  feedkeys("\<Esc>", 'xt')
finally
  [&lines, &columns] = dimensions
endtry

# A command can appear after the map listing has already been indexed.
# Local overrides and command availability are still resolved on every open.
nnoremap <leader>fq <Cmd>SimpleFinderQuickfix<CR>
VimrcActions simple_finder_quickfix
assert_notmatch('Space fq', join(Lines()))
feedkeys("\<Esc>", 'xt')
setqflist([{text: 'visible'}])
VimrcActions simple_finder_quickfix
assert_match('SimpleFinderQuickfix.*Space fq', join(Lines()))
feedkeys("\<Esc>", 'xt')
setqflist([], 'f')
VimrcActions simple_finder_quickfix
assert_notmatch('Space fq', join(Lines()))
feedkeys("\<Esc>", 'xt')
nunmap <leader>fq
[&verbose, &verbosefile] = logging

# Hot reload closes just the workbench, preserving unrelated plugin popups.
var other = popup_create('other', {})
VimrcActions
execute 'source ' .. fnameescape(ROOT .. '/.vimrc')
assert_equal([other], popup_list())
popup_close(other)
g:vimrc_workbench_enable = false
VimrcActions
assert_equal([], popup_list())
g:vimrc_workbench_enable = true
nnoremap <leader>vA <Cmd>echo 'personal'<CR>
execute 'source ' .. fnameescape(ROOT .. '/config/workbench/mappings.vim')
assert_equal("<Cmd>echo 'personal'<CR>", maparg(g:mapleader .. 'vA', 'n'))

def Has(id: string): bool
  return index(g:VimrcWorkbenchCapabilities(), id) >= 0
enddef

# Presentation data is detached from the private dispatch table.
var entries = g:VimrcWorkbenchActions()
assert_equal(g:VimrcWorkbenchCapabilities(), mapnew(entries, (_, row) => row.id))
entries[0].command = 'Injected'
assert_equal('SimpleFinderFiles', g:VimrcWorkbenchActions()[0].command)
assert_false(Has('simple_finder_quickfix'))
assert_false(Has('simple_finder_loclist'))
setqflist([{text: 'first'}])
setloclist(0, [{text: 'second'}])
var qf = getqflist({changedtick: 0, id: 0})
var ll = getloclist(0, {changedtick: 0, id: 0})
assert_true(Has('simple_finder_quickfix'))
assert_true(Has('simple_finder_loclist'))
assert_equal(qf, getqflist({changedtick: 0, id: 0}))
assert_equal(ll, getloclist(0, {changedtick: 0, id: 0}))
new
setloclist(0, [], 'f')
assert_true(Has('simple_finder_quickfix'))
assert_false(Has('simple_finder_loclist'))
close
assert_true(Has('simple_finder_loclist'))

for command in ['SimplePairsToggle', 'SimpleCommentToggle', 'SimpleCopyLocation',
  'SimpleMultiAll', 'SimpleMultiClear', 'SimpleEditorConfigReload', 'TsHlInspect',
  'SimpleMarkdownLint', 'SimpleMarkdownFormatTable', 'SimpleFinderRemoteWorkspaces',
  'SimplePreviewStop', 'SimplePreviewImage', 'SimplePreviewVideo', 'SimplePreviewMediaStop']
  execute 'command! ' .. command .. ' call Called(' .. string(command) .. ')'
endfor
setlocal commentstring=#%s filetype=markdown
g:simpletreesitter_auto_enable_filetypes = ['markdown']
assert_true(Has('simple_treesitter_inspect'))
b:simpletreesitter_disable = 1
assert_false(Has('simple_treesitter_inspect'))
unlet b:simpletreesitter_disable
assert_false(Has('simple_remote_recent'))
assert_false(Has('simple_multi_clear'))
b:simplemulti_state = {items: [{}]}
assert_true(Has('simple_multi_clear'))
assert_true(Has('simple_editorconfig_reload'))
g:simpleeditorconfig_enable = false
assert_false(Has('simple_editorconfig_reload'))
var editable = ['simple_pairs', 'simple_comment', 'simple_multi_all', 'simple_markdown_table']
for id in editable
  assert_true(Has(id), id)
endfor
setlocal readonly
for id in editable
  assert_false(Has(id), id)
endfor
assert_true(Has('simple_markdown_lint'))
assert_true(Has('simple_copy_location'))
setlocal noreadonly
b:vimrc_large_file = 1
for id in editable + ['simple_markdown_lint', 'simple_treesitter_inspect',
    'simple_finder_resume', 'simple_finder_lines']
  assert_false(Has(id), id)
endfor
assert_true(Has('simple_multi_clear'))

# Listing actions may not load SimplePreview, open a browser, start a
# project or launch a media player. Use only a loaded provider's status.
const TMP = tempname()
mkdir(TMP .. '/autoload', 'p')
execute 'set runtimepath^=' .. fnameescape(TMP)
for provider in ['simplepreview', 'simplepreview_media']
  writefile(['vim9script', 'g:palette_loaded = true',
    'export def Status(): dict<any>', '  return g:' .. provider .. '_fixture', 'enddef'],
    TMP .. '/autoload/' .. provider .. '.vim')
endfor
enew!
file photo.JPG
assert_true(Has('simple_preview_image'))
assert_false(Has('simple_preview_video'))
assert_false(Has('simple_preview_stop'))
assert_false(Has('simple_preview_media_stop'))
assert_false(exists('g:palette_loaded'))
g:simplepreview_fixture = {state: 'stopping', restart_pending: true}
g:simplepreview_media_fixture = {state: 'running'}
execute 'source ' .. fnameescape(TMP .. '/autoload/simplepreview.vim')
execute 'source ' .. fnameescape(TMP .. '/autoload/simplepreview_media.vim')
assert_true(Has('simple_preview_stop'))
assert_true(Has('simple_preview_media_stop'))
assert_false(Has('simple_preview_image'))
g:simplepreview_media_fixture.state = 'idle'
file clip.webm
assert_true(Has('simple_preview_video'))
setlocal modified
assert_false(Has('simple_preview_video'))
setlocal nomodified
file remote:///clip.webm
assert_false(Has('simple_preview_video'))
setlocal buftype=acwrite
assert_false(Has('simple_preview_video'))
delete(TMP, 'rf')

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
