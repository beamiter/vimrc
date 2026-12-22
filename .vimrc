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
