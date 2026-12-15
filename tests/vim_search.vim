set nocompatible encoding=utf-8 hidden nomore
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:mapleader = ' '
let g:simplewhichkey_ignore = ['<leader>z']
let g:simplewhichkey_delay = 0
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 38
let s:real = $SIMPLEWHICHKEY_TEST_FINDER ==# '1'
let s:dir = tempname()
let g:received = {}
let g:ran = []
runtime plugin/simplewhichkey.vim
call assert_match('SimpleFinder', execute('SimpleWhichKeySearch'))
if s:real
  execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
  runtime plugin/simplefinder.vim
else
  call mkdir(s:dir .. '/autoload', 'p')
  call writefile(['function! simplefinder#Pick(spec) abort',
        \ '  let g:received = deepcopy(a:spec)', 'endfunction'], s:dir .. '/autoload/simplefinder.vim')
  execute 'source ' .. fnameescape(s:dir .. '/autoload/simplefinder.vim')
endif

function! s:Choose(query) abort
  execute 'SimpleWhichKeySearch ' .. a:query
  if s:real
    call assert_equal('SimpleFinder', bufname())
    call feedkeys("\<CR>", 'xt')
  else
    call assert_equal(a:query, g:received.query)
    let rows = filter(copy(g:received.items), {_, v -> v.search =~# a:query})
    call assert_equal(1, len(rows), string(rows))
    call g:received.Accept(rows[0], 'edit')
    call feedkeys('', 'x')
  endif
  call simplewhichkey#Restore()
endfunction

try
  enew
  call setline(1, 'source')
  let s:buf = bufnr()
  let s:win = win_getid()
  nnoremap <leader>o <Cmd>call add(g:ran, 'shadowed')<CR>
  nnoremap <buffer> <leader>o <Cmd>call add(g:ran, 'local')<CR>
  nnoremap <leader>z <Cmd>call add(g:ran, 'forbidden')<CR>
  nnoremap <Plug>(simple-example-unused) <Cmd>call add(g:ran, 'unbound')<CR>
  nnoremap <Plug>(simple-example-bound) <Cmd>call add(g:ran, 'bound')<CR>
  nmap <leader>b <Plug>(simple-example-bound)
  nnoremap <Plug>(simplecomment-selections) <Cmd>call add(g:ran, 'comments')<CR>
  nnoremap <Plug>(simplegit-pick-hunk) <Cmd>call add(g:ran, 'hunks')<CR>
  nmap <leader>h <Plug>(simplegit-pick-hunk)
  call simplewhichkey#Describe({'<leader>h': 'my review key'})
  call simplewhichkey#Describe({'<leader>o': '查找本地操作'}, 'n', v:true)
  call simplewhichkey#DescribePlug({'<Plug>(simple-example-bound)': '绑定操作'})
  let s:sweeps = simplewhichkey#Sweeps()
  SimpleWhichKeySearch
  call assert_equal(1, simplewhichkey#Sweeps() - s:sweeps)
  if s:real
    call assert_match('run .*source', getline('$'))
    call assert_match('查找本地操作', join(getline(4, '$')))
    call assert_notmatch('shadowed\|forbidden', join(getline(4, '$')))
    call feedkeys("\<Esc>", 'xt')
  else
    call assert_notmatch('shadowed\|forbidden', string(g:received.items))
  endif
  call assert_equal([], g:ran, 'opening or cancelling never runs a mapping')
  call s:Choose('查找本地操作')
  call assert_equal(['local'], g:ran, 'buffer binding overrides the global')
  call s:Choose('simple-example-bound')
  call assert_equal(['local', 'bound'], g:ran, 'bound plug is invoked through the key')
  call s:Choose('simple-example-unused')
  call assert_equal(['local', 'bound', 'unbound'], g:ran, 'unbound plug is callable')
  call assert_equal([s:win, s:buf], [win_getid(), bufnr()])
  SimpleWhichKeySearch 查找本地操作
  call win_execute(s:win, "nnoremap <buffer> <leader>o <Cmd>call add(g:ran, 'changed')<CR>")
  if s:real
    call feedkeys("\<CR>", 'xt')
    SimpleWhichKeySearch simple-example-unused
    let s:preview = getbufline(winbufnr(popup_list()[0]), 1, '$')
    call assert_match('vim_search.vim', join(s:preview))
    call feedkeys("\<C-v>", 'xt')
    call assert_equal('vim_search.vim', expand('%:t'))
    call assert_match('^  nnoremap <Plug>(simple-example-unused)', getline('.'))
  else
    let s:row = filter(copy(g:received.items), {_, v -> v.search =~# '查找本地操作'})[0]
    call g:received.Accept(s:row, 'edit')
    call feedkeys('', 'x')
  endif
  call assert_equal(['local', 'bound', 'unbound'], g:ran, 'changed keys and split never run')
  call s:Choose('注释选区')
  call s:Choose('变更块')
  call assert_equal(['comments', 'hunks'], g:ran[-2:])
  if !s:real
    let s:hunk = filter(copy(g:received.items), {_, v -> v.search =~# '变更块'})[0]
    call assert_match('my review key', s:hunk.display)
    let b:simplemulti_revision = 99
    call g:received.Accept(s:hunk, 'edit')
    call feedkeys('', 'x')
    call assert_equal(5, len(g:ran), 'stale selection blocks replay')
  endif

  " Users often map the command itself. Its exact shortcut should carry
  " the action's aliases, with no second, supposedly unbound <Plug> row.
  command! -bang -nargs=* TestDefinition call add(g:ran, 'direct' .. '<bang>' .. <q-args>)
  nnoremap <Plug>(simplecc-definition) <Cmd>TestDefinition<CR>
  nnoremap <leader>d <Cmd>TestDefinition<CR>
  nnoremap <leader>j <Cmd>TestDefinition!<CR>
  nnoremap <leader>k <Cmd>TestDefinition extra<CR>
  call simplewhichkey#Describe({'<leader>d': 'my definition key'})
  SimpleWhichKeySearch 跳转到定义
  if s:real
    call assert_match('my definition key', getline(4))
    call assert_match('1 result\>', getline(1))
    let s:preview = join(getbufline(winbufnr(popup_list()[0]), 1, '$'))
    call assert_match('<Plug>(simplecc-definition)', s:preview)
    call assert_match('跳转到定义', s:preview)
    call feedkeys("\<Esc>", 'xt')
  else
    let s:rows = filter(copy(g:received.items), {_, v -> v.search =~# '跳转到定义'})
    call assert_equal(1, len(s:rows))
    call assert_match('my definition key', s:rows[0].display)
    call assert_equal('<Plug>(simplecc-definition)', s:rows[0].target.lhs)
    call assert_equal(3, len(filter(copy(g:received.items), {_, v -> v.search =~# 'TestDefinition'})))
  endif
  call s:Choose('simplecc-definition')
  call assert_equal('direct', g:ran[-1])
  call assert_equal(6, len(g:ran))
  command! -bang -nargs=? QFNew let g:result_action = 'QFNew' .. '<bang>' .. <q-args>
  nnoremap <leader>qn <Cmd>QFNew<CR>
  nnoremap <leader>qb <Cmd>QFNew!<CR>
  nnoremap <leader>qa <Cmd>QFNew 1<CR>
  call s:Choose('查看新增快速修复项')
  call assert_equal('QFNew', g:result_action)
  call assert_equal('列出语法树符号', simplewhichkey#actions#CommandTerms('<Cmd>TsHlSymbols<CR>'))
  call assert_equal('', simplewhichkey#actions#CommandTerms('<Cmd>TsHlSymbols class<CR>'))
  " Ambiguous command aliases must not be assigned to an arbitrary key.
  nnoremap <Plug>(simplecc-references) <Cmd>TestDefinition<CR>
  SimpleWhichKeySearch 跳转到定义
  if s:real
    call assert_match('simplecc-definition', getline(4))
    call feedkeys("\<Esc>", 'xt')
  else
    let s:rows = filter(copy(g:received.items), {_, v -> v.search =~# '跳转到定义'})
    call assert_equal(1, len(s:rows))
    call assert_equal('<Plug>(simplecc-definition)', s:rows[0].binding.lhs)
  endif

  " Vim 9.1 may report Ex mode even while running an x-mode binding.
  xnoremap <Plug>(simple-visual-only) <Cmd>let g:visual_hit = [line('v'), line('.')] <CR><Esc><Cmd>call insert(g:visual_hit, visualmode())<CR>
  xnoremap <Plug>(simplecomment-toggle) <Esc><Cmd>let g:comment_hit = 1<CR>
  xmap gc <Plug>(simplecomment-toggle)
  call setline(1, ['abc', 'def', 'ghi'])
  call cursor(1, 1)
  execute "normal! Vj\<Esc>"
  SimpleWhichKeySearchVisual 切换选区注释
  if s:real
    call assert_match('gc', getline(4))
    call feedkeys("\<Esc>", 'xt')
  else
    call assert_notmatch('simplewhichkey-search', string(g:received.items))
    let s:matches = filter(copy(g:received.items), {_, v -> v.search =~# '切换选区注释'})
    call assert_equal(['gc'], map(s:matches, {_, v -> v.raw}))
  endif
  call assert_false(exists('g:comment_hit'))
  call assert_match('所有变更块', simplewhichkey#actions#Terms('simplegit-hunk-stage', 'x'))
  call assert_equal('暂存当前改动', simplewhichkey#actions#Terms('simplegit-hunk-stage'))
  SimpleWhichKeySearchVisual simple-visual-only
  if s:real
    call assert_match('simple-visual-only', getline(4))
    call feedkeys("\<CR>", 'xt')
  else
    let s:rows = filter(copy(g:received.items), {_, v -> v.display =~# 'simple-visual-only'})
    call assert_equal(1, len(s:rows))
    call g:received.Accept(s:rows[0], 'edit')
    call feedkeys('', 'x')
  endif
  call assert_equal(['V', 1, 2], get(g:, 'visual_hit', []))
  if !s:real
    unlet! g:visual_hit
    call setpos("'<", [0, 2, 1, 0])
    call g:received.Accept(s:rows[0], 'edit')
    call feedkeys('', 'x')
    call assert_false(exists('g:visual_hit'))
  endif
  if s:real
    xmap <F6> <Plug>(simplewhichkey-search)
    call cursor(1, 1)
    call feedkeys("\<C-v>lj\<F6>simple-visual-only\<CR>", 'xt')
    call assert_equal(["\<C-v>", 1, 2], g:visual_hit)
  endif
finally
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
