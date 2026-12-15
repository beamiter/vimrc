" Parsed task positions work without a preview, including on an unsaved file.
set nocompatible encoding=utf-8 hidden nomore lines=42 columns=142
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:real = $SIMPLEMARKDOWN_TEST_FINDER ==# '1'
let s:tmp = tempname()
call mkdir(s:tmp .. '/autoload', 'p')
let s:debug = s:root .. '/target/debug/simplemarkdown-daemon'
let s:release = s:root .. '/target/release/simplemarkdown-daemon'
let g:simplemarkdown_daemon_path = executable(s:release) ? s:release : s:debug
if g:simplemarkdown_daemon_path ==# s:debug
  " Debug builds can spend the entire render deadline compiling syntax
  " grammars. Task recognition uses the Markdown parser alone.
  let g:simplemarkdown_syntax = 0
endif
let g:simplemarkdown_auto_open = 0
let g:simplefinder_panel_width = 42
let g:received = {}
runtime plugin/simplemarkdown.vim
call assert_match('SimpleFinder', execute('SimpleMarkdownPickTask'))
call assert_match('SimpleMarkdownPickTask', maparg('<Plug>(simplemarkdown-pick-task)', 'n'))
if s:real
  execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
  runtime plugin/simplefinder.vim
else
  call writefile(['function! simplefinder#Pick(spec) abort',
        \ '  let g:received = deepcopy(a:spec)', 'endfunction'], s:tmp .. '/autoload/simplefinder.vim')
  execute 'source ' .. fnameescape(s:tmp .. '/autoload/simplefinder.vim')
endif
function! s:Wait(expr) abort
  for l:n in range(300)
    if eval(a:expr) | return 1 | endif
    sleep 10m
  endfor
  return eval(a:expr)
endfunction
try
  let s:doc = s:tmp .. '/计划.md'
  call writefile(['# notes'], s:doc)
  execute 'edit ' .. fnameescape(s:doc)
  setlocal filetype=markdown
  let s:buf = bufnr()
  call setline(1, ['# 明天', '', '- [ ] 计划 🐱', '  - [X] child', '',
        \ '```md', '- [ ] sample', '```', '', '## quote', '', '> 1. [ ] 交付', '', '[ ] prose'])
  let s:tick = b:changedtick
  let s:origin = win_getid()
  call setloclist(0, [], ' ', {'items': [{'bufnr': s:buf, 'lnum': 2}], 'title': 'older'})
  call setloclist(0, [], ' ', {'items': [{'bufnr': s:buf, 'lnum': 3}], 'title': 'newer'})
  silent lolder
  let g:result_updates = 0
  augroup TaskListTest
    autocmd!
    autocmd User SimpleResultsChanged let g:result_updates += 1 | throw 'optional listener'
  augroup END
  SimpleMarkdownTaskList
  call assert_true(s:Wait('&buftype ==# "quickfix"'))
  let s:list = getloclist(s:origin, {'items': 1, 'title': 1, 'nr': 0})
  call assert_equal(3, s:list.nr, 'forward history preserved')
  call assert_equal('newer', getloclist(s:origin, {'nr': 2, 'title': 1}).title)
  call assert_match('SimpleMarkdown.*2/3 open', s:list.title)
  call assert_equal([[3, 3], [12, 6]], map(copy(s:list.items), {_, v -> [v.lnum, v.col]}))
  call assert_match('计划 🐱.*明天', s:list.items[0].text)
  call assert_match('交付.*quote', s:list.items[1].text)
  call assert_equal(1, g:result_updates)
  lclose
  SimpleMarkdownTaskList!
  call assert_equal([3, 4, 12], map(getloclist(0), {_, v -> v.lnum}))
  call assert_match('^\[x\] child', getloclist(0)[1].text)
  call assert_equal(2, g:result_updates)
  lclose
  autocmd! TaskListTest
  call assert_equal(s:origin, win_getid())
  setlocal foldmethod=manual
  10,12fold
  call assert_equal(10, foldclosed(12))
  call cursor(1, 1)
  setlocal readonly
  2SimpleMarkdownNextTask
  call assert_true(s:Wait('line(".") == 12'), 'jump over completed tasks and fences')
  call assert_equal(6, col('.'))
  call assert_equal(-1, foldclosed(12), 'open the destination fold')
  call assert_equal(1, line("''"), 'return mark points to the origin')
  execute "normal! \<C-O>"
  call assert_equal(1, line('.'), 'jump list can return to the original position')
  normal! zE
  call cursor(12, 1)
  SimpleMarkdownPrevTask!
  call assert_equal([4, 5], [line('.'), col('.')], 'bang includes checked tasks')
  SimpleMarkdownPrevTask
  call assert_equal([3, 3], [line('.'), col('.')])
  9SimpleMarkdownNextTask!
  call assert_equal([3, 3], [line('.'), col('.')], 'no partial jump if count exceeds matches')
  call cursor(1, 1)
  call feedkeys("2\<Plug>(simplemarkdown-next-task)", 'xt')
  call assert_equal([12, 6], [line('.'), col('.')])
  call feedkeys("\<Plug>(simplemarkdown-prev-task)", 'xt')
  call assert_equal([3, 3], [line('.'), col('.')])
  call assert_equal(s:tick, b:changedtick)
  setlocal noreadonly
  call cursor(1, 1)
  SimpleMarkdownPickTask 交付
  call assert_true(s:Wait('s:real ? bufname() ==# "SimpleFinder" : !empty(g:received)'), 'picker opened')
  if s:real
    call assert_match('交付.*quote', getline(4))
    call assert_notmatch('child\|sample\|prose', join(getline(4, '$')))
    call feedkeys("\<CR>", 'xt')
  else
    call assert_equal('交付', g:received.query)
    call assert_equal([3, 12], map(copy(g:received.items), {_, v -> v.lnum}))
    call assert_match('计划.*明天', g:received.items[0].display)
    call assert_equal(s:tick, g:received.items[1].changedtick)
    call cursor(g:received.items[1].lnum, g:received.items[1].col)
  endif
  call assert_equal([12, 6], [line('.'), col('.')])
  call assert_equal(s:buf, bufnr())
  call assert_equal(1, winnr('$'))
  SimpleMarkdownPickTask! child
  if s:real
    call assert_match('child', getline(4))
    call feedkeys("\<CR>", 'xt')
  else
    call assert_equal([3, 4, 12], map(copy(g:received.items), {_, v -> v.lnum}))
    call cursor(4, 5)
  endif
  call assert_equal([4, 5], [line('.'), col('.')])
  let &l:undolevels = &l:undolevels
  SimpleMarkdownToggleTask
  call assert_equal('  - [ ] child', getline(4))
  undo
  call assert_equal('  - [X] child', getline(4))
  let &l:undolevels = &l:undolevels
  3,8SimpleMarkdownToggleTask
  call assert_true(s:Wait('getline(3) =~# "x"'))
  call assert_equal('  - [ ] child', getline(4))
  call assert_equal('- [ ] sample', getline(7))
  call assert_equal('> 1. [ ] 交付', getline(12))
  undo
  call assert_equal('- [ ] 计划 🐱', getline(3))
  call assert_equal('  - [X] child', getline(4))
  let &l:undolevels = &l:undolevels
  :%SimpleMarkdownCheckTask
  call assert_true(s:Wait('getline(3) =~# "x"'))
  call assert_equal('  - [X] child', getline(4), 'keep uppercase done markers')
  call assert_equal('- [ ] sample', getline(7), 'skip fenced samples')
  call assert_equal('> 1. [x] 交付', getline(12))
  let s:done_tick = b:changedtick
  :%SimpleMarkdownCheckTask
  call assert_true(s:Wait('simplemarkdown#core#PendingCount() == 0'))
  call assert_equal(s:done_tick, b:changedtick, 'checking twice makes no extra edit')
  let s:before_empty = getloclist(0, {'id': 0})
  call assert_match('all tasks complete', execute('SimpleMarkdownTaskList'))
  call assert_equal(s:before_empty, getloclist(0, {'id': 0}))
  undo
  call assert_equal('- [ ] 计划 🐱', getline(3))
  call assert_equal('> 1. [ ] 交付', getline(12), 'single undo for all tasks')
  call cursor(4, 1)
  SimpleMarkdownCheckTask!
  call assert_true(s:Wait('getline(4) ==# "  - [ ] child"'))
  undo
  call assert_equal('  - [X] child', getline(4))
  call cursor(7, 1)
  SimpleMarkdownToggleTask
  call assert_true(s:Wait('get(get(b:, "simplemarkdown_tasks", {}), "tick", -1) == b:changedtick'))
  call assert_equal('- [ ] sample', getline(7), 'code fence')
  call cursor(14, 1)
  SimpleMarkdownToggleTask
  call assert_equal('[ ] prose', getline(14))
  call cursor(3, 1)
  setlocal readonly
  SimpleMarkdownToggleTask
  :%SimpleMarkdownCheckTask
  call assert_equal('- [ ] 计划 🐱', getline(3))
  setlocal noreadonly
  setlocal nomodifiable
  SimpleMarkdownToggleTask
  call assert_equal('- [ ] 计划 🐱', getline(3))
  setlocal modifiable
  call setline(3, '- [ ] async')
  SimpleMarkdownToggleTask
  call assert_true(s:Wait('getline(3) ==# "- [x] async"'), 'fresh asynchronous toggle')
  call setline(3, '- [ ] old')
  SimpleMarkdownToggleTask
  call setline(3, '- [ ] new')
  sleep 120m
  call assert_equal('- [ ] new', getline(3), 'late toggle after edit')
  SimpleMarkdownTaskList
  call setloclist(0, [], ' ', {'title': 'new command', 'items': []})
  call assert_true(s:Wait('simplemarkdown#core#PendingCount() == 0'))
  call assert_equal('new command', getloclist(0, {'title': 1}).title)
  call assert_equal(s:origin, win_getid(), 'late reply cannot replace a newer list')
  call setline(3, '- [ ] newer')
  SimpleMarkdownNextTask
  call cursor(4, 1)
  call assert_true(s:Wait('simplemarkdown#core#PendingCount() == 0'))
  call assert_equal(4, line('.'), 'late task jump discarded')
  call cursor(3, 1)
  let g:received = {}
  SimpleMarkdownPickTask
  call cursor(12, 1)
  sleep 120m
  call assert_equal({}, g:received, 'no late menu after cursor motion')
  call assert_equal(s:buf, bufnr())
  SimpleMarkdownToggleTask
  new
  close
  sleep 120m
  call assert_equal('> 1. [ ] 交付', getline(12), 'switching windows cancels an outstanding edit')
  let s:source = win_getid()
  SimpleMarkdownOpen
  call assert_true(s:Wait('winnr("$") == 2'))
  if win_getid() == s:source | wincmd w | endif
  call assert_true(s:Wait('search("sample", "cw") > 0'), 'code sample rendered')
  SimpleMarkdownToggleTask
  call assert_equal(['- [ ] sample'], getbufline(s:buf, 7), 'preview sample')
  call win_gotoid(s:source)
  call cursor(7, 1)
  SimpleMarkdownToggleTask
  call assert_equal('- [ ] sample', getline(7), 'source sample with preview open')
  call cursor(12, 1)
  SimpleMarkdownToggleTask
  call assert_equal('> 1. [x] 交付', getline(12), 'source task with preview open')
  " While that edit is still waiting for a render the source map is stale.
  " Recognizing a checkbox by its text alone would now edit the code example.
  call cursor(7, 1)
  SimpleMarkdownToggleTask
  call assert_true(s:Wait('get(get(b:, "simplemarkdown_tasks", {}), "tick", -1) == b:changedtick'))
  call assert_equal('- [ ] sample', getline(7), 'code fence with a stale preview')
  " Even a row previously known to be a task can become a sample when its
  " surrounding block changes, without any change to the row number.
  call setline(2, '```markdown')
  call setline(5, '```')
  call cursor(3, 1)
  let s:sample = getline(3)
  SimpleMarkdownToggleTask
  call assert_true(s:Wait('get(get(b:, "simplemarkdown_tasks", {}), "tick", -1) == b:changedtick'))
  call assert_equal(s:sample, getline(3), 'new fence around a former task')
  SimpleMarkdownClose
  call assert_equal(['# notes'], readfile(s:doc))
finally
  call simplemarkdown#Stop()
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
