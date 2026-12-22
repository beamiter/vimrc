vim9script

# JVide can be loaded via a symlink at ~/.vimrc or directly with vim -u.
if v:version < 901
  echoerr '[JVide] Vim 9.1 or newer is required'
  finish
endif

g:jvide_root = fnamemodify(resolve(expand('<sfile>:p')), ':h')
g:vimrc_root = g:jvide_root
execute 'source ' .. fnameescape(g:jvide_root .. '/config/init.vim')
