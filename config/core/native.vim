vim9script

const plain_tty = !v:vim_did_enter && g:VimrcDirectTerminal()

# Vim does not infer xterm mouse reporting from the shared jterm entry.
# Retain its terminfo and key protocol, including bracketed paste.
if plain_tty && &term ==# 'jterm-256color' && has('mouse_sgr') && empty(&ttymouse)
    && !empty(&mouse) && get(g:, 'jvide_terminal_mouse', true)
  set ttymouse=sgr
endif

if plain_tty && has('timers') && has('mouse_sgr')
    && (&term ==# 'jterm-256color' || &term =~# '^xterm\%(-.*\)\?$')
  if has('reltime') && has('float')
    execute 'source ' .. fnameescape(g:jvide_root .. '/config/core/terminal_scroll.vim')
  endif
  execute 'source ' .. fnameescape(g:jvide_root .. '/config/core/terminal_drag.vim')
endif

# Keep personal cursor settings, including an intentionally empty value.
if exists('+guicursor') && get(g:, 'jvide_mode_cursor', true)
    && (&guicursor ==# 'n-v-c:block,o:hor50,i-ci:hor15,r-cr:hor30,sm:block'
    || &guicursor ==# 'n-v-c:block-Cursor/lCursor,ve:ver35-Cursor,o:hor50-Cursor,i-ci:ver25-Cursor/lCursor,r-cr:hor20-Cursor/lCursor,sm:block-Cursor-blinkwait175-blinkoff150-blinkon175')
  if g:VimrcNativeIde()
    # The bridge samples Vim's own mode and highlights.
    &guicursor = 'n-c:block-JVideNormalCursor-blinkon0,v:block-JVideVisualCursor-blinkon0,'
      .. 'o:hor50-JVideNormalCursor,i-ci:ver22-JVideInsertCursor-blinkwait700-blinkon550-blinkoff350,'
      .. 'r-cr:hor22-JVideReplaceCursor,sm:block-JVideNormalCursor'
  elseif plain_tty && (&term ==# 'jterm-256color' || &term =~# '^xterm\%(-.*\)\?$')
      && has('cursorshape') && empty(&t_SI) && empty(&t_SR) && empty(&t_EI)
      && stridx(&t_ti, "\e[?1049h") >= 0 && stridx(&t_te, "\e[?1049l") >= 0
      && (&t_ti .. &t_te .. &t_TI .. &t_TE) !~# '\e\[\d* q'
    # The five hosts save the primary cursor when entering the alternate
    # screen. Set the block *after* that switch, also on return from :!.
    # Leave t_te and keyboard protocol codes alone so the restored shell
    # cursor is never overwritten. No terminal queries or ModeChanged hooks.
    &t_EI = "\e[2 q"
    &t_SI = "\e[5 q"
    &t_SR = "\e[4 q"
    &t_ti ..= &t_EI
  endif
endif

if plain_tty && get(g:, 'jvide_terminal_title', $JTERM_JVIDE_TUI ==# 'title-v1')
    && has('unix') && exists('*echoraw') && exists('+t_ST')
    && (&term ==# 'jterm-256color' || &term =~# '^xterm\%(-.*\)\?$')
  execute 'source ' .. fnameescape(g:jvide_root .. '/config/core/terminal_title.vim')
endif

def PaintDefaults()
  if &background ==# 'dark'
    highlight default JVideIndentGuide guifg=#434953
    highlight default JVideActiveGuide guifg=#7097ba
  else
    highlight default JVideIndentGuide guifg=#e1dfe0
    highlight default JVideActiveGuide guifg=#7694ad
  endif
  if !get(g:, 'jvide_mode_cursor', true)
    return
  endif
  for group in ['JVideNormalCursor', 'JVideVisualCursor', 'JVideInsertCursor', 'JVideReplaceCursor']
    execute 'highlight default ' .. group .. ' guifg=bg guibg=fg'
  endfor
enddef

augroup jvide_native_cursor
  autocmd!
  if g:VimrcNativeIde()
    autocmd ColorScheme * call PaintDefaults()
    PaintDefaults()
  endif
augroup END

# Called only for a supported native split, in its own Vim context. Each
# entry is a sampled line number or zero for a display row that must stay
# untouched (fold, wrap continuation or virtual text). Never scan hidden
# lines, insert characters or create matches that might intercept a click.
def g:JVideIndentGuides(lines: list<number>, top: number, active: bool,
    left: number, start: number, width: number): list<dict<any>>
  if !get(b:, 'jvide_indent_guides', get(g:, 'jvide_indent_guides', true))
      || get(b:, 'vimrc_large_file', false) || !empty(&buftype) || &diff || &list
      || empty(&filetype) || index(['markdown', 'org', 'text', 'gitcommit', 'startify'], &filetype) >= 0
      || len(lines) > 216
    return []
  endif
  var step = max([1, shiftwidth()])
  var depths: list<number> = []
  var focus = -1
  var previous = 0
  var blanks = 0
  for [row, lnum] in items(lines)
    if active && lnum == line('.')
      focus = row
    endif
    if lnum > 0 && empty(getline(lnum))
      blanks += 1
      continue
    endif
    var depth = lnum > 0 ? min([12, indent(lnum) / step]) : 0
    # Only bridge empty lines enclosed by both sides of the same scope.
    if blanks > 0
      extend(depths, repeat([min([previous, depth])], blanks))
      blanks = 0
    endif
    add(depths, depth)
    previous = depth
  endfor

  # Closing a level emits one continuous stroke for that block. Limit the
  # number of strokes even on pathological alternating deep/shallow lines.
  var result: list<dict<any>> = []
  var stack: list<number> = []
  add(depths, 0)
  for [row, depth] in items(depths)
    while len(stack) > depth
      var first = remove(stack, -1)
      var column = len(stack) * step - left
      if column < 0 || column >= width
        continue
      endif
      if len(result) >= 256
        return []
      endif
      var current = first <= focus && focus < row && depths[focus] == len(stack) + 1
      add(result, {row: first - top, rows: row - first, column: start + column, active: current})
    endwhile
    while len(stack) < depth
      add(stack, row)
    endwhile
  endfor
  return result
enddef
