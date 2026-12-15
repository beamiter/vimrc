set nocompatible encoding=utf-8 nohidden nomore
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:mapleader = ' '
let g:simplewhichkey_delay = 0
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 38

" Vim reports mode=ov. The operator and Visual slots still belong to us.
noremap g KeepUserG
nunmap g
runtime plugin/simplewhichkey.vim
for s:phase in ['SimpleWhichKeyRefresh', 'SimpleWhichKeyDisable', 'SimpleWhichKeyEnable']
  execute s:phase
  call assert_equal('KeepUserG', maparg('g', 'x'))
  call assert_equal('KeepUserG', maparg('g', 'o'))
endfor
call assert_equal([], simplewhichkey#Overrides())
call assert_match('no buffer overrides', execute('SimpleWhichKeyOverrides'))
call assert_match('unknown mode', execute('SimpleWhichKeyOverrides invalid'))
call assert_equal(['o'], getcompletion('SimpleWhichKeyOverrides o', 'cmdline'))

" A partial removal, a control key alias, abbreviations, a prefix and a
" plugin hook in the global slot. Only the two exact active bindings count.
noremap <leader>u <Cmd>let g:executed = 'global'<CR>
ounmap <leader>u
nnoremap <C-I> <Cmd>let g:executed = 'control'<CR>
nnoremap <leader>long Long
iabbrev ab yes
enew
nnoremap <buffer> z Zlocal
nnoremap <buffer> <leader>l Short
nnoremap <buffer> <Tab> <Nop>
noremap <buffer> <leader>u <Cmd>let g:executed = 'local'<CR>
iabbrev <buffer> ab no
let s:before = simplewhichkey#Sweeps()
let s:rows = simplewhichkey#Overrides()
call assert_equal(1, simplewhichkey#Sweeps() - s:before)
call assert_equal(['<Tab>', '<Space>u'], map(copy(s:rows), {_, v -> v.keys}))
call assert_equal(0, s:rows[1].global.buffer)
call assert_equal(1, s:rows[1].local.buffer)
call assert_equal(1, len(simplewhichkey#Overrides('x')))
call assert_equal([], simplewhichkey#Overrides('o'))
call assert_equal([], simplewhichkey#Overrides('i'))
call assert_equal([], simplewhichkey#Overrides('c'))
call assert_match('<Space>u .*buffer overrides global', execute('SimpleWhichKeyConflicts'))
let s:report = execute('SimpleWhichKeyOverrides')
call assert_match('vim_overrides.vim:', s:report)
call assert_notmatch('executed', s:report)

" The prefix lookup in the orphan report respects raw order and case even
" when the editor is configured to match text case-insensitively.
set ignorecase
nnoremap <F6>键 <Cmd>echo 1<CR>
call simplewhichkey#Describe({'<F6>': '+group', '<F6>键': 'leaf',
      \ '<leader>U': 'wrong case', '<leader>u': 'exists', '<F6>键z': 'typo'})
call assert_equal(['<F6>键z', '<Space>U'], simplewhichkey#Orphans('n'))
set noignorecase

new
call assert_equal([], simplewhichkey#Overrides())
bwipeout!
nunmap <buffer> <Tab>
call assert_equal(1, len(simplewhichkey#Overrides()))
if $SIMPLEWHICHKEY_TEST_FINDER ==# '1'
  execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
  runtime plugin/simplefinder.vim
  call setline(1, ['unsaved edit'])
  let s:source = win_getid()
  for [s:key, s:expected] in [["\<CR>", 'local'], ["\<C-v>", 'global']]
    SimpleWhichKeyOverrides
    call assert_equal('SimpleFinder', bufname())
    let s:preview = join(getbufline(winbufnr(popup_list()[0]), 1, '$'))
    call assert_match('Buffer .*local.*Global .*global', s:preview)
    call feedkeys(s:key, 'xt')
    call assert_equal('vim_overrides.vim', expand('%:t'))
    call assert_match("executed = '" .. s:expected .. "'", getline('.'))
    close
    call assert_equal(s:source, win_getid())
    call assert_equal('unsaved edit', getline(1))
  endfor
endif
call assert_false(exists('g:executed'))
if !empty(v:errors)
  for s:err in v:errors
    echomsg s:err
  endfor
  cquit
endif
qa!
