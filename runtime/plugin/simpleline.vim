vim9script

if exists('g:loaded_simpleline')
  finish
endif
g:loaded_simpleline = 1
g:simpleline_version = '0.4.0'

def ConfigFlag(name: string, default_value: number): number
  var value = get(g:, name, default_value)
  if type(value) == v:t_bool
    return value ? 1 : 0
  endif
  if type(value) == v:t_number
    return value != 0 ? 1 : 0
  endif
  return default_value
enddef

# =============================================================
# Configuration
# =============================================================
g:simpleline_debug = ConfigFlag('simpleline_debug', 0)
g:simpleline_daemon_path = get(g:, 'simpleline_daemon_path', '')
g:simpleline_auto_enable = ConfigFlag('simpleline_auto_enable', 1)
g:simpleline_statusline = ConfigFlag('simpleline_statusline', 1)
g:simpleline_tabline = ConfigFlag('simpleline_tabline', 1)
g:simpleline_git_enabled = ConfigFlag('simpleline_git_enabled', 1)
g:simpleline_git_show_status = ConfigFlag('simpleline_git_show_status', 1)
g:simpleline_git_show_operation = ConfigFlag('simpleline_git_show_operation', 1)
g:simpleline_enable_default_mappings = ConfigFlag('simpleline_enable_default_mappings', 1)

# Separator style: 'arrow' (powerline), 'round', 'plain'
g:simpleline_separator = get(g:, 'simpleline_separator', 'arrow')
# Git info refresh interval (ms). Only directories the daemon is not watching
# are polled at all, so with a 'watch'-capable daemon this is the fallback rate,
# not the refresh rate.
g:simpleline_git_interval = get(g:, 'simpleline_git_interval', 2000)
# Let a capable daemon report a repository's changes instead of being asked for
# them every interval. Turn it off on a filesystem whose change notifications
# are unreliable — some network and container mounts — to keep the poll.
g:simpleline_git_watch = ConfigFlag('simpleline_git_watch', 1)
# Where the branch and ahead/behind come from: 'auto' prefers simplegit's
# published status dictionary and falls back to Simpleline's own daemon,
# 'daemon' ignores simplegit, 'simplegit' ignores the daemon.
g:simpleline_git_provider = get(g:, 'simpleline_git_provider', 'auto')
# Per-file added/changed/removed *lines*, which only simplegit knows. Off by
# default: it looks like the worktree file counts and means something else.
g:simpleline_show_hunks = ConfigFlag('simpleline_show_hunks', 0)
# Show devicons for filetype (requires Nerd Font)
g:simpleline_nerdfont = ConfigFlag('simpleline_nerdfont', 1)
# Statusline sections. Narrow windows automatically hide metadata first.
g:simpleline_compact_width = get(g:, 'simpleline_compact_width', 80)
g:simpleline_show_filetype = ConfigFlag('simpleline_show_filetype', 1)
g:simpleline_show_encoding = ConfigFlag('simpleline_show_encoding', 1)
g:simpleline_show_fileformat = ConfigFlag('simpleline_show_fileformat', 1)
g:simpleline_show_position = ConfigFlag('simpleline_show_position', 1)
g:simpleline_show_lsp = ConfigFlag('simpleline_show_lsp', 1)
g:simpleline_show_breadcrumb = ConfigFlag('simpleline_show_breadcrumb', 1)
g:simpleline_breadcrumb_width = get(g:, 'simpleline_breadcrumb_width', 36)
# The simpleremote workspace segment ('ssh:host:project'); it renders nothing
# without simpleremote or while disconnected.
g:simpleline_show_remote = ConfigFlag('simpleline_show_remote', 1)
g:simpleline_show_search = ConfigFlag('simpleline_show_search', 1)
# searchcount() budget for the search segment. Its result is memoized on every
# input searchcount() reads, so these only bound the cost of a real recompute:
# maxcount 0 counts every match, timeout 0 never gives up — and can therefore
# stall a redraw on a pathological pattern.
g:simpleline_search_maxcount = get(g:, 'simpleline_search_maxcount', 99)
g:simpleline_search_timeout = get(g:, 'simpleline_search_timeout', 20)
g:simpleline_show_recording = ConfigFlag('simpleline_show_recording', 1)
g:simpleline_show_selections = ConfigFlag('simpleline_show_selections', 1)
g:simpleline_show_results = ConfigFlag('simpleline_show_results', 1)
g:simpleline_show_diagnostics = ConfigFlag('simpleline_show_diagnostics', 1)
g:simpleline_show_diagnostic_details = ConfigFlag('simpleline_show_diagnostic_details', 0)
g:simpleline_filetype_icons = get(g:, 'simpleline_filetype_icons', {})
# Keep Vim's native %f rendering unless the user explicitly asks for a path
# policy shared with the buffer tabline. Runtime reads validate the value too,
# so changing it before :SimpleLineReload cannot poison the statusline.
g:simpleline_filename_mode = get(g:, 'simpleline_filename_mode', 'native')
# Declarative statusline layout: {left: [...], right: [...]} of segment names,
# inline {fn, hl} dicts, or names registered with simpleline#RegisterSegment().
# Empty means "the built-in order"; a side left out keeps its default, so
# overriding one side does not blank the other.
g:simpleline_sections = get(g:, 'simpleline_sections', {})
g:simpleline_sections_compact = get(g:, 'simpleline_sections_compact', {})
# Per-kind overrides, keyed by 'filetype' first and 'buftype' second so that one
# entry can cover every scratch buffer without naming each filetype.
g:simpleline_sections_filetype = get(g:, 'simpleline_sections_filetype', {})

# =============================================================
# Tabline configuration (merged from simpletabline)
# =============================================================
g:simpletabline_show_modified = ConfigFlag('simpletabline_show_modified', 1)
g:simpletabline_item_sep      = get(g:, 'simpletabline_item_sep', ' | ')
g:simpletabline_key_sep       = get(g:, 'simpletabline_key_sep', '  ')
g:simpletabline_superscript_index = ConfigFlag('simpletabline_superscript_index', 1)
g:simpletabline_listed_only   = ConfigFlag('simpletabline_listed_only', 1)
g:simpletabline_pick_chars    = get(g:, 'simpletabline_pick_chars', 'asdfjkl;ghqweruiopzxcvbnm')
g:simpletabline_show_indexes  = ConfigFlag('simpletabline_show_indexes', 1)
g:simpletabline_path_mode     = get(g:, 'simpletabline_path_mode', 'abbr')
g:simpletabline_fallback_cwd_root = ConfigFlag('simpletabline_fallback_cwd_root', 1)
g:simpletabline_newbuf_side   = get(g:, 'simpletabline_newbuf_side', 'right')
g:simpletabline_clickable     = ConfigFlag('simpletabline_clickable', 1)
g:simpletabline_ellipsis      = get(g:, 'simpletabline_ellipsis', ' … ')
# Colour tabline buffers by their Git state. Needs a daemon advertising the
# 'git-status' capability; an older binary is never asked for the data.
g:simpletabline_git_status    = ConfigFlag('simpletabline_git_status', 1)
# Optional glyph per state, for example {'M': '●', 'A': '✚', 'D': '✖', 'U': '!'}.
# Empty by default: colour alone costs no tabline width.
g:simpletabline_git_status_icons = get(g:, 'simpletabline_git_status_icons', {})

# Tabline highlight defaults
highlight default link SimpleTablineActive        TabLineSel
highlight default link SimpleTablineInactive      TabLine
highlight default link SimpleTablineFill          TabLineFill
highlight default link SimpleTablinePickDigit     Title
highlight default link SimpleTablineIndex         TabLine
highlight default link SimpleTablineIndexActive   TabLineSel
highlight default link SimpleTablineSep           TabLine
highlight default link SimpleTablineSepCurrent    TabLineSel
# Per-file Git state, linked to the colorscheme's own diff groups rather than
# to a palette of our own.
highlight default link SimpleTablineGitModified   DiffChange
highlight default link SimpleTablineGitAdded      DiffAdd
highlight default link SimpleTablineGitDeleted    DiffDelete
highlight default link SimpleTablineGitConflict   Error
highlight default SimpleTablinePickHint guifg=#ff0000 ctermfg=red gui=bold cterm=bold

def g:SimpleTablineApplyHL()
  # TabLineSel (active buffer)
  var id_sel   = synIDtrans(hlID('TabLineSel'))
  var sel_bg_gui = synIDattr(id_sel, 'bg#', 'gui')
  var sel_bg_ctm = synIDattr(id_sel, 'bg',  'cterm')
  if sel_bg_gui ==# '' | sel_bg_gui = 'NONE' | endif
  if sel_bg_ctm ==# '' || sel_bg_ctm =~# '^\D' | sel_bg_ctm = 'NONE' | endif

  # Read the selected foreground again on ColorScheme, including light/dark
  # switches. Explicit user colours still take priority.
  var cyan_gui = get(g:, 'simpletabline_cyan_gui', synIDattr(id_sel, 'fg#', 'gui'))
  var cyan_cterm = get(g:, 'simpletabline_cyan_cterm', synIDattr(id_sel, 'fg', 'cterm'))
  if type(cyan_gui) != v:t_string || cyan_gui !~# '^\%(#[0-9A-Fa-f]\{6}\|[A-Za-z][A-Za-z0-9]*\)$'
    cyan_gui = '#00ffff'
  endif
  if type(cyan_cterm) != v:t_string || cyan_cterm !~# '^\%([0-9]\{1,3}\|[A-Za-z][A-Za-z0-9]*\)$'
    cyan_cterm = '14'
  endif

  execute 'highlight SimpleTablineSepCurrent guifg=' .. cyan_gui .. ' guibg=' .. sel_bg_gui .. ' gui=bold ctermfg=' .. cyan_cterm .. ' ctermbg=' .. sel_bg_ctm .. ' cterm=bold'
  execute 'highlight SimpleTablineActive     guifg=' .. cyan_gui .. ' guibg=' .. sel_bg_gui .. ' gui=bold ctermfg=' .. cyan_cterm .. ' ctermbg=' .. sel_bg_ctm .. ' cterm=bold'
  execute 'highlight SimpleTablineIndexActive guifg=' .. cyan_gui .. ' guibg=' .. sel_bg_gui .. ' gui=bold ctermfg=' .. cyan_cterm .. ' ctermbg=' .. sel_bg_ctm .. ' cterm=bold'

  # TabLine (inactive buffer)
  var id_inact    = synIDtrans(hlID('TabLine'))
  var tl_bg_gui  = synIDattr(id_inact, 'bg#', 'gui')
  var tl_bg_ctm  = synIDattr(id_inact, 'bg',  'cterm')
  var tl_fg_gui  = synIDattr(id_inact, 'fg#', 'gui')
  var tl_fg_ctm  = synIDattr(id_inact, 'fg',  'cterm')
  if tl_bg_gui ==# '' | tl_bg_gui = 'NONE' | endif
  if tl_bg_ctm ==# '' || tl_bg_ctm =~# '^\D' | tl_bg_ctm = 'NONE' | endif
  if tl_fg_gui ==# '' | tl_fg_gui = 'NONE' | endif
  if tl_fg_ctm ==# '' || tl_fg_ctm =~# '^\D' | tl_fg_ctm = 'NONE' | endif

  execute 'highlight SimpleTablineSep guifg=' .. tl_fg_gui .. ' guibg=' .. tl_bg_gui .. ' ctermfg=' .. tl_fg_ctm .. ' ctermbg=' .. tl_bg_ctm
  execute 'highlight SimpleTablineAction guifg=' .. cyan_gui .. ' guibg=' .. tl_bg_gui .. ' ctermfg=' .. cyan_cterm .. ' ctermbg=' .. tl_bg_ctm .. ' gui=bold cterm=bold'

  # TabLineFill (background)
  var id_fill    = synIDtrans(hlID('TabLineFill'))
  var fill_bg_gui = synIDattr(id_fill, 'bg#', 'gui')
  var fill_bg_ctm = synIDattr(id_fill, 'bg',  'cterm')
  if fill_bg_gui ==# '' | fill_bg_gui = 'NONE' | endif
  if fill_bg_ctm ==# '' || fill_bg_ctm =~# '^\D' | fill_bg_ctm = 'NONE' | endif

  # Powerline transition highlights (fg = left section bg, bg = right section bg)
  execute 'highlight SimpleTabFillToAct    guifg=' .. fill_bg_gui .. ' guibg=' .. sel_bg_gui .. ' ctermfg=' .. fill_bg_ctm .. ' ctermbg=' .. sel_bg_ctm
  execute 'highlight SimpleTabFillToInact  guifg=' .. fill_bg_gui .. ' guibg=' .. tl_bg_gui .. ' ctermfg=' .. fill_bg_ctm .. ' ctermbg=' .. tl_bg_ctm
  execute 'highlight SimpleTabActToFill    guifg=' .. sel_bg_gui .. ' guibg=' .. fill_bg_gui .. ' ctermfg=' .. sel_bg_ctm .. ' ctermbg=' .. fill_bg_ctm
  execute 'highlight SimpleTabInactToFill  guifg=' .. tl_bg_gui .. ' guibg=' .. fill_bg_gui .. ' ctermfg=' .. tl_bg_ctm .. ' ctermbg=' .. fill_bg_ctm
  execute 'highlight SimpleTabActToInact   guifg=' .. sel_bg_gui .. ' guibg=' .. tl_bg_gui .. ' ctermfg=' .. sel_bg_ctm .. ' ctermbg=' .. tl_bg_ctm
  execute 'highlight SimpleTabInactToAct   guifg=' .. tl_bg_gui .. ' guibg=' .. sel_bg_gui .. ' ctermfg=' .. tl_bg_ctm .. ' ctermbg=' .. sel_bg_ctm
  execute 'highlight SimpleTabInactSep     guifg=' .. fill_bg_gui .. ' guibg=' .. tl_bg_gui .. ' ctermfg=' .. fill_bg_ctm .. ' ctermbg=' .. tl_bg_ctm
enddef

# =============================================================
# Commands
# =============================================================
command! SimpleLine simpleline#Enable()
command! SimpleLineDisable simpleline#Disable()
command! SimpleLineDebug simpleline#DebugStatus()
command! SimpleLineHealth simpleline#Health()
command! SimpleLineRestart simpleline#Restart()
command! SimpleLineLog simpleline#ShowLog()
command! SimpleLineToggle simpleline#Toggle()
command! SimpleLineReload simpleline#Reload()
command! SimpleLineGitRefresh simpleline#RequestGitRefresh()

# Tabline commands
command! BufferPick  call simpleline#BufferPick()
command! BufferJump1 call simpleline#BufferJump1()
command! BufferJump2 call simpleline#BufferJump2()
command! BufferJump3 call simpleline#BufferJump3()
command! BufferJump4 call simpleline#BufferJump4()
command! BufferJump5 call simpleline#BufferJump5()
command! BufferJump6 call simpleline#BufferJump6()
command! BufferJump7 call simpleline#BufferJump7()
command! BufferJump8 call simpleline#BufferJump8()
command! BufferJump9 call simpleline#BufferJump9()
command! BufferJump0 call simpleline#BufferJump0()
command! -nargs=1 SimpleLineBufferJump call simpleline#BufferJumpCommand(<q-args>)

nnoremap <silent> <Plug>(simpleline-buffer-pick) :<C-U>BufferPick<CR>
for i in range(10)
  execute 'nnoremap <silent> <Plug>(simpleline-buffer-jump-' .. i .. ') :<C-U>call simpleline#BufferJump(' .. i .. ')<CR>'
endfor

# Preserve the historical defaults, but never replace a mapping owned by the user.
if g:simpleline_enable_default_mappings
  if maparg('<leader>bp', 'n') ==# ''
    nmap <silent> <leader>bp <Plug>(simpleline-buffer-pick)
  endif
  if maparg('<leader>bj', 'n') ==# ''
    nmap <silent> <leader>bj <Plug>(simpleline-buffer-pick)
  endif
endif

# =============================================================
# Auto-enable
# =============================================================
augroup SimpleLine
  autocmd!
  if g:simpleline_auto_enable
    autocmd VimEnter * ++once simpleline#Enable()
  endif
  autocmd VimLeavePre * try | simpleline#Stop() | catch | endtry
augroup END

if g:simpleline_auto_enable && v:vim_did_enter
  simpleline#Enable()
endif

augroup SimpleTablineAuto
  autocmd!
  autocmd VimEnter * call g:SimpleTablineApplyHL() | redrawstatus
  autocmd ColorScheme * highlight default link SimpleTablineActive        TabLineSel
        \ | highlight default link SimpleTablineInactive      TabLine
        \ | highlight default link SimpleTablineFill          TabLineFill
        \ | highlight default link SimpleTablinePickDigit     Title
        \ | highlight default link SimpleTablineIndex         TabLine
        \ | highlight default link SimpleTablineIndexActive   TabLineSel
        \ | highlight default link SimpleTablineSep           TabLine
        \ | highlight default link SimpleTablineSepCurrent    TabLineSel
        \ | highlight default link SimpleTablineGitModified   DiffChange
        \ | highlight default link SimpleTablineGitAdded      DiffAdd
        \ | highlight default link SimpleTablineGitDeleted    DiffDelete
        \ | highlight default link SimpleTablineGitConflict   Error
        \ | highlight default SimpleTablinePickHint guifg=#ff0000 ctermfg=red gui=bold cterm=bold
        \ | call g:SimpleTablineApplyHL()
augroup END

augroup SimpleTablineRefresh
  autocmd!
  autocmd User SimpleTablineRefresh redrawtabline
  # The rendered tabline is memoized on a key built from the buffer list, the
  # current buffer, modified flags, names and width.  These two events change
  # the output without touching any of that — the filetype icon and the
  # shortened display name — so they invalidate explicitly.
  autocmd FileType,BufFilePost * call simpleline#InvalidateTabline()
augroup END
