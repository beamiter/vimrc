vim9script

var C = g:vimrc_context

# ============================================================================
# Vim9 辅助函数
# ============================================================================
# 只有测试和键位依赖的入口保留为全局函数；其余为脚本局部，重新 source 时
# 由 Vim9 自动重定义。

# SimpleCC buffer 键位：同一张表负责按 filetype 安装，以及在 filetype 切换
# 后清理残留的 buffer-local 映射。
const SIMPLECC_NMAPS = [
  ['gd', '<Plug>(simplecc-definition)'],
  ['gr', '<Plug>(simplecc-references)'],
  ['K', '<Plug>(simplecc-hover)'],
  ['gi', '<Plug>(simplecc-implementation)'],
  ['gy', '<Plug>(simplecc-type-definition)'],
  ['[d', '<Plug>(simplecc-prev-diagnostic)'],
  [']d', '<Plug>(simplecc-next-diagnostic)'],
]
const SEMANTIC_NMAPS = [
  ['<F12>', '<Plug>(simplecc-definition)', 'SimpleCCDefinition'],
  ['<S-F12>', '<Plug>(simplecc-references)', 'SimpleCCReferences'],
  ['<leader>lq', '<Cmd>SimpleCCPopupClose<CR>', 'SimpleCCPopupClose'],
  ['<leader>lP', '<Cmd>SimpleCCDocPin<CR>', 'SimpleCCDocPin'],
]
const SEMANTIC_POPUP_NMAPS = [
  ['<C-f>', 'simplecc#PopupScrollKey(1, "\<C-f>")', 'SimpleCCPopupScroll'],
  ['<C-b>', 'simplecc#PopupScrollKey(-1, "\<C-b>")', 'SimpleCCPopupScroll'],
]
const SEMANTIC_EDIT_NMAPS = [
  ['<F2>', '<Plug>(simplecc-rename)', 'SimpleCCRename'],
]
const SEMANTIC_IMAPS = [
  ['<C-g>s', '<Cmd>SimpleCCSignatureHelp<CR>', 'SimpleCCSignatureHelp'],
]
const SEMANTIC_POPUP_IMAPS = [
  ['<C-g>p', 'simplecc#PopupVisible() ? "\<Cmd>SimpleCCDocPin\<CR>" : "\<C-g>p"', 'SimpleCCDocPin'],
  ['<C-g>f', 'simplecc#PopupScrollKey(1, "\<C-g>f")', 'SimpleCCPopupScroll'],
  ['<C-g>b', 'simplecc#PopupScrollKey(-1, "\<C-g>b")', 'SimpleCCPopupScroll'],
  ['<C-g>q', 'exists("*simplecc#PopupCloseKey") ? simplecc#PopupCloseKey("\<C-g>q") : "\<C-g>q"', 'SimpleCCPopupClose'],
]
const SEMANTIC_XMAPS = [
  ['<leader>ca', '<Plug>(simplecc-code-action)', 'SimpleCCAction'],
  ['<leader>la', '<Plug>(simplecc-code-action)', 'SimpleCCAction'],
  ['<leader>cf', '<Plug>(simplecc-format)', 'SimpleCCFormat'],
  ['<leader>fm', '<Plug>(simplecc-format)', 'SimpleCCFormat'],
  ['<leader>lf', '<Plug>(simplecc-format)', 'SimpleCCFormat'],
]
const SIMPLECC_IMAPS = [
  ['<Tab>', '<Plug>(simplecc-select-tab)'],
  ['<S-Tab>', '<Plug>(simplecc-select-shift-tab)'],
  ['<Down>', '<Plug>(simplecc-select-down)'],
  ['<Up>', '<Plug>(simplecc-select-up)'],
]

# 配置了语言服务器的 filetype 才接管 gd/gr/gi/K 等原生动作。
const LSP_FILETYPES = [
  'rust',
  'c',
  'cpp',
  'objc',
  'objcpp',
  'python',
  'go',
  'gomod',
  'gowork',
  'typescript',
  'javascript',
  'typescriptreact',
  'javascriptreact',
  'lua',
  'julia',
]

# [filetypes, setlocal 参数]；未命中的 filetype 使用基线缩进。
const INDENT_RULES = [
  [['go', 'gomod', 'gowork'],
    ['noexpandtab', 'shiftwidth=4', 'softtabstop=0', 'tabstop=4']],
  [['c', 'cpp', 'javascript', 'javascriptreact', 'typescript',
    'typescriptreact', 'json', 'jsonc', 'yaml', 'lua', 'sh', 'bash',
    'zsh', 'haskell', 'vim'],
    ['shiftwidth=2', 'softtabstop=2', 'tabstop=2']],
  [['make'],
    ['noexpandtab', 'shiftwidth=8', 'softtabstop=0', 'tabstop=8']],
]

const PROSE_FILETYPES = ['markdown', 'org', 'text', 'gitcommit']

const SIDEBAR_FILETYPES = [
  'help',
  'man',
  'qf',
  'startify',
  'simpletree',
  'simpleminimap',
  'simpleplug',
  'terminal',
]

if !exists('g:vimrc_whitespace_highlight')
  g:vimrc_whitespace_highlight = 1
endif
if !exists('g:vimrc_preserve_markdown_breaks')
  g:vimrc_preserve_markdown_breaks = 1
endif

# Markdown permits a hard line break after two or more literal spaces. Only
# whitespace-only lines, a single trailing space, or a trailing tab are noise.
const WHITESPACE_PATTERN = '\m[ \t]\+$'
const MARKDOWN_WHITESPACE_PATTERN =
      '\m^[ \t]\+$\|\S\@<=\([ \t]*\t \?\| \)$'

def EditingBuffer(): bool
  # Remote files use acwrite; prompt, terminal and plugin buffers own their
  # formatting and window options and must never receive the editing baseline.
  return (&buftype ==# '' || &buftype ==# 'acwrite')
        && index(SIDEBAR_FILETYPES, &filetype) < 0
enddef

# Restore only an option we temporarily narrowed. 'cursorline' itself
# belongs to the user and to the large-file controller.
def RestoreCursorLine()
  if exists('w:vimrc_cursorlineopt')
    if &l:cursorlineopt ==# 'number'
      &l:cursorlineopt = w:vimrc_cursorlineopt
    endif
    unlet w:vimrc_cursorlineopt
  endif
enddef

def FocusEditor()
  RestoreCursorLine()
  if !EditingBuffer() || &diff || !get(g:, 'vimrc_focus_cursorline', true)
      || (!g:VimrcNativeIde() && empty(g:VimrcTerminalHost()))
    return
  endif
  # Wait for WinEnter: changing the old window in WinLeave would make new
  # splits inherit the suppressed highlight. Leave plugin windows alone.
  var old = winnr('#')
  if old <= 0 || old == winnr() || getwinvar(old, '&diff')
      || !getwinvar(old, '&cursorline') || getwinvar(old, '&buftype') !=# ''
      || index(SIDEBAR_FILETYPES, getwinvar(old, '&filetype')) >= 0
    return
  endif
  var opt = getwinvar(old, '&cursorlineopt')
  if opt !=# 'number'
    setwinvar(old, 'vimrc_cursorlineopt', opt)
    setwinvar(old, '&cursorlineopt', 'number')
  endif
enddef

# With mouse=a the terminal forwards right clicks to Vim. Offer a deliberate
# paste at the editing cursor, leaving other windows and mouse models alone.
def FilePasteMenu(): string
  if &mousemodel !=# 'extend' || !EditingBuffer() || !&modifiable || &readonly
      || getmousepos().winid != win_getid() || !has('clipboard_working')
    return "\<RightMouse>"
  endif
  return mode() =~# '^[iR]' ? "\<Cmd>popup! ]VimrcInsertPaste\<CR>" : "\<Cmd>popup! ]VimrcPaste\<CR>"
enddef

if has('menu') && has('clipboard') && !has('gui_running')
    && (g:VimrcNativeIde() || !empty(g:VimrcTerminalHost()))
  nnoremenu ]VimrcPaste.粘贴 "+p
  xnoremenu ]VimrcPaste.粘贴 "+P
  # Terminal :popup checks the Insert entry but can execute its Normal RHS
  # while still inserting. Both must insert the register literally.
  nnoremenu ]VimrcInsertPaste.粘贴 <C-R><C-O>+
  inoremenu ]VimrcInsertPaste.粘贴 <C-R><C-O>+
  for m in ['n', 'x', 'i']
    if empty(maparg('<RightMouse>', m))
      execute m .. 'noremap <silent> <expr> <RightMouse> <SID>FilePasteMenu()'
    endif
  endfor
endif

# Match the provider's published virtual-buffer identity without probing or
# autoloading SimpleRemote. Generic acwrite buffers retain their own view.
def NativeRemoteBuffer(): bool
  if !get(g:, 'vimrc_native_remote_view', true) || &buftype !=# 'acwrite'
    return false
  endif
  var workspace: any = get(g:, 'simpleremote_workspace', {})
  var remote: any = get(b:, 'vimrc_remote', {})
  var status: any = get(g:, 'simpleremote_status', 'disconnected')
  if type(workspace) != v:t_dict || type(remote) != v:t_dict
      || type(status) != v:t_string || empty(status)
      || status ==# 'disconnected' || status =~# '^connecting '
    return false
  endif
  var generation: any = get(remote, 'generation', -1)
  var path: any = get(remote, 'path', '')
  return type(generation) == v:t_number && generation >= 0
    && get(workspace, 'id', -2) == generation
    && get(workspace, 'mode', '') ==# 'virtual'
    && empty(get(workspace, 'local_root', ''))
    && type(path) == v:t_string && path =~# '^/'
    && get(remote, 'uri', '') ==# 'remote://' .. path
    && bufname() ==# 'remote://' .. path
enddef

# Render protocol 8 hosts paint closed folds natively, and protocol 9 hosts
# paint soft-wrapped lines (with 'smoothscroll' rows), so both stay on.
# Before the bridge connects the protocol is unknown: keep the user's view
# and let JTermVim9Ready reapply this policy for an older host.
def NativeProtocolAtLeast(version: number): bool
  var protocol: any = get(g:, 'jterm_vim9_render_protocol', 0)
  return !get(g:, 'jterm_vim9_connected', false)
    || (type(protocol) == v:t_number && protocol >= version)
enddef

def NativeFoldsPainted(): bool
  return NativeProtocolAtLeast(8)
enddef

def NativeWrapPainted(): bool
  return NativeProtocolAtLeast(9)
enddef

def ApplyNativeIdeView()
  # Diff and plugin windows own their display and folds. Other unsupported
  # views, including right-to-left text, keep Vim's compatibility rendering.
  if !g:VimrcNativeIde() || (&buftype !=# '' && !NativeRemoteBuffer())
      || !EditingBuffer() || &diff
    return
  endif
  setlocal nospell nolist conceallevel=0 foldcolumn=0
  if !NativeWrapPainted()
    setlocal nowrap
  endif
  if !NativeFoldsPainted()
    setlocal nofoldenable
  endif
  setlocal signcolumn=yes
enddef

# The negotiated paint protocol is only known after authentication.
def ReapplyNativeIdeViews()
  for window in getwininfo()
    win_execute(window.winid, 'call ' .. expand('<SID>') .. 'ApplyNativeIdeView()')
  endfor
enddef

# An asynchronous read may finish with FileType already set, or in an
# unfocused split. Apply the existing view policy to every visible target
# without changing the user's window, buffer, cursor or focus.
def RemoteBufferReadView()
  var event: any = get(g:, 'simpleremote_event', {})
  if type(event) != v:t_dict || get(event, 'event', '') !=# 'SimpleRemoteBufferRead'
    return
  endif
  var buffer: any = get(event, 'bufnr', 0)
  if type(buffer) != v:t_number || buffer <= 0
    return
  endif
  for window in win_findbuf(buffer)
    win_execute(window, 'call ' .. expand('<SID>') .. 'ApplyNativeIdeView()')
  endfor
enddef

def ApplyHighlights()
  highlight default ExtraWhitespace ctermbg=red guibg=#5f0000
enddef

def ApplyBufferBaseline()
  # 先恢复稳定基线，避免同一 buffer 改 filetype 后局部设置泄漏。
  setlocal expandtab
  setlocal shiftwidth=4
  setlocal softtabstop=4
  setlocal tabstop=4
  setlocal wrap
  setlocal nolinebreak
  setlocal nobreakindent
  setlocal textwidth=0
  setlocal colorcolumn=
  setlocal conceallevel=0
  setlocal nospell
  setlocal spelllang<
  setlocal formatoptions-=c
  setlocal formatoptions-=r
  setlocal formatoptions-=o
  setlocal formatoptions+=j
enddef

def ApplyFiletypeOverrides()
  for [filetypes, arguments] in INDENT_RULES
    if index(filetypes, &filetype) >= 0
      execute 'setlocal ' .. join(arguments)
      break
    endif
  endfor

  if index(PROSE_FILETYPES, &filetype) >= 0
    setlocal linebreak
    setlocal breakindent
  endif

  if &filetype ==# 'gitcommit'
    setlocal textwidth=72
    setlocal colorcolumn=73
    setlocal spell
    setlocal spelllang=en,cjk
  endif
enddef

# Mirror SimpleEdit's UnicodeTab() filetype rules without loading its table.
# An empty list is an explicit opt-out. A different completefunc always wins.
def UnicodeEnabled(): bool
  if !exists('g:loaded_simpleedit') || !EditingBuffer() || get(b:, 'vimrc_large_file', 0)
      || (g:VimrcNativeIde() && &diff)
    return false
  endif
  var configured: any = get(g:, 'simpleedit_unicode_filetypes', ['julia'])
  if type(configured) != v:t_list
    return &l:filetype ==? 'julia'
  endif
  for filetype in configured
    if type(filetype) == v:t_string && &l:filetype ==? filetype
      return true
    endif
  endfor
  return false
enddef

def SyncUnicodeCompletion()
  var enabled = UnicodeEnabled()
  if empty(&l:completefunc) && enabled
    setlocal completefunc=simpleedit#UnicodeComplete
    b:vimrc_unicode_complete = true
  elseif get(b:, 'vimrc_unicode_complete', false)
    if &l:completefunc !=# 'simpleedit#UnicodeComplete'
      unlet b:vimrc_unicode_complete
    elseif !enabled
      setlocal completefunc=
      unlet b:vimrc_unicode_complete
    endif
  endif
enddef

# Remove only our local mappings before checking for globals defined since
# the last visit. A user mapping to the same <Plug> target is still theirs.
const MAP_OWNER = str2nr(matchstr(expand('<SID>'), '\d\+'))

def SyncMaps(mode: string, mappings: list<list<string>>, enabled: bool, expression: bool = false)
  for mapping in mappings
    var existing = maparg(mapping[0], mode, false, true)
    if get(existing, 'buffer', 0) == 1 && get(existing, 'sid', -1) == MAP_OWNER
          && get(existing, 'rhs', '') ==# mapping[1]
      execute $'{mode}unmap <buffer> ' .. mapping[0]
      if !enabled
        continue
      endif
      existing = maparg(mapping[0], mode, false, true)
    endif
    if enabled && empty(existing) && (len(mapping) == 2 || exists(':' .. mapping[2]) == 2)
      execute $'{mode}{expression ? "noremap" : "map"} <buffer> <silent> {expression ? "<expr>" : ""} {mapping[0]} {mapping[1]}'
    endif
  endfor
enddef

def SyncLspMappings()
  var enabled = exists('g:loaded_simplecc') && EditingBuffer()
    && !get(b:, 'vimrc_large_file', 0) && index(LSP_FILETYPES, &filetype) >= 0
    && !(g:VimrcNativeIde() && &diff)
  if !enabled && !get(b:, 'vimrc_simplecc_maps', false)
    return
  endif
  b:vimrc_simplecc_maps = enabled
  SyncMaps('n', SIMPLECC_NMAPS, enabled)
  SyncMaps('i', SIMPLECC_IMAPS, enabled)
  var named = enabled && !empty(bufname())
  var writable = named && !&readonly && &modifiable
  SyncMaps('n', SEMANTIC_NMAPS, named)
  SyncMaps('i', SEMANTIC_IMAPS, named)
  SyncMaps('n', SEMANTIC_POPUP_NMAPS, named, true)
  SyncMaps('i', SEMANTIC_POPUP_IMAPS, named, true)
  SyncMaps('n', SEMANTIC_EDIT_NMAPS, writable)
  SyncMaps('x', SEMANTIC_XMAPS, writable)
enddef

def g:VimrcConfigureFiletype()
  if !EditingBuffer() || (g:VimrcNativeIde() && &diff)
    RefreshLargeFileEditing()
    return
  endif
  ApplyBufferBaseline()
  ApplyFiletypeOverrides()
  # FileType can run after SimpleEditorConfig's BufReadPost hook. Reapply it so
  # project policy wins over this configuration's fallback indentation rules.
  if exists('g:loaded_simpleeditorconfig') && !empty(bufname())
    simpleeditorconfig#Apply(bufnr())
  endif
  # FileType may arrive after the initial large-file detection or on reload.
  # Reassert its opt-outs without resetting workflow's per-window snapshots.
  if exists('*g:VimrcApplyLargeFileMode')
    g:VimrcApplyLargeFileMode()
  endif
  ApplyNativeIdeView()
  RefreshLargeFileEditing()
enddef

def RestoreCursor()
  if !EditingBuffer() || get(b:, 'vimrc_cursor_restored', 0)
        \ || get(b:, 'vimrc_large_file', 0)
        \ || index(['gitcommit', 'gitrebase', 'gitconfig'], &filetype) >= 0
    return
  endif
  b:vimrc_cursor_restored = 1
  var last_line = line('''"')
  if last_line >= 1 && last_line <= line('$')
    execute 'keepjumps normal! g`"'
  endif
enddef

def OwnedWhitespaceMatch(): bool
  var match_id = get(w:, 'vimrc_trailing_ws_match', -1)
  if type(match_id) != v:t_number || match_id <= 0
    return false
  endif
  for match in getmatches()
    if match.id == match_id
      return match.group ==# 'ExtraWhitespace'
            && get(match, 'pattern', '') ==#
              get(w:, 'vimrc_trailing_ws_pattern', '')
    endif
  endfor
  return false
enddef

def ClearWhitespaceMatch()
  # clearmatches() followed by another plugin may reuse our old numeric ID.
  # Delete only the match we still own, never that replacement.
  if OwnedWhitespaceMatch()
    matchdelete(w:vimrc_trailing_ws_match)
  endif
  w:vimrc_trailing_ws_match = -1
  w:vimrc_trailing_ws_pattern = ''
enddef

def PreserveMarkdownBreaks(): bool
  return &filetype =~# '^markdown\%(\.\|$\)'
        && !!get(b:, 'vimrc_preserve_markdown_breaks',
          get(g:, 'vimrc_preserve_markdown_breaks', 1))
enddef

def ShowWhitespaceMatch()
  if !EditingBuffer() || !&modifiable || &binary
        \ || mode() =~# '^i'
        \ || !get(b:, 'vimrc_whitespace_highlight',
          get(g:, 'vimrc_whitespace_highlight', 1))
        \ || get(b:, 'vimrc_large_file', 0)
    ClearWhitespaceMatch()
    return
  endif
  var pattern = PreserveMarkdownBreaks()
        ? MARKDOWN_WHITESPACE_PATTERN : WHITESPACE_PATTERN
  if get(w:, 'vimrc_trailing_ws_pattern', '') ==# pattern
        && OwnedWhitespaceMatch()
    return
  endif
  ClearWhitespaceMatch()
  w:vimrc_trailing_ws_match = matchadd('ExtraWhitespace', pattern, 10)
  w:vimrc_trailing_ws_pattern = pattern
enddef

def g:VimrcStripWhitespace(first: number = 1, last: number = line('$'),
    force: bool = false)
  if !EditingBuffer() || !&modifiable || &readonly || &binary
    g:VimrcWarn('当前 buffer 不允许清理尾随空白')
    return
  endif

  var view = winsaveview()
  var pattern = !force && PreserveMarkdownBreaks()
        ? MARKDOWN_WHITESPACE_PATTERN : WHITESPACE_PATTERN
  try
    execute $'silent keepjumps keeppatterns :{first},{last}substitute/'
          .. pattern .. '//e'
  finally
    winrestview(view)
    ShowWhitespaceMatch()
  endtry
enddef

command! -range=% -bang StripWhitespace
      \ call g:VimrcStripWhitespace(<line1>, <line2>, '<bang>' ==# '!')

def CheckCurrentFile()
  # Without a buffer number :checktime stats every loaded file on each switch.
  # Hidden files are checked when entered; remote buffers own their transport.
  if &buftype ==# '' && !empty(bufname()) && &autoread && !&modified
    execute 'silent! checktime ' .. bufnr()
  endif
enddef

def RefreshLargeFileEditing()
  SyncUnicodeCompletion()
  SyncLspMappings()
  ShowWhitespaceMatch()
enddef

def ResizeEditors()
  # When a terminal popup owns input, :wincmd fails with E994 and
  # interrupts the other resize handlers, including the terminal's.
  if win_gettype() !=# 'popup'
    unlet! t:vimrc_zoom
    wincmd =
  endif
enddef

# ============================================================================
# 自动命令
# ============================================================================
# Plugins may detect the filetype while vimrc is still loading. Define the
# highlight group before installing handlers or configuring that buffer.
ApplyHighlights()

augroup vimrc_core
  autocmd!
  autocmd WinEnter * call FocusEditor()
  autocmd BufWinLeave * call RestoreCursorLine()
  autocmd FileType * call g:VimrcConfigureFiletype()
  autocmd BufReadPost * call RestoreCursor()
  autocmd FocusGained,BufEnter * call CheckCurrentFile()
  autocmd BufEnter * call RefreshLargeFileEditing()
  autocmd OptionSet readonly,modifiable call RefreshLargeFileEditing()
  autocmd VimResized * call ResizeEditors()
  autocmd ColorScheme * call ApplyHighlights()
  autocmd InsertEnter * call ClearWhitespaceMatch()
  autocmd InsertLeave,BufWinEnter,WinEnter * call ShowWhitespaceMatch()
  autocmd BufWinEnter,WinEnter * call ApplyNativeIdeView()
  autocmd User JTermVim9Ready call ReapplyNativeIdeViews()
  autocmd User SimpleRemoteBufferRead call RemoteBufferReadView()
  autocmd BufWinLeave * call ClearWhitespaceMatch()
  autocmd User VimrcLargeFileChanged call RefreshLargeFileEditing()
  autocmd FileType help,man
        \ nnoremap <buffer> <silent> q <Cmd>close<CR>
  autocmd FileType qf
        \ nnoremap <buffer> <silent> q <Cmd>close<CR>
  # TerminalOpen also fires for hidden jobs while the source window is
  # current. Only change the gutter in a newly opened terminal window.
  if exists('##TerminalWinOpen')
    autocmd TerminalWinOpen *
          \ setlocal nonumber norelativenumber signcolumn=no
  endif
augroup END

if &filetype !=# ''
  g:VimrcConfigureFiletype()
endif

# A reload can happen with a sidebar focused or with ordinary files open in
# other tabs. Reassert only the native file windows without changing focus.
if g:VimrcNativeIde()
  ReapplyNativeIdeViews()
endif

# Keep the split tree intact. An ordered list of window IDs alone would
# not detect a rotation from horizontal to vertical splits.
# A child frame ends at the lower-right leaf of its subtree. Capture the
# actual separators, outermost first, instead of assigning sizes to leaves.
# In nested layouts changing one leaf can otherwise resize a whole sibling.
def Border(id: number, vertical: bool): number
  var pos = win_screenpos(id)
  return vertical ? pos[1] + winwidth(id) : pos[0] + winheight(id)
enddef

def CollectBorders(frame: list<any>, borders: list<list<number>>)
  if frame[0] ==# 'leaf'
    return
  endif
  var vertical = frame[0] ==# 'row'
  var children = frame[1]
  for child in children[: -2]
    var edge = child
    while edge[0] !=# 'leaf'
      edge = edge[1][-1]
    endwhile
    add(borders, [edge[1], vertical ? 1 : 0, Border(edge[1], vertical)])
  endfor
  for child in children
    CollectBorders(child, borders)
  endfor
enddef

def RestoreBorders(borders: list<list<number>>)
  for [id, vertical, target] in borders
    var offset = target - Border(id, !!vertical)
    if offset != 0
      if vertical
        win_move_separator(id, offset)
      else
        win_move_statusline(id, offset)
      endif
    endif
  endfor
enddef

def g:VimrcZoom(): bool
  if !empty(getcmdwintype())
    return false
  endif
  var previous = get(t:, 'vimrc_zoom', {})
  unlet! t:vimrc_zoom
  var layout = winlayout()
  var screen = [&columns, &lines]
  if !empty(previous) && (previous.layout != layout || previous.screen != screen)
    g:VimrcWarn('分屏布局已变化，已保留当前布局')
    return false
  endif
  if winnr('$') == 1
    g:VimrcWarn('当前标签页只有一个窗口')
    return false
  endif
  var keep = &splitkeep
  try
    # 'screen' can move the cursor in an inactive split when it shrinks.
    noautocmd set splitkeep=cursor
    if empty(previous)
      var borders: list<list<number>> = []
      CollectBorders(layout, borders)
      t:vimrc_zoom = {layout: layout, screen: screen, borders: borders}
      noautocmd resize
      noautocmd vertical resize
    else
      RestoreBorders(previous.borders)
    endif
  finally
    execute 'noautocmd set splitkeep=' .. keep
  endtry
  return true
enddef

command! VimrcZoom call g:VimrcZoom()
