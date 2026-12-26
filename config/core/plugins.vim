vim9script

var C = g:vimrc_context
var root = C.root
var session_dir = C.session_dir
var simplecc_user_config = C.simplecc_user_config
var plugins_enabled = C.plugins_enabled
var plugins_ready = plugins_enabled && isdirectory(C.runtime .. '/plugin')
      \ && filereadable(C.runtime .. '/autoload/jvide/daemon.vim')

# One runtime tree supplies plugin/, autoload/, colors/, indent/ and doc/.
# Vim performs the first plugin scan after .vimrc. Late activation (e.g.
# reloading a previously core-only session) needs one explicit scan instead.
var activate = false
if plugins_ready
  # Vim interprets runtime entries as globs, including absolute paths.
  var runtime = escape(C.runtime, ',*?[{$')
  if index(split(&runtimepath, '\\\@<!,'), runtime) < 0
    &runtimepath = runtime .. ',' .. &runtimepath
    activate = !!v:vim_did_enter
  endif
elseif plugins_enabled
  g:VimrcWarn('JVide runtime 不完整，已保留核心编辑功能')
endif

# ============================================================================
# 插件加载前配置
# ============================================================================

# .vimrc.before and values changed interactively remain authoritative on reload.
# All simple* options below are defaults, including plugin mapping switches.
def Default(name: string, value: any)
  if !has_key(g:, name)
    g:[name] = value
  endif
enddef

# Environment-derived defaults follow a changed XDG state or project-marker
# policy on reload. A value that the user replaced has independent ownership.
def ManagedDefault(name: string, value: any)
  var managed = get(g:, 'vimrc_managed_plugin_defaults', {})
  if !has_key(g:, name)
        || (has_key(managed, name) && g:[name] ==# managed[name])
    g:[name] = deepcopy(value)
    managed[name] = deepcopy(value)
  elseif has_key(managed, name)
    remove(managed, name)
  endif
  g:vimrc_managed_plugin_defaults = managed
enddef

# SimplePlug only manages optional packages declared in ~/.vimrc.local.
# Bundled modules are part of the checkout and never run plugin install hooks.
Default('simpleplug_dir', C.plugin_home)
Default('simpleplug_auto_install', 0)
Default('simpleplug_jobs', 8)
Default('simpleplug_window_width', 88)

# SimpleFinder
# simplefinder_remote：直接搜索 SimpleRemote 当前 workspace（文件与 grep 都走
# agent，不要求本地投影）；粘贴进 prompt 的多行文本原样作为查询词。
Default('simplefinder_remote', 1)
Default('simplefinder_max_results', 300)
Default('simplefinder_debounce_ms', 40)
Default('simplefinder_panel_width', 52)
Default('simplefinder_position', 'right')
ManagedDefault('simplefinder_root_markers', get(g:, 'vimrc_root_markers', ['.git']))

# SimpleTree
Default('simpletree_set_default_mapping', 0)
Default('simpletree_width', 40)
Default('simpletree_auto_refresh_interval', 5000)
# Hosts choose their own font. Private-use icons would show up as missing
# glyphs in a stock terminal font. Explicit plugin preferences still win.
var terminal_ui = !g:VimrcNativeIde() && !has('gui_running') && !empty(g:VimrcTerminalHost())
var icons = g:VimrcNativeIde() || terminal_ui ? 0 : 1
Default('simpletree_use_nerdfont', icons)

# SimpleLine：Git 仅由事件驱动刷新，避免常驻轮询。
Default('simpleline_enable_default_mappings', 0)
Default('simpleline_separator', 'arrow')
Default('simpleline_nerdfont', icons)
Default('simpleline_git_interval', 0)
Default('simpleline_compact_width', 88)
if terminal_ui
  Default('simpleline_terminal_ui', 1)
  Default('simpleline_filename_mode', 'rel')
  Default('simpletabline_terminal_ui', 1)
  Default('simpletree_terminal_ui', 1)
  Default('simplefinder_terminal_ui', 1)
endif
# Keep remote identity and editing indicators in narrow IDE splits. Don't
# mask a user's custom global layout with our compact defaults.
if g:VimrcNativeIde() || !empty(g:VimrcTerminalHost())
  Default('simpleline_show_view', 1)
  Default('simpletree_responsive_width', 1)
  Default('simpletree_fit_names', 1)
  Default('simpletabline_path_mode', 'unique')
  # Mathematical digits can fall back to a proportional font and shift
  # the right edge of the tabline relative to the editor grid.
  Default('simpletabline_superscript_index', 0)
  Default('simpletabline_padding', 1)
  Default('simpletabline_key_sep', ' ')
  Default('simpletabline_item_sep', ' ')
  if !exists('g:simpleline_sections')
    Default('simpleline_sections_compact', {
      left: ['mode', 'view', 'remote', 'recording', 'selections', 'diagnostics', 'filename'],
      right: ['compact_status', 'position'],
    })
  endif
endif
Default('simpletabline_path_mode', 'abbr')

# A source-only checkout must not retry a missing backend
# on every BufEnter. Its branch segment can still read SimpleGit's cache.
# Recheck after a build or reload, never from a redraw or a window event.
def ConfigureLineGit()
  if !plugins_ready
    return
  endif
  var available = !empty(jvide#daemon#Find('simpleline'))
  ManagedDefault('simpleline_git_provider', available ? 'auto' : 'simplegit')
  ManagedDefault('simpletabline_git_status', available ? 1 : 0)
enddef

ConfigureLineGit()
augroup vimrc_simpleline_git
  autocmd!
  if plugins_ready
    autocmd User JVideBuildComplete call ConfigureLineGit()
  endif
augroup END

# SimpleMinimap
Default('simpleminimap_set_default_mapping', 0)
Default('simpleminimap_width', 16)
Default('simpleminimap_debounce', 120)
Default('simpleminimap_ignore_filetypes', [
  'help',
  'qf',
  'startify',
  'simpletree',
  'simpleminimap',
  'vimrcinspector',
])

# SimpleTreeSitter 同时负责语义高亮、彩虹括号，并用 Vim 自带 matchit 做块匹配。
if (g:VimrcNativeIde() || !empty(g:VimrcTerminalHost())) && get(g:, 'simpleline_show_breadcrumb', 1)
  Default('simpletreesitter_breadcrumb', 1)
endif
Default('simpletreesitter_rainbow_brackets', 1)
Default('simpletreesitter_match_words', 1)
Default('simpletreesitter_outline_width', 40)
Default('simpletreesitter_outline_fancy', 1)
Default('simpletreesitter_max_buffer_bytes', 5 * 1024 * 1024)

# SimpleCC：统一接管键位，禁用自动下载语言服务器。
Default('simplecc_no_default_maps', 1)
Default('simplecc_auto_install', 0)
Default('simplecc_auto_start', 1)
Default('simplecc_auto_complete', 1)
Default('simplecc_native_completion', 1)
Default('simplecc_complete_delay', g:VimrcNativeIde() ? 55 : 80)
Default('simplecc_complete_resolve_delay', g:VimrcNativeIde() ? 90 : 120)
Default('simplecc_complete_max_items', 80)
ManagedDefault('simplecc_inlay_hints', g:VimrcNativeIde() ? 0 : 1)
def SignatureDefault()
  # Only enable automatic native hints after the bridge confirms card
  # support. A personal SimpleCC setting still owns the option.
  var cards = get(g:, 'jterm_vim9_popup_cards', false) && get(g:, 'simplecc_popup_cards', true)
  ManagedDefault('simplecc_signature_help', !g:VimrcNativeIde() || cards ? 1 : 0)
enddef
SignatureDefault()
augroup jvide_signature_default
  autocmd!
  autocmd User JTermVim9Ready,JTermVim9Disconnected call SignatureDefault()
augroup END
Default('simplecc_virtual_diag', 0)
Default('simplecc_semantic_tokens', 0)
# Project SimpleCC files can choose executable commands.  Default to a trusted,
# explicit user/repository config; project-first discovery is opt-in.
var default_simplecc_config = filereadable(simplecc_user_config)
      \ ? simplecc_user_config
      \ : root .. '/simplecc.json'
var managed_config_existed = get(g:, 'vimrc_simplecc_config_is_managed', 0) == 1
var config_was_user_set = exists('g:simplecc_config_path')
      \ && (!managed_config_existed
        \ || g:simplecc_config_path !=# get(
          g:,
          'vimrc_simplecc_managed_config',
          ''))
if !config_was_user_set
  g:simplecc_config_path = default_simplecc_config
  g:vimrc_simplecc_managed_config = default_simplecc_config
  g:vimrc_simplecc_config_is_managed = 1
else
  g:vimrc_simplecc_config_is_managed = 0
endif

# 原生 +clipboard 可直接工作；否则由 SimpleClipboard daemon/OSC52 降级。
Default('simpleclipboard_no_default_mappings', 1)
Default('simpleclipboard_auto_copy', has('unnamedplus') ? 0 : 1)
Default('simpleclipboard_daemon_autostart', has('unnamedplus') ? 0 : 1)

# SimpleGit：键位统一由 mappings.vim 管理。
Default('simplegit_enable_default_mappings', 0)
# 默认关闭当前行 inlay blame，需要时用 <leader>gt 开启。
Default('simplegit_line_blame', 0)

# SimpleMarkdown：键位统一由 mappings.vim 管理；插件默认的 <leader>md 会落进
# minimap 的 m 前缀组，预览键位改挂在 <leader>p 下。
Default('simplemarkdown_set_default_mapping', 0)

# 编辑基础能力都由 simple* 提供。键位集中在 mappings.vim；SimplePairs 的
# insert expr 映射例外，因为每个字符都需要直接返回待插入文本。
Default('simplecomment_default_mappings', 0)
Default('simplepairs_default_mappings', 1)
Default('simplemulti_default_mappings', 0)
Default('simpleedit_yank_highlight', 1)
Default('simpleedit_yank_duration', 220)
Default('simpleeditorconfig_enable', 1)
Default('simpleeditorconfig_remote', 1)

# SimpleTerminal 会优先使用 SimpleRemote 当前 workspace；已有终端仍留在创建时
# 的 workspace，不因后来切换根目录而被悄悄挪走。
Default('simpleterminal_prefer_remote', 1)
Default('simpleterminal_width', 82)
Default('simpleterminal_height', 76)

# SimpleWhichKey：不止 leader，Vim 自己的前缀键也给提示面板。<leader> 下已经有
# 更长的映射，Vim 本来就会等 timeoutlen，所以那一档不再叠加自己的延时；g/z/
# <C-w> 这些 Vim 立刻分发的前缀才用 delay。
Default('simplewhichkey_delay', 180)
Default('simplewhichkey_position', 'bottom')
Default('simplewhichkey_sort', 'group')
# <leader>0…<leader>9 是 SimpleLine 的 buffer 索引，十个条目会把 leader 面板挤
# 满，留在键位里但不进面板。
Default('simplewhichkey_ignore', range(0, 9)->mapnew((_, index) => '<leader>' .. index))

# SimpleStartify：每次进入启动页随机一套布局，并避免连续重复；session 仍只写
# XDG state。保留 filetype=startify，现有 sidebar/minimap 规则无需兼容分支。
Default('simplestartify_style', 'random')
Default('simplestartify_styles', ['minimal', 'boxed', 'centered', 'terminal'])
Default('simplestartify_avoid_repeat', 1)
Default('simplestartify_recent_count', 7)
Default('simplestartify_session_count', 4)
# 启动页同时列出最近的 SimpleRemote workspace，点击直接重连。
Default('simplestartify_remote_count', 3)
Default('simplestartify_change_to_dir', 0)
Default('simplestartify_change_to_vcs_root', 1)
ManagedDefault('simplestartify_session_dir', session_dir)
Default('simplestartify_session_persistence', 1)

# netrw 作为无插件时的可靠后备。
Default('netrw_banner', 0)
Default('netrw_liststyle', 3)
Default('netrw_fastbrowse', 2)

# ============================================================================
# 启用内置运行时
# ============================================================================
filetype plugin indent on
# On reload both :syntax enable and :colorscheme reapply the theme.
C.setting_colors = true
syntax enable
if activate
  for script in sort(readdir(C.runtime .. '/plugin', (path) => path =~# '\.vim$'))
    execute 'source ' .. fnameescape(C.runtime .. '/plugin/' .. script)
  endfor
endif

C.plugins_ready = plugins_ready
g:vimrc_plugins_ready = plugins_ready ? 1 : 0

# SimpleLine already shows the current mode; keep Vim's duplicate -- INSERT --
# only as a no-plugin fallback.
if plugins_ready
  set noshowmode
else
  set showmode
endif

# ============================================================================
# 颜色
# ============================================================================
Default('vimrc_colorscheme', 'spacemacs')
var offered = g:VimrcTerminalBackground()
var follow_host = !v:vim_did_enter && !empty(offered) && plugins_ready && g:vimrc_colorscheme ==# 'spacemacs'
  && !exists('g:vimrc_background') && !exists('g:spacemacs_theme_mode')
if !empty(offered) && len(split(execute('verbose set background?'), "\n")) > 1
  # Respect an explicit :set background in ~/.vimrc.before or --cmd.
  follow_host = false
  offered = &background
endif
Default('vimrc_background', empty(offered) ? 'dark' : offered)
try
  &background = g:vimrc_background
  execute 'colorscheme ' .. fnameescape(g:vimrc_colorscheme)
catch /^Vim\%((\a\+)\)\=:E185/
  if &background ==# 'light'
    colorscheme morning
  else
    colorscheme habamax
  endif
finally
  unlet C.setting_colors
endtry

# Older Vim builds without the general OSC decoder use the launch hint
# only. A user who disabled terminal background queries keeps that choice.
if follow_host && exists('v:termosc') && exists('##TermResponseAll')
    && has('timers') && has('reltime') && has('float') && exists('*echoraw')
    && len(split(execute('verbose set t_RB?'), "\n")) == 1
  execute 'source ' .. fnameescape(root .. '/config/core/terminal_theme.vim')
endif
