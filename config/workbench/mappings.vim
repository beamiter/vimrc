vim9script

var C = g:vimrc_context

# The local after-file may replace a mapping without setting its own
# description. Only remove a label that this script still owns.
var labels: list<list<string>> = []

def g:VimrcCheckLocalMappings()
  var descriptions = get(g:, 'simplewhichkey_map', {})
  if type(descriptions) != v:t_dict
    return
  endif
  for [key, expected, label] in labels
    var group = get(descriptions, key[0], {})
    if type(group) == v:t_dict && type(get(group, key[1], 0)) == v:t_string
        && group[key[1]] ==# label
        && maparg(g:mapleader .. key, 'n') !=# expected
      remove(group, key[1])
    endif
  endfor
enddef

# ============================================================================
# 原生键位
# ============================================================================

# 保存 / 配置 / 健康
nnoremap <silent> <leader>fs <Cmd>VimrcSave<CR>
nnoremap <silent> <leader>fS <Cmd>wall<CR>
nnoremap <silent> <leader>ve <Cmd>execute 'edit ' .. fnameescape(g:vimrc_root .. '/.vimrc')<CR>
nnoremap <silent> <leader>vr <Cmd>VimrcReload<CR>
nnoremap <silent> <leader>vh <Cmd>VimrcHealth<CR>
nnoremap <silent> <leader>vc <Cmd>VimrcUpdateCheck<CR>
nnoremap <silent> <leader>vu <Cmd>VimrcUpdate<CR>
nnoremap <silent> <leader>vs <Cmd>VimrcUpdateStop<CR>
nnoremap <silent> <leader>vp <Cmd>VimrcProfile<CR>
nnoremap <silent> <leader>vH <Cmd>VimrcHealth!<CR>
nnoremap <silent> <leader>vw <Cmd>VimrcWorkbench<CR>
nnoremap <leader>va :VimrcAction<Space>
if empty(maparg(g:mapleader .. 'vA', 'n'))
  nnoremap <silent> <leader>vA <Cmd>VimrcActions<CR>
endif
const LOCAL_KEYS = [
  ['co', 'JVideColor', 'pick-color'],
  ['cO', 'JVideColorToggle', 'toggle-color-preview'],
  ['vt', 'JVideTerminal', 'open-project-shell-window'],
  ['vT', 'JVideTerminals', 'choose-terminal-host'],
  ['vf', 'JVideFile', 'browse-this-file'],
  ['vi', 'VimrcInspector', 'toggle-file-inspector'],
  ['vI', 'VimrcInspectorFocus', 'focus-file-inspector'],
  ['wz', 'VimrcZoom', 'toggle-window-zoom'],
  ['fM', 'VimrcCompareSelect', 'select-for-compare'],
  ['fV', 'VimrcCompare', 'compare-with-selection'],
  ['fX', 'VimrcCompareClear', 'clear-comparison'],
  ['sT', 'VimrcTodos', 'project-todos'],
  ['fj', 'VimrcGo', 'quick-open'],
  ['vF', 'VimrcActions +', 'favorite-actions'],
  ['qt', 'QFToLL', 'quickfix-transfer'],
  ['qa', 'QFNew', 'quickfix-delta'],
  ['qr', 'QFSource', 'quickfix-source'],
  ['qT', 'LLToQF', 'loclist-transfer'],
  ['qA', 'LLNew', 'loclist-delta'],
  ['qR', 'LLSource', 'loclist-source'],
  ['qf', 'QFFilter', 'filter-quickfix-by-pattern'],
  ['qF', 'LLFilter', 'filter-locations-by-pattern'],
  ['qu', 'QFFiles', 'quickfix-first-per-file'],
  ['qU', 'LLFiles', 'locations-first-per-file'],
  ['qh', 'QFHistory', 'quickfix-history'],
  ['qH', 'LLHistory', 'location-list-history'],
  ['fc', 'VimrcChanges', 'review-unsaved-files'],
  ['fD', 'VimrcDiff', 'compare-with-disk'],
  ['fU', 'VimrcTimeline undo', 'undo-history'],
  ['fH', 'VimrcRestore', 'restore-from-disk'],
  ['sc', 'VimrcReplaceChanges', 'review-applied-replacements'],
  ['lk', 'JVideCalls incoming', 'incoming-calls'],
  ['lK', 'JVideCalls outgoing', 'outgoing-calls'],
  ['lv', 'VimrcPeek definition', 'peek-definition'],
  ['lV', 'VimrcPeek references', 'peek-references'],
  ['lN', 'VimrcRenamePreview', 'preview-symbol-rename'],
  ['l=', 'VimrcFormatPreview', 'preview-format'],
  ['lO', 'VimrcImportsPreview', 'preview-organize-imports'],
  ['lA', 'VimrcFixPreview', 'preview-quick-fixes'],
  ['gR', 'VimrcGitReview', 'review-git-changes'],
  ['gS', 'VimrcGitReview staged', 'review-staged-changes'],
  ['gC', 'VimrcGitReview conflict', 'review-git-conflicts'],
  ['gM', 'VimrcMerge', 'resolve-merge-conflicts'],
  ['gT', 'VimrcTimeline', 'file-timeline'],
  ['gI', 'VimrcRestore index', 'restore-from-index'],
  ['gB', 'VimrcRestore head', 'restore-from-head'],
  ['dd', 'JVideDebug panel', 'debug-panel'],
  ['db', 'JVideDebug breakpoint', 'debug-breakpoint'],
  ['df', 'JVideDebug file', 'debug-file'],
  ['dt', 'JVideDebug test', 'debug-test'],
  ['dc', 'JVideDebug continue', 'debug-continue'],
  ['dn', 'JVideDebug next', 'debug-next'],
  ['di', 'JVideDebug into', 'debug-into'],
  ['do', 'JVideDebug out', 'debug-out'],
  ['ds', 'JVideDebug stack', 'debug-stack'],
  ['dv', 'JVideDebug locals', 'debug-locals'],
  ['dw', 'JVideDebug pin', 'pin-debug-variable'],
  ['dl', 'JVideDebug output', 'debug-output'],
  ['dp', 'JVideDebug pause', 'debug-pause'],
  ['dx', 'JVideDebug stop', 'debug-stop'],
  ['Ts', 'VimrcTestSetup', 'choose-session-test-runner'],
  ['Tn', 'VimrcTestNearest', 'test-nearest'],
  ['Tf', 'VimrcTestFile', 'test-file'],
  ['Tp', 'VimrcTestProject', 'test-project'],
  ['Tl', 'VimrcTestLast', 'test-last'],
  ['Tr', 'VimrcTestResults', 'test-results'],
  ['Tj', 'VimrcTestNext', 'test-next'],
  ['Tk', 'VimrcTestPrev', 'test-prev'],
  ['tr', 'VimrcTask', 'run-project-task'],
  ['tR', 'VimrcTaskRerun', 'rerun-task'],
  ['tF', 'VimrcTaskRerunFailed', 'rerun-last-failed-task'],
  ['tH', 'VimrcTaskHistory', 'task-history'],
  ['tQ', 'VimrcTaskQuickfix', 'task-quickfix'],
  ['tD', 'VimrcTaskLocations', 'task-locations'],
  ['tO', 'VimrcTaskFind', 'search-task-output'],
  ['xT', 'VimrcActions @multi SimpleMultiTransform', 'selection-transforms'],
  ['tL', 'VimrcTaskLog', 'task-log'],
  ['tX', 'VimrcTaskStop', 'stop-task'],
  ['sr', 'VimrcReplace', 'replace-in-project'],
  ['sR', 'VimrcReplaceWord', 'replace-current-word'],
  ['sp', 'VimrcReplacePreview', 'return-to-replace-preview'],
  ['sP', 'JVidePeek', 'peek-project-text'],
  ['sH', 'JVidePeek!', 'resume-project-peek'],
  ['su', 'VimrcReplaceUndo', 'undo-project-replace'],
]
# Compile the registry loops once, including the per-action binding checks.
def InstallLocalKeys()
  for [key, cmd, _] in LOCAL_KEYS
    if empty(maparg(g:mapleader .. key, 'n'))
      execute 'nnoremap <silent> <leader>' .. key .. ' <Cmd>' .. cmd .. '<CR>'
    endif
  endfor
enddef

def InstallActionLabels(actions: list<list<string>>)
  for [key, cmd, label] in LOCAL_KEYS
    var rhs = '<Cmd>' .. cmd .. '<CR>'
    if maparg(g:mapleader .. key, 'n') ==# rhs
      g:simplewhichkey_map[key[0]][key[1]] = label
      add(labels, [key, rhs, label])
    endif
  endfor

  # 只描述本配置拥有的键位。与动作面板共用可用性检查，兼容插件延迟加载。
  for [keys, action, label] in actions
    var rhs = '<Cmd>VimrcAction ' .. action .. '<CR>'
    var existing = maparg(g:mapleader .. keys, 'n')
    if empty(existing)
      execute 'nnoremap <silent> <leader>' .. keys .. ' ' .. rhs
    endif
    if empty(existing) || existing ==# rhs
      g:simplewhichkey_map[keys[0]][keys[1]] = label
      add(labels, [keys, rhs, label])
    endif
  endfor
enddef

InstallLocalKeys()
if empty(maparg(g:mapleader .. 'fM', 'x'))
  xnoremap <silent> <leader>fM <Cmd>call g:VimrcCompareVisual(v:true)<CR>
endif
if empty(maparg(g:mapleader .. 'fV', 'x'))
  xnoremap <silent> <leader>fV <Cmd>call g:VimrcCompareVisual(v:false)<CR>
endif
if empty(maparg(g:mapleader .. 'sP', 'x'))
  xnoremap <silent> <leader>sP <Cmd>call g:JVidePeekVisual()<CR>
endif
if empty(maparg(g:mapleader .. 'sr', 'x'))
  xnoremap <silent> <leader>sr <Cmd>call g:VimrcReplaceVisual()<CR>
endif
if empty(maparg(']x', 'n'))
  nnoremap <silent> ]x <Cmd>call g:VimrcMergeJump(1, v:count1)<CR>
endif
if empty(maparg('[x', 'n'))
  nnoremap <silent> [x <Cmd>call g:VimrcMergeJump(-1, v:count1)<CR>
endif
if empty(maparg(g:mapleader .. 'l=', 'x'))
  xnoremap <silent> <leader>l= <Cmd>call g:VimrcFormatVisual()<CR>
endif
for [key, kind] in [['fH', 'disk'], ['gI', 'index'], ['gB', 'head']]
  if empty(maparg(g:mapleader .. key, 'x'))
    execute "xnoremap <silent> <leader>" .. key .. " <Cmd>call g:VimrcRestoreVisual('" .. kind .. "')<CR>"
  endif
endfor
nnoremap <silent> <leader>vL <Cmd>VimrcAction simple_statusline_toggle<CR>
nnoremap <silent> <leader>vS <Cmd>VimrcAction simple_statusline_health<CR>
# Uppercase P manages extra packages. JVide itself updates via <leader>vu.
# Management shortcuts share the same live action guards as the native picker.
# Leave existing personal mappings intact, including across configuration reloads.
for [key, action] in items({s: 'status', c: 'check', i: 'install', u: 'update',
    x: 'stop', d: 'diff', p: 'profile', h: 'health'})
  if empty(maparg(g:mapleader .. 'P' .. key, 'n'))
    execute 'nnoremap <silent> <leader>P' .. key
      .. ' <Cmd>VimrcAction simple_plugin_' .. action .. '<CR>'
  endif
endfor
nnoremap <silent> <leader>h <Cmd>nohlsearch<CR>
nnoremap <silent> <leader>fd <Cmd>VimrcRoot<CR>
nnoremap <silent> <leader>ro <Cmd>SimpleRemote<CR>
nnoremap <silent> <leader>rc <Cmd>SimpleRemoteConnect<CR>
nnoremap <silent> <leader>rd <Cmd>SimpleRemoteDisconnect<CR>
nnoremap <silent> <leader>rs <Cmd>SimpleRemoteStatus<CR>
nnoremap <silent> <leader>rf <Cmd>call g:VimrcPromptRemoteFind()<CR>
nnoremap <silent> <leader>rg <Cmd>SimpleRemoteGit status --short<CR>
nnoremap <silent> <leader>rt <Cmd>SimpleRemoteTree<CR>
nnoremap <silent> <leader>rx <Cmd>SimpleRemoteTerminal<CR>
nnoremap <silent> <leader>rh <Cmd>SimpleRemoteHealth<CR>

# 保留 Vim 原生 s / ( / )；快速跳转统一放到 leader 下。
xnoremap < <gv
xnoremap > >gv
# Native Visual P preserves the source register, including an explicitly
# selected register, and keeps replacement geometry at line ends and in blocks.
xnoremap p P
nnoremap Y y$
nnoremap n nzzzv
nnoremap N Nzzzv
nnoremap <C-d> <C-d>zz
nnoremap <C-u> <C-u>zz

# 窗口
nnoremap <silent> <C-h> <C-w>h
nnoremap <silent> <C-j> <C-w>j
nnoremap <silent> <C-k> <C-w>k
nnoremap <silent> <C-l> <C-w>l
nnoremap <silent> <leader>ww <C-w>w
nnoremap <silent> <leader>wd <Cmd>close<CR>
nnoremap <silent> <leader>ws <C-w>s
nnoremap <silent> <leader>wv <C-w>v
nnoremap <silent> <leader>wo <C-w>o
nnoremap <silent> <leader>w= <C-w>=
nnoremap <silent> <leader>wh <C-w>h
nnoremap <silent> <leader>wj <C-w>j
nnoremap <silent> <leader>wk <C-w>k
nnoremap <silent> <leader>wl <C-w>l
nnoremap <silent> <leader>wH <C-w>5<
nnoremap <silent> <leader>wJ <Cmd>resize +5<CR>
nnoremap <silent> <leader>wK <Cmd>resize -5<CR>
nnoremap <silent> <leader>wL <C-w>5>
nnoremap <silent> <C-Left> <C-w>5<
nnoremap <silent> <C-Down> <Cmd>resize +5<CR>
nnoremap <silent> <C-Up> <Cmd>resize -5<CR>
nnoremap <silent> <C-Right> <C-w>5>

# Buffer / quickfix
def SwitchBuffer(command: string)
  var editor = win_getid()
  var previous = bufnr()
  execute command
  # :bnext on the only file is a no-op, even if this window has old history.
  if win_getid() == editor && bufnr() != previous
    g:VimrcRestoreBufferView()
  endif
enddef

if !has('gui_running') && !g:VimrcNativeIde() && !empty(g:VimrcTerminalHost())
  nnoremap <silent> <leader>bn <ScriptCmd>SwitchBuffer('bnext')<CR>
  nnoremap <silent> <leader>bk <ScriptCmd>SwitchBuffer('bprevious')<CR>
  # In Vim9 :execute a space before # would start a comment.
  nnoremap <silent> <leader>bl <ScriptCmd>SwitchBuffer('legacy buffer #')<CR>
else
  nnoremap <silent> <leader>bn <Cmd>bnext<CR>
  nnoremap <silent> <leader>bk <Cmd>bprevious<CR>
  nnoremap <silent> <leader>bl <Cmd>buffer #<CR>
endif
nnoremap <silent> <leader>bd <Cmd>VimrcCloseBuffer<CR>
nnoremap <silent> <leader>bR <Cmd>VimrcReopenBuffer<CR>
if exists(':JVideArgs') == 2 && empty(maparg(g:mapleader .. 'ba', 'n'))
  nnoremap <silent> <leader>ba <Cmd>JVideArgs<CR>
endif
if exists(':VimrcClosedFiles') == 2 && empty(maparg(g:mapleader .. 'bh', 'n'))
  nnoremap <silent> <leader>bh <Cmd>VimrcClosedFiles<CR>
endif
nnoremap <silent> ]q <Cmd>cnext<CR>
nnoremap <silent> [q <Cmd>cprevious<CR>
nnoremap <silent> ]l <Cmd>lnext<CR>
nnoremap <silent> [l <Cmd>lprevious<CR>
nnoremap <silent> <leader>qq <Cmd>QFToggle<CR>
nnoremap <silent> <leader>ql <Cmd>LLToggle<CR>
nnoremap <silent> <leader>qn <Cmd>cnext<CR>
nnoremap <silent> <leader>qp <Cmd>cprevious<CR>

# Native project search remains available while plugins bootstrap or are off.
# With SimpleFinder installed, its familiar interactive mappings below win.
nnoremap <silent> <leader>sg <Cmd>call g:VimrcGrepPrompt()<CR>
nnoremap <silent> <leader>sw <Cmd>VimrcGrepWord<CR>
nnoremap <silent> <leader>fg <Cmd>call g:VimrcGrepPrompt()<CR>
nnoremap <silent> <leader>fw <Cmd>VimrcGrepWord<CR>
nnoremap <silent> <leader>sq <Cmd>call g:VimrcGrepPrompt()<CR>
nnoremap <silent> <leader>sx <Cmd>VimrcGrepStop<CR>
nnoremap <silent> <leader>vl <Cmd>VimrcLargeFile<CR>

# 仅 Normal 模式：按窗口编号跳转，0 表示第 10 个窗口。
for window_nr in range(1, 10)
  execute $'nnoremap <silent> <localleader>{window_nr % 10} <Cmd>{window_nr}wincmd w<CR>'
endfor

# 尾随空白
nnoremap <silent> <leader>cw <Cmd>StripWhitespace<CR>

# 终端模式
tnoremap <silent> <Esc><Esc> <C-\><C-n>

# ============================================================================
# 插件键位
# ============================================================================
# <leader>tx 把当前行/可视行发进当前 SimpleTerminal 会话（Julia/Python 的
# REPL 用法）。走导出的 simpleterminal#Send()，文本不经 Ex 命令行转义。
def SendLinesToTerminal(line1: number, line2: number)
  simpleterminal#Send(join(getline(line1, line2), "\n"))
enddef

# SimpleMarkdown 的渲染选项是 g: 变量，没有命令可以翻转。改完要重绘才看得见，
# 而重绘是 SimpleMarkdownRefresh 的事，所以两步绑在一起；没有预览窗口时它什么
# 也不做，因此不必先判断。
def ToggleMarkdown(option: string, label: string)
  var name = 'simplemarkdown_' .. option
  g:[name] = get(g:, name, 0) ? 0 : 1
  silent! SimpleMarkdownRefresh
  echo printf('[SimpleMarkdown] %s%s', label, g:[name] ? '：开' : '：关')
enddef

if get(C, 'plugins_ready', false)
  # 文件 / 搜索
  nnoremap <silent> <leader>ff <Cmd>SimpleFinderFiles<CR>
  nnoremap <silent> <leader>fr <Cmd>SimpleFinderRecent<CR>
  nnoremap <silent> <leader>fo <Cmd>SimpleFinderRecent<CR>
  nnoremap <silent> <leader>fh <Cmd>SimpleFinderRecent<CR>
  nnoremap <silent> <leader>fb <Cmd>SimpleFinderBuffers<CR>
  nnoremap <silent> <leader>bb <Cmd>SimpleFinderBuffers<CR>
  nnoremap <silent> <leader>fg <Cmd>SimpleFinderIGrep<CR>
  nnoremap <silent> <leader>fw <Cmd>SimpleFinderGrepWord<CR>
  xnoremap <silent> <leader>fg <Cmd>SimpleFinderGrepVisual<CR>
  xnoremap <silent> <leader>fw <Cmd>SimpleFinderGrepVisual<CR>
  nnoremap <silent> <leader>st <Cmd>SimpleFinderIGrep<CR>
  nnoremap <silent> <leader>sg <Cmd>SimpleFinderGrep<CR>
  nnoremap <silent> <leader>sw <Cmd>SimpleFinderGrepWord<CR>
  xnoremap <silent> <leader>sg <Cmd>SimpleFinderGrepVisual<CR>
  xnoremap <silent> <leader>sw <Cmd>SimpleFinderGrepVisual<CR>
  nnoremap <silent> <leader><Space> <Cmd>SimpleFinderFiles<CR>

  nmap <silent> <leader>e <Plug>(simpleremote-tree-toggle)
  nmap <silent> <leader>ft <Plug>(simpleremote-tree-toggle)
  nnoremap <silent> <leader>fT <Cmd>SimpleRemoteTreeReveal<CR>
  nmap <silent> <F3> <Plug>(simpleremote-tree-toggle)

  # Buffer tabline：数字表示可见 buffer 索引，不是 Vim tabpage。
  nmap <silent> <leader>bp <Plug>(simpleline-buffer-pick)
  for buffer_nr in range(0, 9)
    execute $'nmap <silent> <leader>{buffer_nr} <Plug>(simpleline-buffer-jump-{buffer_nr})'
  endfor

  # LSP；显式映射规避 SimpleCC 旧版默认 RHS 尾随空格。
  nmap <silent> <leader>rn <Plug>(simplecc-rename)
  nmap <silent> <leader>ca <Plug>(simplecc-code-action)
  nmap <silent> <leader>fm <Plug>(simplecc-format)
  nmap <silent> <leader>cf <Plug>(simplecc-format)
  nmap <silent> <leader>lo <Plug>(simplecc-outline)
  nmap <silent> <leader>ih <Plug>(simplecc-inlay-hints)

  nnoremap <silent> <leader>ld <Cmd>SimpleCCDefinition<CR>
  nnoremap <silent> <leader>lr <Cmd>SimpleCCReferences<CR>
  nnoremap <silent> <leader>ln <Cmd>SimpleCCRename<CR>
  nnoremap <silent> <leader>la <Cmd>SimpleCCAction<CR>
  nnoremap <silent> <leader>lf <Cmd>SimpleCCFormat<CR>
  nnoremap <silent> <leader>lh <Cmd>SimpleCCHover<CR>
  nnoremap <silent> <leader>ls <Cmd>SimpleCCSignatureHelp<CR>
  nnoremap <silent> <leader>le <Cmd>SimpleCCDiagnostics<CR>
  nnoremap <silent> <leader>li <Cmd>SimpleCC<CR>
  nnoremap <silent> <leader>lR <Cmd>SimpleCCRestart<CR>
  nnoremap <silent> <leader>ll <Cmd>SimpleCCLog<CR>
  nnoremap <silent> <leader>lc <Cmd>SimpleCCConfig<CR>
  nnoremap <silent> <leader>lC <Cmd>SimpleCCReloadConfig<CR>
  nnoremap <silent> <leader>lI <Cmd>SimpleCCInstall<CR>
  nnoremap <silent> <leader>lS <Cmd>SimpleCCServers<CR>
  nnoremap <silent> <leader>lw <Cmd>SimpleCCWorkspaceSymbolLive<CR>
  nnoremap <silent> <leader>lt <Cmd>SimpleCCTypeDef<CR>
  nnoremap <silent> <leader>lm <Cmd>SimpleCCImplementation<CR>
  nnoremap <silent> <leader>lp <Cmd>SimpleCCInlayHints<CR>
  nnoremap <silent> <leader>lH <Cmd>SimpleCCHighlight<CR>
  nnoremap <silent> <leader>lT <Cmd>SimpleCCSemanticTokens<CR>
  nnoremap <silent> <leader>lL <Cmd>SimpleCCCodeLens<CR>
  nnoremap <silent> <leader>lF <Cmd>SimpleCCFold<CR>

  # Git
  nnoremap <silent> ]g <Cmd>SimpleGitHunkNext<CR>
  nnoremap <silent> [g <Cmd>SimpleGitHunkPrev<CR>
  nnoremap <silent> <leader>gj <Cmd>SimpleGitHunkNext<CR>
  nnoremap <silent> <leader>gk <Cmd>SimpleGitHunkPrev<CR>
  nnoremap <silent> <leader>gp <Cmd>SimpleGitHunkPreview<CR>
  nnoremap <silent> <leader>ga <Cmd>SimpleGitHunkStage<CR>
  nnoremap <silent> <leader>gu <Cmd>SimpleGitHunkUndo<CR>
  nnoremap <silent> <leader>gb <Cmd>SimpleGitBlame<CR>
  nnoremap <silent> <leader>gm <Cmd>SimpleGitBlameLine<CR>
  nnoremap <silent> <leader>gh <Cmd>SimpleGitHistory<CR>
  nnoremap <silent> <leader>gd <Cmd>SimpleGitDiff<CR>
  nnoremap <silent> <leader>gs <Cmd>SimpleGitStatus<CR>
  nnoremap <silent> <leader>gt <Cmd>SimpleGitToggleLineBlame<CR>
  nnoremap <silent> <leader>gH <Cmd>SimpleGitHealth<CR>

  # 注释：<leader>cc/cl 切换行/选区，gc 提供 operator 形式（gcap、gcip、
  # gcc 等），覆盖 tcomment 时代的两类用法。
  nmap <silent> <leader>cc <Plug>(simplecomment-toggle-line)
  xmap <silent> <leader>cc <Plug>(simplecomment-toggle)
  nmap <silent> <leader>cl <Plug>(simplecomment-toggle-line)
  xmap <silent> <leader>cl <Plug>(simplecomment-toggle)
  nmap <silent> gc <Plug>(simplecomment-operator)
  nmap <silent> gcc <Plug>(simplecomment-toggle-line)
  xmap <silent> gc <Plug>(simplecomment-toggle)

  # SimpleMotion：不覆盖原生 s。
  nmap <leader>jj <Plug>(simplemotion-overwin-f2)
  nmap <localleader>j <Plug>(simplemotion-down)
  nmap <localleader>k <Plug>(simplemotion-up)

  # 多选批量编辑；具体替换/插入文本可用 :SimpleMultiReplace/Insert/Append。
  nmap <silent> <C-n> <Plug>(simplemulti-next)
  nmap <silent> <leader>xa <Plug>(simplemulti-all)
  nmap <silent> <leader>xj <Plug>(simplemulti-below)
  nmap <silent> <leader>xk <Plug>(simplemulti-above)
  nmap <silent> <leader>xc <Plug>(simplemulti-clear)
  nnoremap <silent> <leader>xd <Cmd>SimpleMultiDelete<CR>
  nnoremap <silent> <leader>xr <Cmd>SimpleMultiRemove<CR>

  # Tree-sitter
  nmap <silent> <leader>th <Plug>(simpletreesitter-toggle)
  nmap <silent> <leader>to <Plug>(simpletreesitter-outline-toggle)
  nnoremap <silent> <leader>ta <Cmd>TsHlDumpAST<CR>
  nnoremap <silent> <leader>ts <Cmd>TsHlStatus<CR>

  # Minimap
  nmap <silent> <leader>mm <Plug>(simpleminimap-toggle)
  nmap <silent> <leader>mf <Plug>(simpleminimap-focus)
  nnoremap <silent> <leader>ms <Cmd>SimpleMinimapStyle<CR>
  nnoremap <silent> <leader>mh <Cmd>SimpleMinimapHealth<CR>

  # 已有本地 Web/TSX 项目：仅显式启动 dev server，不自动安装依赖或打开浏览器。
  # pv 子组不占用 Markdown 原有快捷键，也不覆盖用户已定义的映射。
  for [key, cmd] in items({s: 'Start', o: 'Open', i: 'Status', l: 'Logs', x: 'Stop'})
    if empty(maparg(g:mapleader .. 'pv' .. key, 'n'))
      execute 'nnoremap <silent> <leader>pv' .. key
        .. ' <Cmd>SimplePreview' .. cmd .. '<CR>'
    endif
  endfor

  # Markdown 预览（终端内）
  nmap <silent> <leader>pp <Plug>(simplemarkdown-toggle)
  nmap <silent> <leader>pf <Plug>(simplemarkdown-focus)
  nmap <silent> <leader>po <Plug>(simplemarkdown-toc)
  nnoremap <silent> <leader>pr <Cmd>SimpleMarkdownRefresh<CR>
  nnoremap <silent> <leader>ps <Cmd>SimpleMarkdownStyle<CR>
  nnoremap <silent> <leader>ph <Cmd>SimpleMarkdownHealth<CR>

  # Markdown 预览（浏览器）。两个预览是并存的：终端里的那个随打字更新、光标
  # 同步，浏览器里的那个才有图片和排版好的公式；新版 SimpleMarkdown 自己渲染并
  # 起 HTTP 服务，页面跟随 buffer 内容，不再依赖外部 omd 二进制。
  nmap <silent> <leader>pb <Plug>(simplemarkdown-external)
  nnoremap <silent> <leader>pB <Cmd>SimpleMarkdownExternalStatic<CR>
  nnoremap <silent> <leader>pq <Cmd>SimpleMarkdownExternalClose!<CR>

  # 这几个渲染开关只有 g: 变量，没有对应命令：就地翻转再重绘。默认关着的两个
  # 都会占掉正文的列宽，所以是按需打开而不是常驻。
  nnoremap <silent> <leader>pn <ScriptCmd>ToggleMarkdown('code_numbers', '代码行号')<CR>
  nnoremap <silent> <leader>pz <ScriptCmd>ToggleMarkdown('table_zebra', '表格斑马纹')<CR>
  nnoremap <silent> <leader>pu <ScriptCmd>ToggleMarkdown('show_urls', '链接目标')<CR>

  # Clipboard
  nmap <silent> <leader>y <Plug>(SimpleCopyYank)
  xmap <silent> <leader>y <Plug>(SimpleCopyVisual)
  nnoremap <silent> <leader>cs <Cmd>SimpleCopyStatus<CR>

  # SimpleTerminal：保留 F7/F8，并自动跟随 SimpleRemote 当前 workspace。
  nnoremap <silent> <leader>tt <Cmd>SimpleTerminalToggle<CR>
  nnoremap <silent> <leader>tn <Cmd>SimpleTerminalNew<CR>
  nnoremap <silent> <leader>tp <Cmd>SimpleTerminalPrev<CR>
  nnoremap <silent> <leader>tN <Cmd>SimpleTerminalNext<CR>
  nnoremap <silent> <leader>tk <Cmd>SimpleTerminalKill<CR>
  nnoremap <silent> <leader>tl <Cmd>SimpleTerminalList<CR>
  nnoremap <silent> <leader>tx <ScriptCmd>call SendLinesToTerminal(line('.'), line('.'))<CR>
  xnoremap <silent> <leader>tx <ScriptCmd>call SendLinesToTerminal(min([line('v'), line('.')]), max([line('v'), line('.')]))<CR>
  nnoremap <silent> <S-F7> <Cmd>SimpleTerminalPrev<CR>
  tnoremap <silent> <S-F7> <C-\><C-n><Cmd>SimpleTerminalPrev<CR>
  nnoremap <silent> <F7> <Cmd>SimpleTerminalNext<CR>
  tnoremap <silent> <F7> <C-\><C-n><Cmd>SimpleTerminalNext<CR>
  nnoremap <silent> <F8> <Cmd>SimpleTerminalToggle<CR>
  tnoremap <silent> <F8> <C-\><C-n><Cmd>SimpleTerminalToggle<CR>
  nnoremap <silent> <S-F8> <Cmd>SimpleTerminalNew<CR>
  tnoremap <silent> <S-F8> <C-\><C-n><Cmd>SimpleTerminalNew<CR>

  # 键位描述只写 Normal 模式这一份：Visual 模式的映射 SimpleWhichKey 自己从
  # maplist() 里读，Vim 原生的 g/z/<C-w>/[/] 由插件内置表覆盖，这里都不重复。
  g:simplewhichkey_map = {
    e: 'file-tree',
    h: 'clear-search-highlight',
    y: 'copy-to-clipboard',
    d: {name: '+debug'},
    i: {
      name: '+inlay',
      h: 'inlay-hints',
    },
    r: {
      name: '+remote/refactor',
      c: 'remote-connect',
      d: 'remote-disconnect',
      f: 'remote-files',
      g: 'remote-git-status',
      h: 'remote-health',
      n: 'rename',
      o: 'remote-panel',
      s: 'remote-status',
      t: 'remote-tree',
      x: 'remote-terminal',
    },
    b: {
      name: '+buffer',
      b: 'find-buffers',
      d: 'delete-buffer',
      R: 'reopen-closed-file',
      k: 'previous-buffer',
      l: 'alternate-buffer',
      n: 'next-buffer',
      p: 'pick-buffer',
    },
    c: {
      name: '+code',
      a: 'code-action',
      c: 'comment',
      f: 'format',
      l: 'comment-compat',
      s: 'clipboard-status',
      w: 'strip-whitespace',
    },
    f: {
      name: '+file',
      b: 'find-buffers',
      d: 'cd-project-root',
      f: 'find-files',
      g: 'live-grep',
      h: 'recent-files-compat',
      m: 'format',
      o: 'recent-files-compat',
      r: 'recent-files',
      s: 'save',
      S: 'save-all',
      t: 'file-tree',
      T: 'reveal-in-tree',
      w: 'grep-word',
    },
    g: {
      name: '+git',
      a: 'stage-hunk',
      b: 'blame-sidebar',
      d: 'diff-head',
      h: 'file-history',
      H: 'health',
      j: 'next-hunk',
      k: 'previous-hunk',
      m: 'line-blame',
      p: 'preview-hunk',
      s: 'status',
      t: 'toggle-line-blame',
      u: 'undo-hunk',
    },
    j: {
      name: '+jump',
      j: 'simple-motion',
    },
    l: {
      name: '+lsp',
      a: 'code-action',
      c: 'open-config',
      C: 'reload-config',
      d: 'definition',
      e: 'diagnostics',
      f: 'format',
      h: 'hover',
      H: 'highlight-symbol',
      i: 'status',
      I: 'install-server',
      l: 'show-log',
      m: 'implementation',
      n: 'rename',
      o: 'outline',
      p: 'inlay-hints',
      P: 'pin-documentation',
      r: 'references',
      R: 'restart',
      s: 'signature-help',
      S: 'list-servers',
      t: 'type-definition',
      T: 'semantic-tokens',
      w: 'workspace-symbol',
      L: 'code-lens',
      F: 'folding-range',
    },
    m: {
      name: '+minimap',
      f: 'focus',
      h: 'health',
      m: 'toggle',
      s: 'style',
    },
    p: {
      name: '+preview',
      b: 'browser-preview',
      B: 'browser-render-once',
      f: 'focus',
      h: 'health',
      n: 'toggle-code-numbers',
      o: 'contents',
      p: 'toggle',
      q: 'browser-close-all',
      r: 'refresh',
      s: 'style',
      u: 'toggle-link-targets',
      z: 'toggle-table-zebra',
      v: {
        name: '+web-preview',
        s: 'start-dev-server',
        o: 'open-browser',
        i: 'status',
        l: 'preview-logs',
        x: 'stop-dev-server',
      },
    },
    P: {
      name: '+plugins',
      s: 'status',
      c: 'check-updates',
      i: 'install-missing',
      u: 'update',
      x: 'stop-operation',
      d: 'review-update-changes',
      p: 'startup-profile',
      h: 'manager-health',
    },
    q: {
      name: '+quickfix',
      l: 'toggle-location-list',
      n: 'next-quickfix',
      p: 'previous-quickfix',
      q: 'toggle-quickfix',
    },
    s: {
      name: '+search',
      g: 'grep',
      q: 'async-quickfix-grep',
      t: 'live-grep',
      w: 'grep-word',
      x: 'stop-quickfix-grep',
    },
    T: {name: '+tests'},
    t: {
      name: '+tools',
      a: 'treesitter-ast',
      h: 'treesitter-toggle',
      k: 'kill-terminal',
      l: 'list-terminals',
      n: 'new-terminal',
      N: 'next-terminal',
      o: 'treesitter-outline',
      p: 'previous-terminal',
      s: 'treesitter-status',
      t: 'toggle-terminal',
      x: 'send-to-terminal',
    },
    x: {
      name: '+multi-edit',
      a: 'select-all',
      c: 'clear-selections',
      d: 'delete-selections',
      j: 'add-below',
      k: 'add-above',
      r: 'remove-current',
    },
    v: {
      name: '+vimrc',
      a: 'workbench-action',
      c: 'check-update',
      e: 'edit-vimrc',
      h: 'health',
      H: 'health-report',
      l: 'large-file-status',
      L: 'toggle-simpleline',
      p: 'load-profile',
      r: 'reload-vimrc',
      s: 'stop-update',
      S: 'simpleline-health',
      u: 'update-vimrc',
      w: 'workbench-context',
    },
    w: {
      name: '+window',
      d: 'close',
      h: 'left',
      j: 'down',
      k: 'up',
      l: 'right',
      H: 'resize-left',
      J: 'resize-down',
      K: 'resize-up',
      L: 'resize-right',
      o: 'only',
      s: 'split-below',
      v: 'split-right',
      w: 'other-window',
      '=': 'balance',
    },
  }
  if maparg(g:mapleader .. 'ba', 'n') ==# '<Cmd>JVideArgs<CR>'
    g:simplewhichkey_map.b.a = 'arguments'
    add(labels, ['ba', '<Cmd>JVideArgs<CR>', 'arguments'])
  endif
  if maparg(g:mapleader .. 'bh', 'n') ==# '<Cmd>VimrcClosedFiles<CR>'
    g:simplewhichkey_map.b.h = 'closed-files'
    add(labels, ['bh', '<Cmd>VimrcClosedFiles<CR>', 'closed-files'])
  endif
  g:simplewhichkey_map[' '] = 'find-files'
  if maparg(g:mapleader .. 'vA', 'n') ==# '<Cmd>VimrcActions<CR>'
    g:simplewhichkey_map.v.A = 'search-actions'
  endif
  InstallActionLabels([
    ['fA', 'simple_finder_related', 'related-files'],
    ['fW', 'simple_finder_windows', 'find-windows'],
    ['gV', 'simple_git_pick_diff', 'compare-branch-or-tag'],
    ['x+', 'simple_multi_increment', 'increment-selections'],
    ['x-', 'simple_multi_decrement', 'decrement-selections'],
    ['cF', 'simple_edit_sort_field', 'sort-by-field'],
    ['cG', 'simple_edit_sort_field_desc', 'sort-by-field-descending'],
    ['gK', 'simple_git_pick_log', 'find-commits'],
    ['gJ', 'simple_git_pick_file_log', 'find-file-commits'],
    ['qg', 'simple_tree_filter_git', 'tree-git-changes'],
    ['qG', 'simple_tree_filter_staged', 'tree-staged-files'],
    ['l]', 'simple_next_project_diagnostic', 'next-project-diagnostic'],
    ['l[', 'simple_prev_project_diagnostic', 'previous-project-diagnostic'],
    ['xN', 'simple_multi_number', 'number-selections'],
    ['cE', 'simple_edit_align', 'align-lines'],
    ['fC', 'simple_finder_changes', 'edit-history'],
    ['tC', 'simple_treesitter_scope', 'enclosing-scope'],
    ['cA', 'simple_edit_sort', 'sort-lines'],
    ['cD', 'simple_edit_sort_desc', 'sort-lines-descending'],
    ['cZ', 'simple_edit_unique', 'unique-lines'],
    ['vP', 'simple_key_prefixes', 'mapping-prefixes'],
    ['pA', 'simple_markdown_project_tasks', 'project-tasks'],
    ['jb', 'simple_motion_bookmark', 'toggle-bookmark'],
    ['jn', 'simple_motion_bookmark_next', 'next-bookmark'],
    ['jp', 'simple_motion_bookmark_prev', 'previous-bookmark'],
    ['jB', 'simple_motion_bookmarks', 'list-bookmarks'],
    ['jL', 'simple_motion_bookmark_locations', 'bookmark-locations'],
    ['sb', 'simple_finder_buffers_grep', 'search-loaded-buffers'],
    ['fP', 'simple_start_projects', 'recent-projects'],
    ['fE', 'simple_start_sessions', 'browse-sessions'],
    ['fB', 'simple_tree_bookmarks', 'find-tree-bookmarks'],
    ['gF', 'simple_git_pick_status', 'find-changed-files'],
    ['gP', 'simple_git_pick_hunk', 'find-git-hunks'],
    ['c+', 'simple_comment_add', 'comment-add'],
    ['c-', 'simple_comment_remove', 'comment-remove'],
    ['cI', 'simple_edit_character', 'edit-character'],
    ['sM', 'simple_tree_grep_marked', 'tree-grep-marked'],
    ['qS', 'simple_pick_diagnostics', 'pick-diagnostics'],
    ['pJ', 'simple_markdown_next_section', 'markdown-next-section'],
    ['pK', 'simple_markdown_prev_section', 'markdown-prev-section'],
    ['pS', 'simple_markdown_select_section', 'markdown-select-section'],
    ['pY', 'simple_markdown_copy_section', 'markdown-copy-section'],
    ['pH', 'simple_markdown_section_path', 'markdown-section-path'],
    ['PF', 'simple_plugin_failures', 'plugin-failures'],
    ['vK', 'simple_key_overrides', 'key-overrides'],
    ['qy', 'simple_copy_quickfix', 'copy-quickfix'],
    ['qY', 'simple_copy_loclist', 'copy-loclist'],
    ['qM', 'simple_tree_mark_quickfix', 'tree-mark-quickfix'],
    ['xg', 'simple_multi_from_quickfix', 'select-quickfix-matches'],
    ['xG', 'simple_multi_from_locations', 'select-location-matches'],
    ['sG', 'simple_git_grep_changed', 'search-changed-files'],
    ['xq', 'simple_multi_loclist', 'multi-loclist'],
    ['xQ', 'simple_multi_restore', 'multi-restore'],
    ['jq', 'simple_motion_quickfix', 'motion-quickfix'],
    ['jl', 'simple_motion_locations', 'motion-locations'],
    ['qP', 'simple_project_diagnostics', 'project-diagnostics'],
    ['gQ', 'simple_git_project_hunks', 'project-git-hunks'],
    ['qv', 'simple_tree_filter_quickfix', 'show-quickfix-in-tree'],
    ['qV', 'simple_tree_filter_locations', 'show-locations-in-tree'],
    ['qC', 'simple_tree_clear_filter', 'clear-tree-filter'],
    ['tP', 'simple_terminal_project', 'last-project-terminal'],
    ['tW', 'simple_terminal_project_pick', 'pick-project-terminal'],
    ['gL', 'simple_git_hunk_list', 'git-hunk-list'],
    ['pL', 'simple_markdown_task_list', 'markdown-task-list'],
    ['mn', 'simple_minimap_next_marker', 'minimap-next-marker'],
    ['mp', 'simple_minimap_prev_marker', 'minimap-prev-marker'],
    ['PR', 'simple_plugin_retry', 'plugin-retry'],
    ['qD', 'simple_motion_loclist', 'visible-diagnostics-to-locations'],
    ['xL', 'simple_multi_lines', 'expand-to-lines'],
    ['xu', 'simple_multi_unique', 'unique-selections'],
    ['cV', 'simple_copy_paste_after', 'paste-after-cursor'],
    ['pj', 'simple_markdown_next_task', 'next-open-task'],
    ['pk', 'simple_markdown_prev_task', 'previous-open-task'],
    ['jd', 'simple_motion_diagnostics', 'jump-to-diagnostic'],
    ['js', 'simple_motion_selections', 'jump-to-selection'],
    ['tf', 'simple_terminal_pick', 'find-terminal'],
    ['tq', 'simple_terminal_quickfix', 'terminal-to-quickfix'],
    ['tS', 'simple_treesitter_pick', 'find-syntax-symbol'],
    ['t[', 'simple_treesitter_start', 'scope-start'],
    ['t]', 'simple_treesitter_end', 'scope-end'],
    ['qm', 'simple_tree_marked', 'marked-files-to-quickfix'],
    ['mq', 'simple_minimap_quickfix', 'toggle-quickfix-overlay'],
    ['pt', 'simple_markdown_toggle_task', 'toggle-task'],
    ['pT', 'simple_markdown_tasks', 'find-open-tasks'],
    ['cu', 'simple_edit_unicode', 'insert-unicode'],
    ['cv', 'simple_copy_paste', 'paste-clipboard'],
    ['ce', 'simple_editorconfig_explain', 'explain-editorconfig'],
    ['cS', 'simple_pairs_surround', 'surround'],
    ['cR', 'simple_pairs_change', 'change-pair'],
    ['cU', 'simple_pairs_unwrap', 'unwrap-pair'],
    ['xs', 'simple_multi_search', 'select-search-matches'],
    ['xf', 'simple_multi_filter', 'filter-selections'],
    ['xy', 'simple_multi_copy', 'copy-selections'],
    ['xC', 'simple_multi_comment', 'comment-selections'],
    ['xn', 'simple_multi_next_focus', 'next-selection'],
    ['xp', 'simple_multi_prev_focus', 'previous-selection'],
    ['xl', 'simple_multi_linked', 'linked-editing'],
    ['xR', 'simple_multi_references', 'select-references'],
    ['xW', 'simple_multi_writes', 'select-write-references'],
    ['rb', 'simple_remote_buffers', 'remote-buffers'],
    ['rr', 'simple_remote_reload', 'remote-reload'],
    ['rX', 'simple_remote_cancel_reload', 'cancel-remote-reload'],
    ['PI', 'simple_plugin_inspect', 'inspect-dependencies'],
    ['Pb', 'simple_plugin_browse', 'browse-plugin-sources'],
    ['vk', 'simple_key_search', 'search-mappings'],
    ['fR', 'simple_finder_resume', 'resume-search'],
    ['fl', 'simple_finder_lines', 'find-buffer-lines'],
    ['fq', 'simple_finder_quickfix', 'filter-quickfix'],
    ['fL', 'simple_finder_loclist', 'filter-location-list'],
    ['cy', 'simple_copy_snippet', 'copy-code-snippet'],
    ['xU', 'simple_multi_undo', 'undo-selection'],
    ['xK', 'simple_multi_move_up', 'move-selected-lines-up'],
    ['xJ', 'simple_multi_move_down', 'move-selected-lines-down'],
    ['xH', 'simple_multi_duplicate_up', 'duplicate-selected-lines-above'],
    ['xD', 'simple_multi_duplicate_down', 'duplicate-selected-lines-below'],
    ['cp', 'simple_copy_path', 'copy-file-path'],
    ['cP', 'simple_copy_location', 'copy-file-location'],
    ['lD', 'simple_problems', 'workspace-problems'],
    ['lE', 'simple_problems_errors', 'workspace-errors'],
  ])

  # Plugin entries may load after the vimrc. Keep Visual selections intact
  # until the provider consumes them and leave personal mappings alone.
  for [key, target] in items({cE: 'simpleedit-align', cA: 'simpleedit-sort', cD: 'simpleedit-sort-desc',
      cF: 'simpleedit-sort-field', cG: 'simpleedit-sort-field-desc',
      cZ: 'simpleedit-unique', vA: 'simplewhichkey-search', pt: 'simplemarkdown-toggle-task',
      'c+': 'simplecomment-add', 'c-': 'simplecomment-remove',
      cW: 'simplepairs-surround-lines', cy: 'SimpleCopySnippet',
      xa: 'simplemulti-all', xs: 'simplemulti-search', cS: 'simplepairs-surround'})
    if empty(maparg(g:mapleader .. key, 'x'))
      execute 'xmap <silent> <leader>' .. key .. ' <Plug>(' .. target .. ')'
    endif
  endfor
  if empty(maparg(g:mapleader .. 'cW', 'n'))
    nmap <silent> <leader>cW <Plug>(simplepairs-surround-lines)
  endif
  if maparg(g:mapleader .. 'cW', 'n') ==# '<Plug>(simplepairs-surround-lines)'
    g:simplewhichkey_map.c.W = 'surround-each-line'
  endif
  if empty(maparg('gc', 'o'))
    omap <silent> gc <Plug>(simplecomment-block)
  endif

  # 前缀键由插件自己接管（<leader>、<localleader>，以及 g/z/Z/<C-w>/[/]/"/'/`），
  # 这里只补描述。localleader 下的数字跳窗从 rhs 就能看懂，不必再写一遍。
  try
    simplewhichkey#Register('<leader>', 'g:simplewhichkey_map', 'n')
    simplewhichkey#Describe({
      '<localleader>j': 'simple-motion-down',
      '<localleader>k': 'simple-motion-up',
      gc: 'comment-motion',
      gcc: 'comment-line',
    })
  catch /^Vim\%((\a\+)\)\=:E117/
    g:VimrcWarn('SimpleWhichKey 注册失败')
  endtry
endif
