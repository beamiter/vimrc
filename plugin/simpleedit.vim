vim9script

if exists('g:loaded_simpleedit')
  finish
endif
g:loaded_simpleedit = 1

if v:version < 901 || !has('textprop') || !has('timers')
  echohl WarningMsg
  echomsg '[SimpleEdit] Vim 9.1 with +textprop and +timers is required.'
  echohl None
  finish
endif

g:simpleedit_yank_highlight = get(g:, 'simpleedit_yank_highlight', 1)
g:simpleedit_yank_duration = get(g:, 'simpleedit_yank_duration', 220)
g:simpleedit_unicode_filetypes = get(g:, 'simpleedit_unicode_filetypes', ['julia'])

command! -bang -nargs=* -complete=customlist,simpleedit#CompleteUnicodeName SimpleEditUnicode simpleedit#Unicode(<q-args>, '<bang>' ==# '!')
command! SimpleEditUnicodeInfo echomsg simpleedit#UnicodeInfo()
nnoremap <silent> <Plug>(simpleedit-unicode) <Cmd>SimpleEditUnicode<CR>
command! SimpleEditHealth simpleedit#Health()
command! SimpleEditClearYank simpleedit#ClearYank(bufnr())
command! -range -bang -nargs=? SimpleEditMoveUp simpleedit#lines#Shift(-1, false, <range> == 0 ? 0 : <line1>, <line2>, <q-args>, '<bang>' ==# '!')
command! -range -bang -nargs=? SimpleEditMoveDown simpleedit#lines#Shift(1, false, <range> == 0 ? 0 : <line1>, <line2>, <q-args>, '<bang>' ==# '!')
command! -range -bang SimpleEditDuplicateUp simpleedit#lines#Shift(-1, true, <range> == 0 ? 0 : <line1>, <line2>, <q-args>, '<bang>' ==# '!')
command! -range -bang SimpleEditDuplicateDown simpleedit#lines#Shift(1, true, <range> == 0 ? 0 : <line1>, <line2>, <q-args>, '<bang>' ==# '!')

command! -range -nargs=? SimpleEditAlign simpleedit#lines#Align(<range> == 0 ? 0 : <line1>, <line2>, <q-args>)
nnoremap <silent> <Plug>(simpleedit-align) <ScriptCmd>simpleedit#lines#Align()<CR>
xnoremap <silent> <Plug>(simpleedit-align) <ScriptCmd>simpleedit#lines#Align()<CR>

command! -range -bang -nargs=* SimpleEditSortField simpleedit#lines#Order('<bang>' ==# '!' ? 'field-desc' : 'field', <range> == 0 ? 0 : <line1>, <line2>, <q-args>)
nnoremap <silent> <Plug>(simpleedit-sort-field) <ScriptCmd>simpleedit#lines#Order('field')<CR>
nnoremap <silent> <Plug>(simpleedit-sort-field-desc) <ScriptCmd>simpleedit#lines#Order('field-desc')<CR>
xnoremap <silent> <Plug>(simpleedit-sort-field) <ScriptCmd>simpleedit#lines#Order('field')<CR>
xnoremap <silent> <Plug>(simpleedit-sort-field-desc) <ScriptCmd>simpleedit#lines#Order('field-desc')<CR>

command! -range -bang -nargs=? SimpleEditSort simpleedit#lines#Order('<bang>' ==# '!' ? 'desc' : 'sort', <range> == 0 ? 0 : <line1>, <line2>, <q-args>)
command! -range -nargs=? SimpleEditUnique simpleedit#lines#Order('unique', <range> == 0 ? 0 : <line1>, <line2>, <q-args>)
nnoremap <silent> <Plug>(simpleedit-sort) <ScriptCmd>simpleedit#lines#Order('sort')<CR>
nnoremap <silent> <Plug>(simpleedit-sort-desc) <ScriptCmd>simpleedit#lines#Order('desc')<CR>
nnoremap <silent> <Plug>(simpleedit-unique) <ScriptCmd>simpleedit#lines#Order('unique')<CR>
xnoremap <silent> <Plug>(simpleedit-sort) <ScriptCmd>simpleedit#lines#Order('sort')<CR>
xnoremap <silent> <Plug>(simpleedit-sort-desc) <ScriptCmd>simpleedit#lines#Order('desc')<CR>
xnoremap <silent> <Plug>(simpleedit-unique) <ScriptCmd>simpleedit#lines#Order('unique')<CR>

nnoremap <silent> <Plug>(simpleedit-move-selections-up) <ScriptCmd>simpleedit#lines#Shift(-1, false, 0, 0, string(v:count1), true)<CR>
nnoremap <silent> <Plug>(simpleedit-move-selections-down) <ScriptCmd>simpleedit#lines#Shift(1, false, 0, 0, string(v:count1), true)<CR>
nnoremap <silent> <Plug>(simpleedit-duplicate-selections-up) <ScriptCmd>simpleedit#lines#Shift(-1, true, 0, 0, '', true)<CR>
nnoremap <silent> <Plug>(simpleedit-duplicate-selections-down) <ScriptCmd>simpleedit#lines#Shift(1, true, 0, 0, '', true)<CR>
nnoremap <silent> <Plug>(simpleedit-move-up) <ScriptCmd>simpleedit#lines#Shift(-1, false, 0, 0, string(v:count1))<CR>
nnoremap <silent> <Plug>(simpleedit-move-down) <ScriptCmd>simpleedit#lines#Shift(1, false, 0, 0, string(v:count1))<CR>
nnoremap <silent> <Plug>(simpleedit-duplicate-up) <ScriptCmd>simpleedit#lines#Shift(-1, true)<CR>
nnoremap <silent> <Plug>(simpleedit-duplicate-down) <ScriptCmd>simpleedit#lines#Shift(1, true)<CR>
xnoremap <silent> <Plug>(simpleedit-move-up) <ScriptCmd>simpleedit#lines#Shift(-1, false, 0, 0, string(v:count1))<CR>
xnoremap <silent> <Plug>(simpleedit-move-down) <ScriptCmd>simpleedit#lines#Shift(1, false, 0, 0, string(v:count1))<CR>
xnoremap <silent> <Plug>(simpleedit-duplicate-up) <ScriptCmd>simpleedit#lines#Shift(-1, true)<CR>
xnoremap <silent> <Plug>(simpleedit-duplicate-down) <ScriptCmd>simpleedit#lines#Shift(1, true)<CR>

highlight default SimpleEditYank cterm=reverse gui=reverse
simpleedit#Setup()

augroup SimpleEdit
  autocmd!
  autocmd TextYankPost * simpleedit#HighlightYank()
  autocmd TextChanged,TextChangedI * simpleedit#PruneExpiredYank(bufnr())
  autocmd BufUnload * simpleedit#ClearYank(str2nr(expand('<abuf>')))
  autocmd ColorScheme * highlight default SimpleEditYank cterm=reverse gui=reverse
augroup END
