vim9script noclear

if exists('g:loaded_simplemulti')
  finish
endif
g:loaded_simplemulti = 1

if v:version < 901 || !has('textprop')
  echohl WarningMsg
  echomsg '[SimpleMulti] Vim 9.1 with +textprop is required.'
  echohl None
  finish
endif

g:simplemulti_default_mappings = get(g:, 'simplemulti_default_mappings', 1)
g:simplemulti_max_selections = get(g:, 'simplemulti_max_selections', 1000)

def DefaultMappings(): bool
  var configured: any = g:simplemulti_default_mappings
  if type(configured) == v:t_bool
    return configured
  endif
  return type(configured) == v:t_number ? configured != 0 : true
enddef

def Select(visual: bool, all: bool)
  if visual
    simplemulti#SelectVisual(all)
  elseif all
    simplemulti#SelectAll()
  else
    simplemulti#SelectNext()
  endif
enddef

command! -range SimpleMultiNext call <SID>Select(<range> != 0, v:false)
command! -range SimpleMultiAll call <SID>Select(<range> != 0, v:true)
command! -bang -nargs=+ SimpleMultiFilter simplemulti#Filter(<q-args>, '<bang>' ==# '!')
command! -bang SimpleMultiLines simplemulti#Lines('<bang>' ==# '!')
command! -bang SimpleMultiUnique simplemulti#Unique('<bang>' ==# '!')
command! SimpleMultiLoclist simplemulti#Loclist()
command! SimpleMultiFromLoclist simplemulti#FromLoclist()
command! -bang SimpleMultiFromQuickfix simplemulti#FromQuickfix('<bang>' ==# '!')
command! -nargs=1 -complete=customlist,simplemulti#CompleteTransform SimpleMultiTransform simplemulti#Transform(<q-args>)
command! -nargs=* SimpleMultiNumber simplemulti#Number(<q-args>)
command! -nargs=? SimpleMultiAdjust simplemulti#Adjust(<q-args>)
command! -range=% -nargs=* SimpleMultiSearch simplemulti#Search(<line1>, <line2>, <q-args>)
command! SimpleMultiSkip simplemulti#Skip()
command! -count=1 SimpleMultiFocusNext simplemulti#Cycle(<count>)
command! -count=1 SimpleMultiFocusPrev simplemulti#Cycle(-<count>)
command! -count=1 SimpleMultiAbove simplemulti#Vertical(-1, <count>)
command! -count=1 SimpleMultiBelow simplemulti#Vertical(1, <count>)
command! SimpleMultiRemove simplemulti#RemoveCurrent()
command! SimpleMultiClear simplemulti#Clear()
command! SimpleMultiUndo simplemulti#UndoSelection()
command! -nargs=* SimpleMultiReplace simplemulti#Edit('replace', <q-args>)
command! -nargs=* SimpleMultiInsert simplemulti#Edit('insert', <q-args>)
command! -nargs=* SimpleMultiAppend simplemulti#Edit('append', <q-args>)
command! SimpleMultiDelete simplemulti#Edit('delete', '')
command! -nargs=? SimpleMultiYank simplemulti#Yank(<q-args>)
command! -nargs=? SimpleMultiPaste simplemulti#Paste(<q-args>)
command! SimpleMultiHealth simplemulti#Health()

nnoremap <silent> <Plug>(simplemulti-next) <ScriptCmd>simplemulti#SelectNext(v:count1)<CR>
nnoremap <silent> <Plug>(simplemulti-all) <ScriptCmd>simplemulti#SelectAll()<CR>
nnoremap <silent> <Plug>(simplemulti-search) <Cmd>SimpleMultiSearch<CR>
xnoremap <silent> <Plug>(simplemulti-search) <ScriptCmd>simplemulti#SearchVisual()<CR>
xnoremap <silent> <Plug>(simplemulti-next) <ScriptCmd>simplemulti#SelectVisual(false)<CR>
xnoremap <silent> <Plug>(simplemulti-all) <ScriptCmd>simplemulti#SelectVisual(true)<CR>
nnoremap <silent> <Plug>(simplemulti-lines) <Cmd>SimpleMultiLines<CR>
nnoremap <silent> <Plug>(simplemulti-unique) <Cmd>SimpleMultiUnique<CR>
nnoremap <silent> <Plug>(simplemulti-number) <Cmd>SimpleMultiNumber<CR>
nnoremap <silent> <Plug>(simplemulti-increment) <ScriptCmd>simplemulti#Adjust(string(v:count1))<CR>
nnoremap <silent> <Plug>(simplemulti-decrement) <ScriptCmd>simplemulti#Adjust(string(-v:count1))<CR>
nnoremap <silent> <Plug>(simplemulti-loclist) <Cmd>SimpleMultiLoclist<CR>
nnoremap <silent> <Plug>(simplemulti-from-loclist) <Cmd>SimpleMultiFromLoclist<CR>
nnoremap <silent> <Plug>(simplemulti-from-quickfix) <Cmd>SimpleMultiFromQuickfix<CR>
nnoremap <silent> <Plug>(simplemulti-from-location) <Cmd>SimpleMultiFromQuickfix!<CR>
nnoremap <silent> <Plug>(simplemulti-skip) <ScriptCmd>simplemulti#Skip()<CR>
nnoremap <silent> <Plug>(simplemulti-focus-next) <ScriptCmd>simplemulti#Cycle(v:count1)<CR>
nnoremap <silent> <Plug>(simplemulti-focus-prev) <ScriptCmd>simplemulti#Cycle(-v:count1)<CR>
nnoremap <silent> <Plug>(simplemulti-remove) <ScriptCmd>simplemulti#RemoveCurrent()<CR>
nnoremap <silent> <Plug>(simplemulti-replace) <Cmd>SimpleMultiReplace<CR>
nnoremap <silent> <Plug>(simplemulti-insert) <Cmd>SimpleMultiInsert<CR>
nnoremap <silent> <Plug>(simplemulti-append) <Cmd>SimpleMultiAppend<CR>
nnoremap <silent> <Plug>(simplemulti-delete) <Cmd>SimpleMultiDelete<CR>
nnoremap <silent> <Plug>(simplemulti-yank) <ScriptCmd>simplemulti#Yank(v:register)<CR>
nnoremap <silent> <Plug>(simplemulti-paste) <ScriptCmd>simplemulti#Paste(v:register)<CR>
nnoremap <silent> <Plug>(simplemulti-above) <ScriptCmd>simplemulti#Vertical(-1, v:count1)<CR>
nnoremap <silent> <Plug>(simplemulti-below) <ScriptCmd>simplemulti#Vertical(1, v:count1)<CR>
nnoremap <silent> <Plug>(simplemulti-clear) <ScriptCmd>simplemulti#Clear()<CR>
nnoremap <silent> <Plug>(simplemulti-undo) <Cmd>SimpleMultiUndo<CR>

# A default key is installed only into a slot that is still free, and only when
# the user has not already routed this <Plug> target somewhere of their own.
# <C-n> in particular is Vim's own "one line down" in Normal mode, so taking it
# unconditionally changed a motion every user already has muscle memory for --
# and whether the plugin or the user won depended only on load order, which is
# not a rule anyone can follow. maparg() answers "is this key still free";
# hasmapto() answers "has the user already bound this action elsewhere", in
# which case they do not also want the default key taken.
if DefaultMappings()
  if maparg('<C-n>', 'n') ==# '' && !hasmapto('<Plug>(simplemulti-next)', 'n')
    nmap <C-n> <Plug>(simplemulti-next)
  endif
  if maparg('<C-Up>', 'n') ==# '' && !hasmapto('<Plug>(simplemulti-above)', 'n')
    nmap <C-Up> <Plug>(simplemulti-above)
  endif
  if maparg('<C-Down>', 'n') ==# '' && !hasmapto('<Plug>(simplemulti-below)', 'n')
    nmap <C-Down> <Plug>(simplemulti-below)
  endif
endif

highlight default SimpleMultiSelection cterm=reverse gui=reverse
highlight default SimpleMultiPrimary cterm=bold,reverse gui=bold,reverse
simplemulti#Setup()

augroup SimpleMulti
  autocmd!
  autocmd TextChanged,TextChangedI * simplemulti#Invalidate()
  autocmd BufUnload,BufWipeout * simplemulti#OnWipe(str2nr(expand('<abuf>')))
  autocmd ColorScheme * call simplemulti#SetupHighlights()
augroup END
