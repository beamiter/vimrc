vim9script

if exists('g:loaded_simplecomment')
  finish
endif
g:loaded_simplecomment = 1

if v:version < 901
  echohl WarningMsg
  echomsg '[SimpleComment] Vim 9.1 or newer is required.'
  echohl None
  finish
endif

g:simplecomment_default_mappings = get(g:, 'simplecomment_default_mappings', 1)

def DefaultMappings(): bool
  var configured: any = g:simplecomment_default_mappings
  if type(configured) == v:t_bool
    return configured
  endif
  return type(configured) == v:t_number ? configured != 0 : true
enddef

command! -range SimpleCommentToggle simplecomment#Toggle(<line1>, <line2>)
command! -range -bang SimpleCommentAdd simplecomment#Change(<range> > 0 ? <line1> : 0, <line2>, 'add', '<bang>' ==# '!')
command! -range -bang SimpleCommentRemove simplecomment#Change(<range> > 0 ? <line1> : 0, <line2>, 'remove', '<bang>' ==# '!')
command! SimpleCommentSelections simplecomment#ToggleSelections()
command! SimpleCommentHealth simplecomment#Health()

nnoremap <silent> <Plug>(simplecomment-toggle-line) <ScriptCmd>simplecomment#Toggle(line('.'), line('.') + v:count1 - 1)<CR>
nnoremap <silent> <Plug>(simplecomment-add) <ScriptCmd>simplecomment#Change(line('.'), line('.') + v:count1 - 1, 'add')<CR>
nnoremap <silent> <Plug>(simplecomment-remove) <ScriptCmd>simplecomment#Change(line('.'), line('.') + v:count1 - 1, 'remove')<CR>
xnoremap <silent> <Plug>(simplecomment-add) <Esc><ScriptCmd>simplecomment#Change(line("'<"), line("'>"), 'add')<CR>
xnoremap <silent> <Plug>(simplecomment-remove) <Esc><ScriptCmd>simplecomment#Change(line("'<"), line("'>"), 'remove')<CR>
nnoremap <silent> <Plug>(simplecomment-selections) <ScriptCmd>simplecomment#ToggleSelections()<CR>
nnoremap <silent> <Plug>(simplecomment-operator) <ScriptCmd>simplecomment#Operator()<CR>
# <ScriptCmd> deliberately preserves Visual mode, so '< and '> still name the
# previous selection while it runs.  Leave Visual mode first: that commits the
# current range to the marks Visual() reads and returns the user to Normal mode
# after the toggle, like a regular Visual operator.
xnoremap <silent> <Plug>(simplecomment-toggle) <Esc><ScriptCmd>simplecomment#Visual()<CR>

nnoremap <silent> <Plug>(simplecomment-block) <ScriptCmd>simplecomment#Block()<CR>
onoremap <silent> <Plug>(simplecomment-block) <ScriptCmd>simplecomment#Block()<CR>

# Defaults never replace a mapping owned by the user.  plugin/ files load after
# vimrc, so an unconditional `nmap gc` silently took over a `gc` the user had
# bound there -- and whether the plugin or the user won depended only on where
# the user had written their mapping, which is not a rule anyone can follow.
# maparg() answers "is this key still free"; hasmapto() answers "has the user
# already routed this <Plug> target somewhere of their own", in which case they
# do not also want the default key taken.
if DefaultMappings()
  if maparg('gc', 'o') ==# '' && !hasmapto('<Plug>(simplecomment-block)', 'o')
    omap gc <Plug>(simplecomment-block)
  endif
  if maparg('gc', 'n') ==# '' && !hasmapto('<Plug>(simplecomment-operator)', 'n')
    nmap gc <Plug>(simplecomment-operator)
  endif
  if maparg('gcc', 'n') ==# '' && !hasmapto('<Plug>(simplecomment-toggle-line)', 'n')
    nmap gcc <Plug>(simplecomment-toggle-line)
  endif
  if maparg('gc', 'x') ==# '' && !hasmapto('<Plug>(simplecomment-toggle)', 'x')
    xmap gc <Plug>(simplecomment-toggle)
  endif
endif
