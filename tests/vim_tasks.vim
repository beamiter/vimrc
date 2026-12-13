" Parsed task positions work without a preview, including on an unsaved file.
set nocompatible encoding=utf-8 hidden nomore lines=42 columns=142
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:real = $SIMPLEMARKDOWN_TEST_FINDER ==# '1'
let s:tmp = tempname()
call mkdir(s:tmp .. '/autoload', 'p')
let g:simplemarkdown_daemon_path = s:root .. '/target/release/simplemarkdown-daemon'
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
  call cursor(7, 1)
  SimpleMarkdownToggleTask
  call assert_true(s:Wait('get(get(b:, "simplemarkdown_tasks", {}), "tick", -1) == b:changedtick'))
  call assert_equal('- [ ] sample', getline(7), 'code fence')
  call cursor(14, 1)
  SimpleMarkdownToggleTask
  call assert_equal('[ ] prose', getline(14))
  call cursor(3, 1)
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
