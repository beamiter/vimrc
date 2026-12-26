vim9script

if exists('g:colors_name')
  highlight clear
endif
g:colors_name = 'spacemacs'

# 读取模式：优先 g:spacemacs_theme_mode，否则取 &background
var mode = get(g:, 'spacemacs_theme_mode', &background)
if mode !=# 'dark' && mode !=# 'light'
  mode = &background
endif
&background = mode

# 用户选项
const OPT_BOLD: bool = get(g:, 'spacemacs_theme_bold', true)
const OPT_ITALIC: bool = get(g:, 'spacemacs_theme_italic', true)
const OPT_TRANSPARENT: bool = get(g:, 'spacemacs_theme_transparent', false)

# Spacemacs 仿色板（dark / light）
const PDark = {
  bg: '#292b2e',      ct_bg: 235,
  bg_alt: '#212026',  ct_bg_alt: 234,
  row: '#343e4c',     ct_row: 237,
  gutter: '#8a96a6',  ct_gutter: 246,
  accent: '#9ed6ff',  ct_accent: 153,
  active: '#304d6a',  ct_active: 24,
  fg: '#b2b2b2',      ct_fg: 249,
  fg_alt: '#dfdfdf',  ct_fg_alt: 252,
  sel: '#444155',     ct_sel: 238,
  comment: '#97a7b2', ct_comment: 248,
  red: '#ff6c6b',     ct_red: 203,
  orange: '#da8548',  ct_orange: 173,
  yellow: '#ecbe7b',  ct_yellow: 179,
  green: '#98be65',   ct_green: 107,
  cyan: '#46d9ff',    ct_cyan: 81,
  blue: '#51afef',    ct_blue: 111,
  violet: '#c678dd',  ct_violet: 176,
  magenta: '#a9a1e1', ct_magenta: 146,
  border: '#3f444a',  ct_border: 238,
  shadow: '#1c1f24',  ct_shadow: 234,
}

const PLight = {
  bg: '#fbf8ef',      ct_bg: 230,
  bg_alt: '#f2efe9',  ct_bg_alt: 224,
  row: '#e4edf5',     ct_row: 254,
  gutter: '#776c7d',  ct_gutter: 243,
  accent: '#164f80',  ct_accent: 24,
  active: '#cce3f8',  ct_active: 153,
  fg: '#655370',      ct_fg: 60,
  fg_alt: '#4a4a4a',  ct_fg_alt: 242,
  sel: '#d3d3d3',     ct_sel: 188,
  comment: '#71627c', ct_comment: 96,
  red: '#bb3034',     ct_red: 124,
  orange: '#a34800',  ct_orange: 130,
  yellow: '#825c09',  ct_yellow: 94,
  green: '#426b15',   ct_green: 64,
  cyan: '#076c76',    ct_cyan: 23,
  blue: '#245fa2',    ct_blue: 25,
  violet: '#864290',  ct_violet: 90,
  magenta: '#a0a1c2', ct_magenta: 146,
  border: '#e8e4df',  ct_border: 188,
  shadow: '#e6e3dc',  ct_shadow: 188,
}

# Keep the shell palette intact. On the GUI surface use quieter foregrounds
# for identifiers and numbers, with one background across the editor edges.
const NATIVE = exists('*g:VimrcNativeIde') && g:VimrcNativeIde()
  && get(g:, 'jvide_native_palette', true)
const TERMINAL = exists('*g:VimrcLocalTerminal') && g:VimrcLocalTerminal()
const P = extend(copy(mode ==# 'dark' ? PDark : PLight), !NATIVE ? {} : mode ==# 'dark' ? {
  bg: '#121720', bg_alt: '#1b2330', row: '#202e40', gutter: '#78889e',
  accent: '#94c8ff', active: '#294568', fg: '#c7d3e3', fg_alt: '#e0e9f6',
  sel: '#314762', comment: '#8b9db4', border: '#2d394a', shadow: '#10151d',
  red: '#ff8790', orange: '#f2a880', yellow: '#eac07e', green: '#a6d6a0',
  cyan: '#73d7cc', blue: '#86bdfb', violet: '#c4a4fa', magenta: '#d7a5fa',
} : {
  bg: '#fafbfd', bg_alt: '#edf1f7', row: '#e7f0fc', gutter: '#65758a',
  accent: '#195a9d', active: '#d3e5fb', fg: '#364257', fg_alt: '#14243c',
  sel: '#cbdef6', comment: '#5c6d84', border: '#dce3ec', shadow: '#e3eaf2',
  red: '#bb3034', orange: '#9f4719', yellow: '#855800', green: '#346c42',
  cyan: '#01726f', blue: '#1d5ca7', violet: '#7841a6', magenta: '#93429e',
})

def HL(group: string, fg: string, bg: string, opts: dict<any>)
  var cmd = 'highlight ' .. group
  if fg != ''     | cmd ..= ' guifg=' .. fg            | endif
  if bg != ''     | cmd ..= ' guibg=' .. bg            | endif
  if has_key(opts, 'ctermfg') | cmd ..= ' ctermfg=' .. string(opts.ctermfg) | endif
  if has_key(opts, 'ctermbg') | cmd ..= ' ctermbg=' .. opts.ctermbg | endif

  var attrs = []
  if get(opts, 'bold', false)      | add(attrs, 'bold')      | endif
  if get(opts, 'italic', false)    | add(attrs, 'italic')    | endif
  if get(opts, 'underline', false) | add(attrs, 'underline') | endif
  if get(opts, 'undercurl', false) | add(attrs, 'undercurl') | endif
  # :highlight merges omitted attributes with Vim's built-ins. In particular,
  # CursorLine and TabLine otherwise inherit a terminal underline.
  var astr = empty(attrs) ? 'NONE' : join(attrs, ',')
  cmd ..= ' gui=' .. astr .. ' cterm=' .. astr .. ' term=' .. astr
  if has_key(opts, 'sp')           | cmd ..= ' guisp=' .. opts.sp | endif
  execute cmd
enddef

def Link(from: string, to: string)
  execute 'highlight! link ' .. from .. ' ' .. to
enddef

# 基础组
if OPT_TRANSPARENT
  HL('Normal', P.fg, 'NONE', {ctermfg: P.ct_fg, ctermbg: 'NONE'})
else
  HL('Normal', P.fg, P.bg, {ctermfg: P.ct_fg, ctermbg: P.ct_bg})
endif
HL('NonText', P.comment, 'NONE', {ctermfg: P.ct_comment})
HL('SpecialKey', P.comment, 'NONE', {ctermfg: P.ct_comment})
HL('Conceal', P.comment, 'NONE', {ctermfg: P.ct_comment})
HL('Whitespace', P.border, 'NONE', {ctermfg: P.ct_border})

HL('Comment', P.comment, 'NONE', {ctermfg: P.ct_comment, italic: OPT_ITALIC})
HL('Constant', P.orange, 'NONE', {ctermfg: P.ct_orange})
HL('String', P.green, 'NONE', {ctermfg: P.ct_green})
HL('Character', P.green, 'NONE', {ctermfg: P.ct_green})
HL('Number', P.yellow, 'NONE', {ctermfg: P.ct_yellow})
HL('Boolean', P.yellow, 'NONE', {ctermfg: P.ct_yellow})
HL('Float', P.yellow, 'NONE', {ctermfg: P.ct_yellow})

HL('Identifier', NATIVE ? P.fg : P.cyan, 'NONE', {ctermfg: NATIVE ? P.ct_fg : P.ct_cyan})
HL('Function', P.blue, 'NONE', {ctermfg: P.ct_blue, bold: OPT_BOLD})

HL('Statement', P.violet, 'NONE', {ctermfg: P.ct_violet})
HL('Conditional', P.violet, 'NONE', {ctermfg: P.ct_violet})
HL('Repeat', P.violet, 'NONE', {ctermfg: P.ct_violet})
HL('Label', P.violet, 'NONE', {ctermfg: P.ct_violet})
HL('Operator', P.fg, 'NONE', {ctermfg: P.ct_fg})
HL('Keyword', P.violet, 'NONE', {ctermfg: P.ct_violet, bold: OPT_BOLD})
HL('Exception', P.red, 'NONE', {ctermfg: P.ct_red})

HL('PreProc', P.orange, 'NONE', {ctermfg: P.ct_orange})
HL('Include', P.orange, 'NONE', {ctermfg: P.ct_orange})
HL('Define', P.orange, 'NONE', {ctermfg: P.ct_orange})
HL('Macro', P.orange, 'NONE', {ctermfg: P.ct_orange})
HL('PreCondit', P.orange, 'NONE', {ctermfg: P.ct_orange})

HL('Type', P.green, 'NONE', {ctermfg: P.ct_green})
HL('StorageClass', P.green, 'NONE', {ctermfg: P.ct_green})
HL('Structure', P.green, 'NONE', {ctermfg: P.ct_green})
HL('Typedef', P.green, 'NONE', {ctermfg: P.ct_green})

HL('Special', P.cyan, 'NONE', {ctermfg: P.ct_cyan})
HL('Delimiter', P.fg_alt, 'NONE', {ctermfg: P.ct_fg_alt})
HL('Underlined', P.blue, 'NONE', {ctermfg: P.ct_blue, underline: true})
HL('Ignore', P.border, 'NONE', {ctermfg: P.ct_border})
HL('Error', P.bg, P.red, {ctermfg: P.ct_bg, ctermbg: P.ct_red, bold: OPT_BOLD})
HL('Todo', P.yellow, 'NONE', {ctermfg: P.ct_yellow, bold: OPT_BOLD})

# UI
HL('JVideNormalCursor', P.bg, P.accent, {})
HL('JVideInsertCursor', P.bg, P.cyan, {})
HL('JVideReplaceCursor', P.bg, P.red, {})
HL('JVideVisualCursor', P.bg, P.magenta, {})
HL('JVideIndentGuide', P.border, 'NONE', {})
HL('JVideActiveGuide', mode ==# 'dark' ? '#628db2' : '#7694ad', 'NONE', {})
HL('CursorLine', 'NONE', P.row, {ctermbg: P.ct_row})
HL('CursorColumn', 'NONE', P.bg_alt, {ctermbg: P.ct_bg_alt})
HL('ColorColumn', 'NONE', P.bg_alt, {ctermbg: P.ct_bg_alt})

HL('LineNr', P.gutter, 'NONE', {ctermfg: P.ct_gutter})
HL('CursorLineNr', P.accent, P.row, {ctermfg: P.ct_accent, ctermbg: P.ct_row, bold: OPT_BOLD})
HL('CursorLineSign', P.fg, P.row, {ctermfg: P.ct_fg, ctermbg: P.ct_row})
HL('CursorLineFold', P.blue, P.row, {ctermfg: P.ct_blue, ctermbg: P.ct_row})
# The open file stays identifiable as the tree cursor moves to another row.
HL('SimpleTreeActiveFile', P.accent, 'NONE', {ctermfg: P.ct_accent, bold: OPT_BOLD})
HL('SignColumn', P.fg, 'NONE', {ctermfg: P.ct_fg})
HL('FoldColumn', P.blue, 'NONE', {ctermfg: P.ct_blue})
HL('Folded', P.comment, P.bg_alt, {ctermfg: P.ct_comment, ctermbg: P.ct_bg_alt})

# 分割线：Neovim 用 WinSeparator，否则 VertSplit
if has('nvim')
  HL('WinSeparator', P.border, 'NONE', {ctermfg: P.ct_border})
else
  HL('VertSplit', P.border, 'NONE', {ctermfg: P.ct_border})
endif

HL('StatusLine', P.fg, P.bg_alt, {ctermfg: P.ct_fg, ctermbg: P.ct_bg_alt, bold: OPT_BOLD})
HL('StatusLineNC', P.fg, P.bg_alt, {ctermfg: P.ct_fg, ctermbg: P.ct_bg_alt})
HL('SimpleLineInactive', P.gutter, P.bg_alt, {ctermfg: P.ct_gutter, ctermbg: P.ct_bg_alt})

HL('Visual', 'NONE', P.sel, {ctermbg: P.ct_sel})
HL('MatchParen', P.bg, P.yellow, {ctermfg: P.ct_bg, ctermbg: P.ct_yellow, bold: OPT_BOLD})

HL('Pmenu', P.fg, P.bg_alt, {ctermfg: P.ct_fg, ctermbg: P.ct_bg_alt})
if NATIVE
  HL('PmenuSel', P.fg_alt, P.active, {ctermfg: P.ct_fg_alt, ctermbg: P.ct_active, bold: OPT_BOLD})
  # Completion runs keep Vim's exact columns. Match spans vary by Vim version.
  highlight! link PmenuMatch Pmenu
  highlight! link PmenuMatchSel PmenuSel
  HL('PmenuKind', P.cyan, P.bg_alt, {ctermfg: P.ct_cyan, ctermbg: P.ct_bg_alt})
  HL('PmenuKindSel', P.cyan, P.active, {ctermfg: P.ct_cyan, ctermbg: P.ct_active})
  HL('PmenuExtra', P.comment, P.bg_alt, {ctermfg: P.ct_comment, ctermbg: P.ct_bg_alt})
  HL('PmenuExtraSel', P.accent, P.active, {ctermfg: P.ct_accent, ctermbg: P.ct_active})
  HL('SimpleCCActiveParameter', P.accent, P.active, {bold: OPT_BOLD})
else
  HL('PmenuSel', P.bg, P.blue, {ctermfg: P.ct_bg, ctermbg: P.ct_blue, bold: OPT_BOLD})
endif
if TERMINAL
  # Match the selected file tab. Vim's default popup selection can have
  # very little contrast against the light menu background.
  HL('PopupSelected', P.accent, P.active, {ctermfg: P.ct_accent, ctermbg: P.ct_active, bold: OPT_BOLD})
  HL('SimpleTerminalTitle', P.blue, P.bg_alt, {ctermfg: P.ct_blue, ctermbg: P.ct_bg_alt, bold: OPT_BOLD})
  HL('SimpleTerminalBorder', P.gutter, P.bg_alt, {ctermfg: P.ct_gutter, ctermbg: P.ct_bg_alt})
  if !exists('g:simpletree_dir_guifg') && !exists('g:simpletree_dir_ctermfg')
    Link('SimpleTreeDirColor', 'Directory')
  endif
  # Finder defaults target a dark canvas. Use this palette's syntax
  # colors for matches and keep source text legible in the preview.
  if get(g:, 'simplefinder_terminal_ui', false)
    for [name, group] in items({Title: 'Title', Prompt: 'Title', Border: 'Directory',
        Cursor: 'Directory', Sep: 'LineNr', Status: 'Comment', Path: 'Identifier',
        Lnum: 'Number', Flag: 'Keyword', Selected: 'PopupSelected',
        PreviewLine: 'CursorLine', Error: 'Exception'})
      Link('SFinder' .. name, group)
    endfor
    HL('SFinderMatch', P.orange, 'NONE', {ctermfg: P.ct_orange, bold: OPT_BOLD})
    HL('SFinderMarked', P.green, 'NONE', {ctermfg: P.ct_green, bold: OPT_BOLD})
  endif
endif
HL('PmenuSbar', 'NONE', P.border, {ctermbg: P.ct_border})
HL('PmenuThumb', 'NONE', P.sel, {ctermbg: P.ct_sel})

HL('Search', P.bg, P.yellow, {ctermfg: P.ct_bg, ctermbg: P.ct_yellow, bold: OPT_BOLD})
HL('IncSearch', P.bg, P.orange, {ctermfg: P.ct_bg, ctermbg: P.ct_orange, bold: OPT_BOLD})

HL('Directory', P.blue, 'NONE', {ctermfg: P.ct_blue})
HL('Title', P.blue, 'NONE', {ctermfg: P.ct_blue, bold: OPT_BOLD})
HL('ErrorMsg', P.bg, P.red, {ctermfg: P.ct_bg, ctermbg: P.ct_red, bold: OPT_BOLD})
HL('WarningMsg', P.orange, 'NONE', {ctermfg: P.ct_orange})
HL('MoreMsg', P.green, 'NONE', {ctermfg: P.ct_green})
HL('ModeMsg', P.fg, 'NONE', {ctermfg: P.ct_fg})
HL('Question', P.green, 'NONE', {ctermfg: P.ct_green})

# Float
HL('NormalFloat', P.fg, P.bg_alt, {ctermfg: P.ct_fg, ctermbg: P.ct_bg_alt})
HL('FloatBorder', P.border, P.bg_alt, {ctermfg: P.ct_border, ctermbg: P.ct_bg_alt})

# Diff
HL('DiffAdd', P.green, P.bg_alt, {ctermfg: P.ct_green, ctermbg: P.ct_bg_alt})
HL('DiffChange', P.blue, P.bg_alt, {ctermfg: P.ct_blue, ctermbg: P.ct_bg_alt})
HL('DiffDelete', P.red, P.bg_alt, {ctermfg: P.ct_red, ctermbg: P.ct_bg_alt})
HL('DiffText', P.orange, P.bg_alt, {ctermfg: P.ct_orange, ctermbg: P.ct_bg_alt, bold: OPT_BOLD})

# Diagnostics / LSP（Neovim）
HL('DiagnosticError', P.red, 'NONE', {ctermfg: P.ct_red, undercurl: true, sp: P.red})
HL('DiagnosticWarn', P.orange, 'NONE', {ctermfg: P.ct_orange, undercurl: true, sp: P.orange})
HL('DiagnosticInfo', P.blue, 'NONE', {ctermfg: P.ct_blue, undercurl: true, sp: P.blue})
HL('DiagnosticHint', P.cyan, 'NONE', {ctermfg: P.ct_cyan, undercurl: true, sp: P.cyan})
HL('DiagnosticOk', P.green, 'NONE', {ctermfg: P.ct_green})

HL('DiagnosticUnderlineError', 'NONE', 'NONE', {undercurl: true, sp: P.red})
HL('DiagnosticUnderlineWarn', 'NONE', 'NONE', {undercurl: true, sp: P.orange})
HL('DiagnosticUnderlineInfo', 'NONE', 'NONE', {undercurl: true, sp: P.blue})
HL('DiagnosticUnderlineHint', 'NONE', 'NONE', {undercurl: true, sp: P.cyan})

# GitSigns（如安装 gitsigns）
HL('GitSignsAdd', P.green, 'NONE', {ctermfg: P.ct_green})
HL('GitSignsChange', P.blue, 'NONE', {ctermfg: P.ct_blue})
HL('GitSignsDelete', P.red, 'NONE', {ctermfg: P.ct_red})

# Tabline
HL('TabLine', P.fg, P.bg_alt, {ctermfg: P.ct_fg, ctermbg: P.ct_bg_alt})
HL('TabLineSel', P.accent, P.active, {ctermfg: P.ct_accent, ctermbg: P.ct_active, bold: OPT_BOLD})
HL('TabLineFill', P.comment, P.bg_alt, {ctermfg: P.ct_comment, ctermbg: P.ct_bg_alt})
HL('SimpleTablinePickHint', P.bg, P.yellow, {ctermfg: P.ct_bg, ctermbg: P.ct_yellow, bold: OPT_BOLD})

# SimpleLine uses the same mode colors as the caret. Keep position, filename
# and diagnostics on a continuous strip, including when the split is narrow.
if NATIVE
  for [name, color] in items({Normal: P.accent, Insert: P.cyan, Visual: P.magenta,
      Replace: P.red, Command: P.yellow, Terminal: P.green})
    HL('SimpleLine' .. name, P.bg, color, {bold: OPT_BOLD})
    HL('SimpleLine' .. name .. 'Sep', color, P.bg_alt, {})
  endfor
  for [name, color] in items({Mid: P.fg, Right: P.comment, Pos: P.accent, LSP: P.cyan,
      Git: P.yellow, Hunks: P.green, Search: P.green, Remote: P.magenta,
      DiagError: P.red, DiagWarn: P.yellow})
    HL('SimpleLine' .. name, color, P.bg_alt, {})
  endfor
  for name in ['MidSep', 'RightSep', 'PosSep']
    HL('SimpleLine' .. name, P.bg_alt, P.bg, {})
  endfor
elseif TERMINAL && get(g:, 'simpleline_terminal_ui', false)
  # The compact terminal strip has no powerline glyphs. Keep the source
  # path and position on one surface and reserve solid fills for modes.
  for [name, key] in items({Normal: 'accent', Insert: 'green', Visual: 'violet',
      Replace: 'red', Command: 'yellow', Terminal: 'cyan', Rec: 'red'})
    var color = P['ct_' .. key]
    HL('SimpleLine' .. name, P.bg, P[key], {ctermfg: P.ct_bg, ctermbg: color, bold: OPT_BOLD})
    HL('SimpleLine' .. name .. 'Sep', P[key], P.bg_alt, {ctermfg: color, ctermbg: P.ct_bg_alt})
  endfor
  for [name, key] in items({Mid: 'fg', Right: 'comment', Pos: 'accent', LSP: 'cyan',
      Git: 'yellow', Hunks: 'green', Search: 'green', Remote: 'violet',
      DiagError: 'red', DiagWarn: 'orange'})
    HL('SimpleLine' .. name, P[key], P.bg_alt, {ctermfg: P['ct_' .. key], ctermbg: P.ct_bg_alt})
  endfor
  for name in ['MidSep', 'RightSep', 'PosSep']
    HL('SimpleLine' .. name, P.bg_alt, P.bg, {ctermfg: P.ct_bg_alt, ctermbg: P.ct_bg})
  endfor
endif

# Treesitter（Neovim）
if has('nvim')
  Link('@comment', 'Comment')
  Link('@constant', 'Constant')
  Link('@string', 'String')
  Link('@character', 'Character')
  Link('@number', 'Number')
  Link('@boolean', 'Boolean')
  Link('@float', 'Float')
  Link('@variable', 'Identifier')
  Link('@field', 'Identifier')
  Link('@function', 'Function')
  Link('@method', 'Function')
  Link('@keyword', 'Keyword')
  Link('@operator', 'Operator')
  Link('@type', 'Type')
  Link('@type.builtin', 'Type')
  Link('@punctuation.delimiter', 'Delimiter')
  Link('@punctuation.bracket', 'Delimiter')
  Link('@tag', 'Special')
endif
