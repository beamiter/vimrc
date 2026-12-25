vim9script

# JVide can be loaded via a symlink at ~/.vimrc or directly with vim -u.
if v:version < 901
  echoerr '[JVide] Vim 9.1 or newer is required'
  finish
endif

g:jvide_root = fnamemodify(resolve(expand('<sfile>:p')), ':h')
g:vimrc_root = g:jvide_root

# The launcher selects this checkout for one editor. Do not force that
# choice into nested tools, git editors or plugin subprocesses.
if !empty($JTERM_VIM9_VIMRC) && resolve($JTERM_VIM9_VIMRC) ==# resolve(expand('<sfile>:p'))
  if $VIMINIT ==# "execute 'source ' . fnameescape($JTERM_VIM9_VIMRC)"
    unlet $VIMINIT
  endif
  unlet $JTERM_VIM9_VIMRC
endif

# The launcher's +command runs after Vim has opened its -O/-o/-p windows.
# A single buffer can appear at several different argument positions. Match
# the window's argument index, never a filename pattern or just the buffer.
def g:JVideOpenLayout(positions: list<list<number>>)
  var visible: dict<bool> = {}
  for win in getwininfo()
    if arglistid(win.winnr, win.tabnr) != 0 || !empty(getbufvar(win.bufnr, '&buftype'))
      continue
    endif
    var index = str2nr(trim(win_execute(win.winid, 'echo argidx()')))
    if index < 0 || index >= len(positions) || index >= argc()
        || fnamemodify(bufname(win.bufnr), ':p') !=# fnamemodify(argv(index), ':p')
      continue
    endif
    visible[string(index)] = true
    var [row, column] = positions[index]
    if row > 0 && column > 0
      win_execute(win.winid, [$'call cursor({row}, {column})', 'normal! zvzz'])
    endif
  endfor
  # Vim silently limits -p to 'tabpagemax' and -o/-O to the screen size.
  # Leave these limits in place and keep the full list available to :next.
  if len(visible) < len(positions)
    g:VimrcWarn($'已显示 {len(visible)}/{len(positions)} 个视图，完整文件列表见 :args')
  endif
enddef

# Apply a structured startup position after restoring the normal Vim marks.
# Ignore inherited or malformed data and never evaluate the supplied filename.
if !empty($JVIDE_OPEN_AT)
  var start = $JVIDE_OPEN_AT
  unlet $JVIDE_OPEN_AT
  def Locate()
    try
      var point: any = json_decode(start)
      if type(point) == v:t_list && len(point) == 3 && type(point[0]) == v:t_string
          && type(point[1]) == v:t_number && type(point[2]) == v:t_number
          && point[1] >= 1 && point[1] <= line('$') && point[2] >= 1 && point[2] <= 2147483647
          && empty(&buftype) && !empty(bufname()) && resolve(expand('%:p')) ==# point[0]
        cursor(point[1], point[2])
        normal! zvzz
      endif
    catch /^Vim/
      # A malformed location must not keep the editor from starting.
    endtry
  enddef
  if !v:vim_did_enter
    autocmd VimEnter * ++once call Locate()
  endif
endif
execute 'source ' .. fnameescape(g:jvide_root .. '/config/init.vim')
