vim9script

if exists('g:loaded_simplemotion')
  finish
endif
g:loaded_simplemotion = 1

if v:version < 901 || !has('popupwin')
  echohl WarningMsg
  echomsg '[SimpleMotion] Vim 9.1 with +popupwin is required.'
  echohl None
  finish
endif

g:simplemotion_keys = get(g:, 'simplemotion_keys', 'asdfghjklqwertyuiopzxcvbnm')
g:simplemotion_smartcase = get(g:, 'simplemotion_smartcase', 1)
g:simplemotion_max_targets = get(g:, 'simplemotion_max_targets', 500)

command! SimpleMotion simplemotion#Jump('f2')
command! SimpleMotionDown simplemotion#Jump('down')
command! SimpleMotionUp simplemotion#Jump('up')
command! SimpleMotionQuickfix simplemotion#Jump('quickfix')
command! SimpleMotionLocations simplemotion#Jump('locations')
command! -bang -nargs=? -complete=customlist,simplemotion#CompleteSeverity SimpleMotionDiagnostics
  \ simplemotion#Diagnostics('<bang>' ==# '!', <q-args>)
command! -nargs=? -complete=customlist,simplemotion#CompleteSeverity SimpleMotionLoclist
  \ simplemotion#Diagnostics(true, <q-args>)
nnoremap <silent> <Plug>(simplemotion-diagnostics) <ScriptCmd>simplemotion#Jump('diagnostics')<CR>
command! SimpleMotionSelections simplemotion#Jump('selections')
command! SimpleMotionHealth simplemotion#Health()

if has('signs')
  command! SimpleMotionBookmark simplemotion#bookmarks#Toggle()
  command! SimpleMotionBookmarkNext simplemotion#bookmarks#Move(false)
  command! SimpleMotionBookmarkPrev simplemotion#bookmarks#Move(true)
  command! -bang SimpleMotionBookmarks simplemotion#bookmarks#Export('<bang>' ==# '!')
  nnoremap <silent> <Plug>(simplemotion-bookmark) <Cmd>SimpleMotionBookmark<CR>
  nnoremap <silent> <Plug>(simplemotion-bookmark-next) <Cmd>SimpleMotionBookmarkNext<CR>
  nnoremap <silent> <Plug>(simplemotion-bookmark-prev) <Cmd>SimpleMotionBookmarkPrev<CR>
  nnoremap <silent> <Plug>(simplemotion-bookmarks) <Cmd>SimpleMotionBookmarks<CR>
endif

nnoremap <silent> <Plug>(simplemotion-overwin-f2) <ScriptCmd>simplemotion#Jump('f2')<CR>
nnoremap <silent> <Plug>(simplemotion-down) <ScriptCmd>simplemotion#Jump('down')<CR>
nnoremap <silent> <Plug>(simplemotion-up) <ScriptCmd>simplemotion#Jump('up')<CR>
nnoremap <silent> <Plug>(simplemotion-quickfix) <ScriptCmd>simplemotion#Jump('quickfix')<CR>
nnoremap <silent> <Plug>(simplemotion-locations) <ScriptCmd>simplemotion#Jump('locations')<CR>
nnoremap <silent> <Plug>(simplemotion-selections) <ScriptCmd>simplemotion#Jump('selections')<CR>

highlight default SimpleMotionLabel cterm=bold ctermfg=Black ctermbg=Yellow gui=bold guifg=#282828 guibg=#ffcc66

augroup SimpleMotion
  autocmd!
  autocmd ColorScheme * highlight default SimpleMotionLabel cterm=bold ctermfg=Black ctermbg=Yellow gui=bold guifg=#282828 guibg=#ffcc66
augroup END
