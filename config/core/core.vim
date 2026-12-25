vim9script

var C = g:vimrc_context

# ============================================================================
# 核心选项
# ============================================================================
# Reapplying this even when already off resets settings from ~/.vimrc.before
# (including noesckeys, which disables focus reporting).
if &compatible
  set nocompatible
endif

# The GTK pane can resize its PTY between startup and the first paint.
# A startup scroll region ending at the old bottom row can leave file text
# behind the tabline and split separators. Defer this optimization for the
# first layout, then give Vim its normal scroll-region capability back.
if !v:vim_did_enter && g:VimrcNativeIde() && index(['Forge', 'Anvil'], g:VimrcTerminalHost()) >= 0
    && !empty(&t_cs)
  var startup_scroll_region = &t_cs
  &t_cs = ''
  def RestoreScrollRegion()
    if empty(&t_cs)
      &t_cs = startup_scroll_region
    endif
  enddef
  augroup vimrc_native_first_grid
    autocmd!
    autocmd VimEnter * ++once call RestoreScrollRegion()
  augroup END
endif
set encoding=utf-8
set fileencodings=ucs-bom,utf-8,utf-16,gb18030,gbk,latin1
set nolangremap
# Nerd Font glyphs are single-cell; double-width cells misalign icons.
set ambiwidth=single
set noexrc
set nomodeline

set autoindent
set smartindent
set smarttab
set shiftround
set expandtab
set shiftwidth=4
set softtabstop=4
set tabstop=4
set backspace=indent,eol,start

set hidden
set autoread
set confirm
set noautochdir
set fixendofline
set fileformats=unix,dos,mac

set number
set relativenumber
set cursorline
set scrolloff=5
set sidescrolloff=5
if !g:VimrcNativeIde()
  set wrap
endif
set display=lastline
set laststatus=2
# Preserve SimpleLine's current one-file layout on :JVideReload.
if &g:tabline !=# '%!simpleline#Tabline()'
  set showtabline=2
endif
set showmode
set cmdheight=1
set pumheight=12
set pumwidth=20
set ruler
if exists('+signcolumn')
  if !g:VimrcNativeIde()
    try
      &signcolumn = 'auto:2'
    catch
      set signcolumn=yes
    endtry
  endif
endif
set mouse=a
set virtualedit=block

set ignorecase
set smartcase
set incsearch
set hlsearch
set infercase
set magic
set showmatch

set wildmenu
set wildmode=longest:full,full
set wildoptions=pum,fuzzy
set wildignorecase
# Assign then append so a reload cannot grow this list.
set wildignore=*.o,*.obj,*.pyc,*.pyo,*.class,*.cache
set wildignore+=*/.git/*,*/.hg/*,*/.svn/*
set wildignore+=*/node_modules/*,*/target/*,*/dist/*,*/build/*
set wildignore+=*/.venv/*,*/venv/*,*/__pycache__/*
set completeopt=menuone,noselect,popup
set complete-=i

set splitbelow
set splitright
# Resizing a terminal or opening the tree can reflow wrapped text. Keeping
# the screen row fixed would move the editing cursor to a different line.
if g:VimrcNativeIde() || !empty(g:VimrcTerminalHost())
  set splitkeep=cursor
else
  set splitkeep=screen
endif
# newtab made :cnext / grep results jump into extra tab pages.
set switchbuf=useopen,usetab
set jumpoptions=stack
if exists('+cdhome')
  set cdhome
endif

set timeout
set timeoutlen=450
set ttimeout
set ttimeoutlen=50
set updatetime=300
set redrawtime=1500
set synmaxcol=500
set history=2000
set belloff=all
set smoothscroll

set sessionoptions=buffers,curdir,folds,help,localoptions,tabpages,winsize,winpos
set viewoptions=cursor,folds,slash,unix
if stridx(&backupskip, '/tmp/*') < 0
  set backupskip+=/tmp/*,$TMPDIR/*,$TMP/*,$TEMP/*
endif
set undolevels=5000
set nrformats-=octal
set shortmess+=Ic
&fillchars = "vert:│,fold:·,eob: "

# 折叠行读起来像它隐藏的代码：首行保留原缩进，后面附上折叠行数。原生 GUI
# 终端用同一字体与 Folded 配色直接绘制这一行（render protocol 8）。
# 在 .vimrc.before 里设 g:vimrc_foldtext = false 可保留 Vim 默认样式。
def g:VimrcFoldText(): string
  var text = trim(getline(v:foldstart), " \t", 1)
  var markers = split(&foldmarker, ',')
  if &foldmethod ==# 'marker' && !empty(markers) && !empty(markers[0])
    text = substitute(text, '\V' .. escape(markers[0], '\') .. '\d\*', '', 'g')
  endif
  text = substitute(trim(text, " \t", 2), '\t', ' ', 'g')
  var count = v:foldend - v:foldstart + 1
  return repeat(' ', indent(v:foldstart)) .. text
    .. (empty(text) ? '' : ' ') .. '⋯ ' .. count .. (count == 1 ? ' line ' : ' lines ')
enddef
if get(g:, 'vimrc_foldtext', true)
  set foldtext=g:VimrcFoldText()
endif
set listchars=tab:»·,trail:·,extends:»,precedes:«,nbsp:␣
silent! packadd matchit

def EnsureOptionFlag(option_name: string, flag: string)
  var current = eval('&' .. option_name)
  if stridx(',' .. current .. ',', ',' .. flag .. ',') >= 0
    return
  endif
  try
    execute 'set ' .. option_name .. '+=' .. flag
  catch
  endtry
enddef

EnsureOptionFlag('diffopt', 'algorithm:histogram')
EnsureOptionFlag('diffopt', 'indent-heuristic')
EnsureOptionFlag('diffopt', 'linematch:60')

if exists('+termguicolors')
  set termguicolors
endif

if has('unnamedplus') && stridx(',' .. &clipboard .. ',', ',unnamedplus,') < 0
  set clipboard^=unnamedplus
endif

if has('gui_running')
  set guioptions=
  set guifont=SauceCodePro\ Nerd\ Font\ Regular\ 11.5
  set guifontwide=Sans\ Regular\ 11.5
endif

# 所有恢复数据都进入权限受控的 XDG state 目录，不污染项目目录。
for dir in [
  C.state_home,
  C.vim_state,
  C.undo_dir,
  C.swap_dir,
  C.backup_dir,
  C.session_dir,
]
  if !isdirectory(dir)
    try
      mkdir(dir, 'p', 0o700)
    catch
      g:VimrcWarn('无法创建状态目录: ' .. dir)
    endtry
  endif
endfor

# Fail closed when the state root is unavailable: never fall back to creating
# swap or backup files beside source files.
set noundofile
set noswapfile
set nobackup
set nowritebackup
# These options parse a directory list even when assigned through &option.
# Escape commas/backslashes; interior spaces are already literal in these
# comma-separated options and must not gain an extra backslash.
if isdirectory(C.undo_dir) && filewritable(C.undo_dir) == 2
  &undodir = escape(C.undo_dir, ',\') .. '//'
  set undofile
endif
if isdirectory(C.swap_dir) && filewritable(C.swap_dir) == 2
  &directory = escape(C.swap_dir, ',\') .. '//'
  set swapfile
endif
if isdirectory(C.backup_dir) && filewritable(C.backup_dir) == 2
  &backupdir = escape(C.backup_dir, ',\') .. '//'
  set writebackup
endif

# Respect an explicit `vim -i NONE` or another user path, while allowing this
# module's own fail-closed NONE to recover on a later source.
var viminfo_was_managed = get(g:, 'vimrc_viminfo_is_managed', 0) == 1
var viminfo_was_overridden = viminfo_was_managed
      \ ? &viminfofile !=# get(g:, 'vimrc_managed_viminfofile', '')
      \ : !empty(&viminfofile)
if !viminfo_was_overridden
  var viminfo_path = C.vim_state .. '/viminfo'
  if isdirectory(C.vim_state)
        \ && filewritable(C.vim_state) == 2
        \ && (getftype(viminfo_path) ==# '' || filewritable(viminfo_path) == 1)
    &viminfofile = viminfo_path
  else
    &viminfofile = 'NONE'
  endif
  g:vimrc_managed_viminfofile = &viminfofile
  g:vimrc_viminfo_is_managed = 1
else
  g:vimrc_viminfo_is_managed = 0
endif

if executable('rg')
  &grepprg = 'rg --vimgrep --smart-case --hidden'
        .. ' --glob ' .. shellescape('!.git/*')
        .. ' --glob ' .. shellescape('!.hg/*')
        .. ' --glob ' .. shellescape('!node_modules/*')
        .. ' --glob ' .. shellescape('!target/*')
  &grepformat = '%f:%l:%c:%m'
endif
