" A short key, its continuation and a shadowed definition in a path whose
" characters must survive Ex escaping. Never replay either RHS.
set nocompatible encoding=utf-8 nohidden nomore
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:mapleader = ' '
let g:simplewhichkey_delay = 0
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 38
let s:dir = tempname()
call mkdir(s:dir, 'p', 0700)
let s:real = $SIMPLEWHICHKEY_TEST_FINDER ==# '1'
runtime plugin/simplewhichkey.vim

function! s:CheckReport() abort
  let s:before = simplewhichkey#Sweeps()
  let report = execute('SimpleWhichKeyPrefixes')
  call assert_equal(1, simplewhichkey#Sweeps() - s:before)
  call assert_match('Mapping prefixes (n, 275 ms)', report)
  call assert_match('<Space>w → <Space>w键  Buffer <nowait> / Global', report)
  call assert_match('短 键.*\.vim:2 .* long.vim:2', report)
  call assert_notmatch('which_executed\|HiddenGlobal\|WhichDanger', report)
  call assert_notmatch('<Space> → \|^g → ', report)
endfunction

try
  call assert_match('no shared', execute('SimpleWhichKeyPrefixes'))
  call assert_match('unknown mode', execute('SimpleWhichKeyPrefixes invalid'))
  call assert_equal(['i'], getcompletion('SimpleWhichKeyPrefixes i', 'cmdline'))
  call assert_match('SimpleWhichKeyPrefixes', maparg('<Plug>(simplewhichkey-prefixes)', 'n'))
  call assert_match('检查快捷键前缀', simplewhichkey#actions#Terms('simplewhichkey-prefixes'))
  let s:short = s:dir .. '/短 键%#|file.vim'
  let s:long = s:dir .. '/test long.vim'
  call writefile(['" test', 'nnoremap <buffer> <nowait> <leader>w <Cmd>let g:which_executed = 1<CR>'], s:short)
  call writefile(['" test', 'nnoremap <expr> <leader>w键 WhichDanger()'], s:long)
  function! WhichDanger() abort
    let g:which_executed = 2
    return 'x'
  endfunction
  set timeout timeoutlen=275
  nnoremap <leader>w <Cmd>HiddenGlobal<CR>
  execute 'source ' .. fnameescape(s:short)
  execute 'source ' .. fnameescape(s:long)
  call s:CheckReport()
  set notimeout
  call assert_match('notimeout', execute('SimpleWhichKeyPrefixes'))
  set timeout
  let s:saved = [win_getid(), bufnr(), b:changedtick]
  call assert_equal([{'short': '<Space>w', 'long': '<Space>w键'}], simplewhichkey#Conflicts())
  set ignorecase
  nnoremap <C-I> <Nop>
  nnoremap <Tab>z <Nop>
  nnoremap <C-I>Q <Nop>
  nnoremap <leader>Wq <Nop>
  let s:expect = ['<Tab>Q', '<Tab>z']
  let s:tab = filter(simplewhichkey#Conflicts(), {_, pair -> pair.short ==# '<Tab>'})
  call assert_equal(s:expect, map(s:tab, {_, v -> v.long}))
  call assert_equal(3, len(simplewhichkey#Conflicts()))
  set noignorecase
  noremap <F8> <Nop>
  nunmap <F8>
  noremap <F8>微 <Nop>
  noremap! jj <Nop>
  noremap! jjk <Nop>
  iabbrev jjl Hello
  for s:mode in ['i', 'c', 'x', 'o']
    call assert_match(s:mode =~# '[ic]' ? 'jj → jjk' : '<F8> → <F8>微',
          \ execute('SimpleWhichKeyPrefixes ' .. s:mode))
    call assert_equal(1, len(simplewhichkey#Conflicts(s:mode)))
  endfor
  call assert_equal(s:saved, [win_getid(), bufnr(), b:changedtick])
  call assert_false(exists('g:which_executed'))

  if s:real
    execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
    runtime plugin/simplefinder.vim
    call setline(1, ['unsaved text'])
    let s:source = [win_getid(), bufnr(), b:changedtick]
    for [s:accept, s:path] in [["\<CR>", s:short], ["\<C-v>", s:long]]
      SimpleWhichKeyPrefixes
      call assert_equal('SimpleFinder', bufname())
      call feedkeys('WhichDanger', 'xt')
      for s:attempt in range(100)
        let s:view = join(getbufline(winbufnr(popup_list()[0]), 1, '$'))
        if s:view =~# 'WhichDanger' | break | endif
        sleep 10m
      endfor
      call assert_match('Buffer <nowait>.*which_executed.*Global.*WhichDanger', s:view)
      call assert_notmatch('HiddenGlobal', s:view)
      call feedkeys(s:accept, 'xt')
      call assert_equal(resolve(s:path), expand('%:p'))
      call assert_equal(2, line('.'))
      close
      call assert_equal(s:source, [win_getid(), bufnr(), b:changedtick])
      call assert_equal('unsaved text', getline(1))
    endfor
    " Changing either binding invalidates both jump choices.
    SimpleWhichKeyPrefixes
    call win_execute(s:source[0], 'nnoremap <buffer> <leader>w <Nop>')
    call feedkeys("WhichDanger\<C-v>", 'xt')
    call assert_equal(s:source, [win_getid(), bufnr(), b:changedtick])
    call assert_equal(1, winnr('$'))
    call assert_false(exists('g:which_executed'))
  else
    " Cap the user-facing report while keeping the script API exhaustive.
    nnoremap <F9> <Nop>
    for s:i in range(2050)
      execute printf('nnoremap <F9>%04d <Nop>', s:i)
    endfor
    let s:before = simplewhichkey#Sweeps()
    let s:report = split(execute('SimpleWhichKeyPrefixes'), "\n")
    call assert_equal(1, simplewhichkey#Sweeps() - s:before)
    call assert_equal(2049, len(s:report))
    call assert_match('first 2048', s:report[0])
    call assert_equal(2053, len(simplewhichkey#Conflicts()))
  endif
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qa!
