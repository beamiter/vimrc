vim9script

set nomore

const ROOT = g:vimrc_root
# Exercise editing actions on a writable copy, including when JVide is
# installed read-only. Keep the original basename for filetype detection.
const FIXTURE = tempname() .. '/.vimrc'
mkdir(fnamemodify(FIXTURE, ':h'), 'p')
writefile(readfile(ROOT .. '/.vimrc', 'b'), FIXTURE, 'b')
execute 'edit ' .. fnameescape(FIXTURE)
assert_equal('NONE', &viminfofile)

# Ex mode does not emit VimEnter automatically; reproduce normal startup.
doautocmd VimEnter
sleep 150m

assert_equal(1, get(g:, 'vimrc_plugins_ready', 0))
assert_equal(1, count(split(&runtimepath, '\\\@<!,'), escape(ROOT .. '/runtime', ',*?[{$')))
assert_equal([], filter(split(&runtimepath, ','), (_, path) => path =~# '/plugged/simple'))
for command_name in [
      'PlugStatus',
      'SimpleFinderFiles',
      'SimpleTree',
      'SimpleLineHealth',
      'SimpleMinimapHealth',
      'SimpleStartify',
      'Startify',
      'SimpleCopyStatus',
      'SimpleCommentHealth',
      'SimpleMotionHealth',
      'SimplePairsHealth',
      'SimpleEditHealth',
      'SimpleMultiHealth',
      'SimpleEditorConfigHealth',
      'SimpleTerminalHealth',
      'JVideDebug',
      'SimplePreviewStart',
      'SimplePreviewOpen',
      'SimplePreviewStatus',
      'SimplePreviewStop',
      'TsHlStatus',
      'SimpleCC',
    ]
  assert_equal(2, exists(':' .. command_name), command_name)
endfor

# Web 预览保持显式启动，pv 子组不覆盖原有 Markdown 键位。
assert_equal('idle', simplepreview#Status().state)
for [key, cmd] in items({s: 'Start', o: 'Open', i: 'Status', l: 'Logs', x: 'Stop'})
  assert_equal('<Cmd>SimplePreview' .. cmd .. '<CR>', maparg('<Space>pv' .. key, 'n'))
endfor
assert_equal('<Plug>(simplemarkdown-toggle)', maparg('<Space>pp', 'n'))
assert_equal('<Plug>(simplemarkdown-external)', maparg('<Space>pb', 'n'))

# Every diagnostic command must exist even on a source-only checkout.
for [name, row] in items(g:VimrcPluginHealth())
  assert_equal(2, exists(':' .. row.command), name .. ': ' .. row.command)
  assert_true(index(['ready', 'backend'], row.reason) >= 0, name .. ': ' .. row.detail)
endfor
# Exercise the bridge's 128-item input limit in a real plugin environment.
var original_ft = &filetype
setlocal filetype=markdown
var issue = {bufnr: bufnr(), lnum: 1, text: 'match'}
setqflist([issue])
setloclist(0, [issue])
var catalog = mapnew(g:VimrcWorkbenchActions(), (_, entry) => entry.id)
var advertised = g:VimrcWorkbenchCapabilities()
assert_equal(sort(copy(catalog)), sort(copy(advertised)), 'no local actions are dropped')
for id in ['simple_workbench', 'simple_actions', 'simple_quick_open', 'simple_problems',
    'simple_file_items', 'simple_test_setup', 'simple_inspector',
    'simple_changes', 'simple_compare_select', 'simple_todos', 'simple_replace',
    'definition', 'hover', 'references', 'format']
  assert_true(index(advertised[: 127], id) >= 0, 'missing bridge action ' .. id)
endfor
assert_true(index(advertised[: 143], 'simple_peek_text') >= 0, 'missing project preview')
if get(g:, 'simplefinder_initial_query', 0) == 1
  assert_true(len(advertised) > 128, 'fixture must exercise the bridge limit')
endif
setloclist(0, [], 'f')
setqflist([], 'f')
&l:filetype = original_ft
var actions = g:VimrcWorkbenchCapabilities()
assert_equal(len(actions), len(uniq(sort(copy(actions)))))
for action in ['simple_finder_lines', 'simple_finder_resume', 'simple_finder_help',
      'simple_motion', 'simple_start', 'simple_minimap', 'simple_pairs', 'simple_multi_all', 'simple_replace', 'simple_changes',
      'simple_timeline', 'simple_timeline_undo',
      'simple_copy_location', 'simple_edit_health', 'simple_editorconfig_info',
      'simple_treesitter_outline', 'simple_remote_recent', 'simple_key_conflicts',
      'simple_preview_status', 'simple_preview_logs', 'simple_problems', 'simple_problems_errors']
  assert_true(index(actions, action) >= 0, action)
endfor
assert_equal(-1, index(actions, 'simple_preview_stop'))
assert_equal('quick-open', g:simplewhichkey_map.f.j)
assert_equal('<Cmd>VimrcActions +<CR>', maparg('<Space>vF', 'n'))
assert_equal('<Cmd>VimrcTaskFind<CR>', maparg('<Space>tO', 'n'))
assert_equal('<Cmd>VimrcActions @multi SimpleMultiTransform<CR>', maparg('<Space>xT', 'n'))
assert_equal('<Cmd>VimrcTodos<CR>', maparg('<Space>sT', 'n'))
for [key, name] in items({cF: 'sort-field', cG: 'sort-field-desc', cE: 'align', cA: 'sort', cD: 'sort-desc', cZ: 'unique'})
  assert_equal('<Plug>(simpleedit-' .. name .. ')', maparg('<Space>' .. key, 'x'))
endfor
for [key, name] in items({
    'fA': 'finder_related',
    'fW': 'finder_windows',
    'gV': 'git_pick_diff',
    'x+': 'multi_increment',
    'x-': 'multi_decrement',
    'cF': 'edit_sort_field',
    'cG': 'edit_sort_field_desc',
    'gK': 'git_pick_log',
    'gJ': 'git_pick_file_log',
    'qg': 'tree_filter_git',
    'qG': 'tree_filter_staged',
    'l]': 'next_project_diagnostic',
    'l[': 'prev_project_diagnostic',
    'xN': 'multi_number',
    'cE': 'edit_align',
    fC: 'finder_changes', tC: 'treesitter_scope',
    cA: 'edit_sort', cD: 'edit_sort_desc', cZ: 'edit_unique',
    pA: 'markdown_project_tasks', vP: 'key_prefixes',
    jb: 'motion_bookmark', jn: 'motion_bookmark_next', jp: 'motion_bookmark_prev',
    jB: 'motion_bookmarks', jL: 'motion_bookmark_locations',
    qv: 'tree_filter_quickfix', qV: 'tree_filter_locations',
    qC: 'tree_clear_filter', gQ: 'git_project_hunks', tP: 'terminal_project', tW: 'terminal_project_pick'})
  assert_equal('<Cmd>VimrcAction simple_' .. name .. '<CR>', maparg('<Space>' .. key, 'n'))
endfor
assert_equal('<Cmd>VimrcGo<CR>', maparg('<Space>fj', 'n'))
assert_equal('<Cmd>VimrcAction simple_copy_snippet<CR>', maparg('<Space>cy', 'n'))
assert_equal('<Plug>(SimpleCopySnippet)', maparg('<Space>cy', 'x'))
assert_equal('<Cmd>VimrcAction simple_multi_undo<CR>', maparg('<Space>xU', 'n'))
assert_equal('idle', simplepreview#Status().state)
assert_equal('<Cmd>VimrcActions<CR>', maparg('<Space>vA', 'n'))
assert_equal('<Cmd>VimrcAction simple_finder_lines<CR>', maparg('<Space>fl', 'n'))
assert_equal('<Cmd>VimrcAction simple_copy_location<CR>', maparg('<Space>cP', 'n'))
assert_equal('<Cmd>VimrcAction simple_problems<CR>', maparg('<Space>lD', 'n'))
assert_equal('<Cmd>VimrcAction simple_problems_errors<CR>', maparg('<Space>lE', 'n'))
assert_equal('<Cmd>VimrcPeek definition<CR>', maparg('<Space>lv', 'n'))
assert_equal('<Cmd>VimrcPeek references<CR>', maparg('<Space>lV', 'n'))
assert_equal('peek-definition', g:simplewhichkey_map.l.v)
assert_equal('peek-references', g:simplewhichkey_map.l.V)
assert_equal('<Cmd>VimrcRenamePreview<CR>', maparg('<Space>lN', 'n'))
assert_equal('preview-symbol-rename', g:simplewhichkey_map.l.N)
assert_equal('preview-format', g:simplewhichkey_map.l['='])
assert_equal('preview-organize-imports', g:simplewhichkey_map.l.O)
assert_equal('preview-quick-fixes', g:simplewhichkey_map.l.A)
assert_equal('<Cmd>VimrcFormatPreview<CR>', maparg('<Space>l=', 'n'))
assert_equal('<Cmd>call g:VimrcFormatVisual()<CR>', maparg('<Space>l=', 'x'))
assert_equal('<Cmd>VimrcImportsPreview<CR>', maparg('<Space>lO', 'n'))
assert_equal('<Cmd>VimrcFixPreview<CR>', maparg('<Space>lA', 'n'))
assert_equal('review-git-changes', g:simplewhichkey_map.g.R)
assert_equal('review-staged-changes', g:simplewhichkey_map.g.S)
assert_equal('review-git-conflicts', g:simplewhichkey_map.g.C)
assert_equal('resolve-merge-conflicts', g:simplewhichkey_map.g.M)
assert_equal('file-timeline', g:simplewhichkey_map.g.T)
assert_equal('undo-history', g:simplewhichkey_map.f.U)
assert_equal('restore-from-disk', g:simplewhichkey_map.f.H)
assert_equal('restore-from-index', g:simplewhichkey_map.g.I)
assert_equal('restore-from-head', g:simplewhichkey_map.g.B)
assert_equal('search-actions', g:simplewhichkey_map.v.A)
assert_equal('find-buffer-lines', g:simplewhichkey_map.f.l)
assert_equal('replace-in-project', g:simplewhichkey_map.s.r)
assert_equal('undo-project-replace', g:simplewhichkey_map.s.u)
assert_equal('review-unsaved-files', g:simplewhichkey_map.f.c)
assert_equal('compare-with-disk', g:simplewhichkey_map.f.D)
assert_equal('review-applied-replacements', g:simplewhichkey_map.s.c)
assert_equal('<Cmd>VimrcReplace<CR>', maparg('<Space>sr', 'n'))
assert_equal('<Cmd>call g:VimrcReplaceVisual()<CR>', maparg('<Space>sr', 'x'))

# SimpleCC exposes its diagnostic cache even in a snapshot with no LSP
# daemon. Opening and cancelling the picker must leave both lists untouched.
assert_equal(simplecc#DiagnosticSnapshot(bufnr()), g:VimrcWorkbenchDiagnostics())
var origin = [win_getid(), bufnr(), getpos('.')]
var lists = [getqflist({id: 0, changedtick: 0}), getloclist(0, {id: 0, changedtick: 0})]
feedkeys(g:mapleader .. 'lE', 'xt')
var panels = filter(popup_list(), (_, id) => getwinvar(id, 'vimrc_problems', false))
assert_equal(1, len(panels))
feedkeys("\<Esc>", 'xt')
assert_equal([], filter(popup_list(), (_, id) => getwinvar(id, 'vimrc_problems', false)))
# The terminal protocol adds a data-bearing capability outside the action
# catalog. An old 80-character UI limit must not clip a pasted query.
var pasted = repeat('问题', 42) .. '|let g:injected=1'
assert_true(g:VimrcWorkbenchQuery('=' .. pasted))
panels = filter(popup_list(), (_, id) => getwinvar(id, 'vimrc_problems', false))
assert_equal(1, len(panels))
assert_true(stridx(popup_getoptions(panels[0]).title, pasted) >= 0)
feedkeys("\<Esc>", 'xt')
assert_false(exists('g:injected'))
assert_equal(origin, [win_getid(), bufnr(), getpos('.')])
assert_equal(lists, [getqflist({id: 0, changedtick: 0}), getloclist(0, {id: 0, changedtick: 0})])

SimplePairsDisable
assert_true(b:simplepairs_disable)
VimrcAction simple_pairs
assert_false(b:simplepairs_disable)
SimplePairsToggle
assert_true(b:simplepairs_disable)
SimplePairsEnable
assert_false(b:simplepairs_disable)

# 健康命令不能只存在，还必须端到端跑通：任何一个抛异常都说明套件装配有问题。
for health_command in [
      'SimpleCommentHealth',
      'SimpleMotionHealth',
      'SimplePairsHealth',
      'SimpleEditHealth',
      'SimpleMultiHealth',
      'SimpleEditorConfigHealth',
      'SimpleTerminalHealth',
      'SimpleLineHealth',
      'SimpleMinimapHealth',
      'SimpleGitHealth',
      'SimpleMarkdownHealth',
      'SimpleCCHealth',
    ]
  var health_error = ''
  try
    execute health_command
  catch
    health_error = v:exception
  endtry
  assert_equal('', health_error, health_command)
endfor

# 启动与健康检查全程必须安静：:messages 里不允许出现 Vim 错误。
for message_line in split(execute('messages'), "\n")
  assert_notmatch('^E\d\+:', message_line)
endfor

# 启动页保留 startify filetype/命令兼容，但实际 UI 每次从 SimpleStartify 的
# renderer 池抽取，并保证紧邻两次不重复。
Startify
assert_equal('startify', &filetype)
assert_equal(1, get(b:, 'simplestartify', 0))
var first_start_style = get(b:, 'simplestartify_style', '')
assert_true(index(g:simplestartify_styles, first_start_style) >= 0)
SimpleStartifyNextStyle
assert_notequal(first_start_style, get(b:, 'simplestartify_style', ''))
execute 'edit ' .. fnameescape(FIXTURE)

# Explicit SimpleCC mappings must not inherit the upstream trailing-space bug.
assert_equal(
      '<Plug>(simplecc-outline)',
      maparg('<Space>lo', 'n'))
assert_equal(
      '<Plug>(simplecc-inlay-hints)',
      maparg('<Space>ih', 'n'))
assert_equal('', maparg('s', 'n'))
assert_equal('', maparg('(', 'n'))
assert_equal('', maparg(')', 'n'))
assert_equal('', maparg('gd', 'n'))
assert_equal('', maparg('gr', 'n'))
assert_equal('', maparg('gi', 'n'))
assert_equal('', maparg('<F12>', 'n'))
assert_equal('', maparg('<C-g>s', 'i'))
assert_notequal('<Plug>(simplecc-select-tab)', maparg('<Tab>', 'i'))

# 前缀提示：SimpleWhichKey 必须接管前缀键本身，且不碰前缀下的映射。
for [prefix, mode] in [['<Space>', 'n'], ['<C-w>', 'n'], ['g', 'n'], ['z', 'n'],
      ['[', 'n'], [']', 'n'], ['"', 'n'], ['<Space>', 'x']]
  assert_match('simplewhichkey#Start', maparg(prefix, mode), prefix .. ' ' .. mode)
endfor
assert_equal('<Cmd>SimpleFinderFiles<CR>', maparg('<Space>ff', 'n'))
# 描述来自 g:simplewhichkey_map；面板里 <C-w> 和 ] 要同时有原生命令和映射。
var leader_hints = simplewhichkey#Keys('n', '<leader>')
assert_equal('+git', get(get(leader_hints, 'g', {}), 'desc', ''))
assert_equal('+lsp', get(get(leader_hints, 'l', {}), 'desc', ''))
assert_false(has_key(leader_hints, '1'))
assert_equal('split-vertical',
      get(get(simplewhichkey#Keys('n', '<C-w>'), 'v', {}), 'desc', ''))
var forward_hints = simplewhichkey#Keys('n', ']')
assert_equal('SimpleGitHunkNext', get(get(forward_hints, 'g', {}), 'desc', ''))
assert_equal('next-diff-change', get(get(forward_hints, 'c', {}), 'desc', ''))

# LSP-like native overrides are buffer-local and disappear with the filetype.
&l:filetype = 'rust'
g:VimrcConfigureFiletype()
assert_equal('<Plug>(simplecc-definition)', maparg('gd', 'n'))
assert_equal('<Plug>(simplecc-references)', maparg('gr', 'n'))
assert_equal('<Plug>(simplecc-implementation)', maparg('gi', 'n'))
assert_equal('<Plug>(simplecc-select-tab)', maparg('<Tab>', 'i'))
assert_equal('<Plug>(simplecc-definition)', maparg('<F12>', 'n'))
assert_equal('<Plug>(simplecc-references)', maparg('<S-F12>', 'n'))
assert_equal('<Plug>(simplecc-rename)', maparg('<F2>', 'n'))
assert_equal('<Cmd>SimpleCCSignatureHelp<CR>', maparg('<C-g>s', 'i'))
for key in ['<C-g>f', '<C-g>b', '<C-g>q']
  assert_equal(1, maparg(key, 'i', false, true).expr)
  assert_equal(1, maparg(key, 'i', false, true).buffer)
endfor
assert_equal('<Plug>(simplecc-format)', maparg('<leader>cf', 'x'))
&l:filetype = 'vim'
g:VimrcConfigureFiletype()
assert_equal('', maparg('gd', 'n'))
assert_equal('', maparg('gr', 'n'))
assert_equal('', maparg('gi', 'n'))
assert_notequal('<Plug>(simplecc-select-tab)', maparg('<Tab>', 'i'))

# Completion confirmation and SimplePairs newline expansion share Enter.
doautocmd InsertEnter
var enter_map = maparg('<CR>', 'i', false, true)
assert_true(get(enter_map, 'expr', 0))
assert_match('simplecc#SelectEnterKey', get(enter_map, 'rhs', ''))
assert_match('simplepairs#Enter', get(enter_map, 'rhs', ''))

enew
noautocmd setlocal filetype=julia
g:VimrcConfigureFiletype()
# SimpleEdit 的 Unicode 补全挂到 <C-x><C-u>，Tab 展开由 SimpleCC 原生组合。
assert_equal('simpleedit#UnicodeComplete', &l:completefunc)
setlocal virtualedit=onemore
setline(1, 'x = \alpha')
cursor(1, strlen(getline(1)) + 1)
assert_equal(repeat("\<BS>", 6) .. 'α', simplecc#SelectTabKey(),
      'SimpleEdit Unicode expansion was not composed into SimpleCC Tab')
setlocal virtualedit=block
execute 'edit ' .. fnameescape(FIXTURE)

# All migrated mappings point at simple* implementations.
assert_match('simplecomment', maparg('<Space>cc', 'n'))
assert_match('simplecomment', maparg('gc', 'n'))
assert_match('simplecomment', maparg('gcc', 'n'))
assert_match('simplemotion', maparg('<Space>jj', 'n'))
assert_equal('<Cmd>SimpleTerminalToggle<CR>', maparg('<Space>tt', 'n'))
assert_equal('<Cmd>SimpleTerminalKill<CR>', maparg('<Space>tk', 'n'))
assert_match('SendLinesToTerminal', maparg('<Space>tx', 'n'))
assert_match('SendLinesToTerminal', maparg('<Space>tx', 'x'))
assert_match('simplemulti', maparg('<C-n>', 'n'))
assert_equal('<Cmd>SimpleMultiRemove<CR>', maparg('<Space>xr', 'n'))

# SimpleLine must not steal sidebar-specific statuslines.
VimrcInspector
assert_equal('vimrcinspector', &filetype)
assert_match('Inspector', &l:statusline)
assert_false(&modifiable)
VimrcInspector
assert_equal(FIXTURE, expand('%:p'))

execute 'SimpleTree ' .. fnameescape(ROOT)
sleep 100m
var tree_status = ''
var edit_winid = 0
for info in getwininfo()
  var ft = getbufvar(info.bufnr, '&filetype')
  if ft ==# 'simpletree'
    tree_status = gettabwinvar(info.tabnr, info.winnr, '&statusline')
  elseif getbufvar(info.bufnr, '&buftype') ==# ''
    edit_winid = info.winid
  endif
endfor
assert_equal('%{simpletree#StatusLine()}', tree_status)

if edit_winid > 0
  win_gotoid(edit_winid)
endif
SimpleMinimapOpen
sleep 100m
var minimap_status = ''
for info in getwininfo()
  if getbufvar(info.bufnr, '&filetype') ==# 'simpleminimap'
    minimap_status = gettabwinvar(info.tabnr, info.winnr, '&statusline')
  endif
endfor
# 断言规范值而不是字面量：minimap 自己会在 BufWinEnter/WinEnter 上重新断言窗口
# 选项，这里要验的是"SimpleLine 改写之后它确实被恢复了"，而不是复制一份字面量
# 等着两边漂移。
assert_equal(simpleminimap#StatuslineExpr(), minimap_status)
assert_notequal('', minimap_status)

# 更新提示接在 SimpleLine 的用户段位上：落后时渲染，最新时消失。
# Headless sidebars can leave fewer than 30 cells. Compact mode omits user segments.
var compact_width = g:simpleline_compact_width
g:simpleline_compact_width = 0
g:vimrc_update_status = {upstream: 'origin/master', ahead: 0, behind: 3}
var behind_status = simpleline#ActiveStatusline()
assert_match('SimpleLineDiagWarn# 󰚰 3 ', behind_status)
g:vimrc_update_status = {upstream: 'origin/master', ahead: 0, behind: 0}
assert_notmatch('󰚰', simpleline#ActiveStatusline())
g:vimrc_update_status = {}
g:simpleline_compact_width = compact_width

g:VimrcHealth()
assert_equal(0, get(get(g:, 'vimrc_health_last', {}), 'fail', -1))

# Late remaps should not keep the stock WhichKey hint or lose a user label.
assert_equal('toggle-bookmark', g:simplewhichkey_map.j.b)
nnoremap <leader>jb <Cmd>echo 'local'<CR>
nnoremap <leader>sT <Cmd>echo 'custom'<CR>
g:simplewhichkey_map.s.T = 'custom'
g:VimrcCheckLocalMappings()
assert_false(has_key(g:simplewhichkey_map.j, 'b'))
assert_equal('custom', g:simplewhichkey_map.s.T)
assert_equal('next-bookmark', g:simplewhichkey_map.j.n)

delete(fnamemodify(FIXTURE, ':h'), 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
