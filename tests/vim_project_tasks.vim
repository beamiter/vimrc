" Read unsaved Markdown tasks across project buffers, starting in a code file.
set nocompatible encoding=utf-8 hidden nomore lines=42 columns=142
let s:plugin = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:plugin)
let s:real = $SIMPLEMARKDOWN_TEST_FINDER ==# '1'
let s:tmp = tempname()
call mkdir(s:tmp .. '/repo/.git', 'p')
call mkdir(s:tmp .. '/repo/docs', 'p')
call mkdir(s:tmp .. '/repo2', 'p')
call mkdir(s:tmp .. '/autoload', 'p')
let s:root = resolve(s:tmp .. '/repo')
let g:simplemarkdown_auto_open = 0
let g:simplemarkdown_syntax = 0
let g:simplemarkdown_daemon_path = s:plugin .. '/target/release/simplemarkdown-daemon'
if !executable(g:simplemarkdown_daemon_path)
  let g:simplemarkdown_daemon_path = s:plugin .. '/target/debug/simplemarkdown-daemon'
endif
runtime plugin/simplemarkdown.vim
call assert_match('SimpleFinder', execute('SimpleMarkdownProjectTasks'))
call assert_match('SimpleMarkdownProjectTasks', maparg('<Plug>(simplemarkdown-project-tasks)', 'n'))
let g:received = {}
if s:real
  execute 'set runtimepath^=' .. fnameescape(s:plugin .. '/../simplefinder')
  runtime plugin/simplefinder.vim
else
  let g:simplefinder_pick_validate = 1
  call writefile(['function! simplefinder#Pick(spec) abort', '  let g:received = deepcopy(a:spec)',
        \ 'endfunction'], s:tmp .. '/autoload/simplefinder.vim')
  execute 'source ' .. fnameescape(s:tmp .. '/autoload/simplefinder.vim')
endif
function! s:Wait(expr) abort
  for attempt in range(400)
    if eval(a:expr) | return 1 | endif
    sleep 10m
  endfor
  throw a:expr .. ' timed out: ' .. execute('messages')
endfunction
function! s:Source(path, lines) abort
  call writefile(['on disk'], a:path)
  execute 'edit ' .. fnameescape(a:path)
  setlocal filetype=markdown
  call setline(1, a:lines)
  return bufnr()
endfunction
try
  let s:outside = s:Source(s:tmp .. '/repo2/other.md', ['- [ ] outside'])
  let s:remote = s:Source(s:root .. '/mirror.md', ['- [ ] mirror'])
  let b:simpleremote_path = '/remote/mirror.md'
  let s:large = s:Source(s:root .. '/large.md', ['- [ ] protected'])
  let b:vimrc_large_file = 1
  let s:binary = s:Source(s:root .. '/bin.md', ['- [ ] binary'])
  setlocal binary
  let s:unlisted = s:Source(s:root .. '/ignore.md', ['- [ ] unlisted'])
  setlocal nobuflisted
  if has('unix')
    call system('ln -s ' .. shellescape(s:tmp .. '/repo2') .. ' ' .. shellescape(s:root .. '/alias'))
    let s:alias = s:Source(s:root .. '/alias/private.md', ['- [ ] symlink'])
  endif
  let s:a = s:Source(s:root .. '/work.md', ['# Ship', '', '- [ ] review', '- [X] done'])
  let s:b = s:Source(s:root .. '/docs/计划 2.md', ['# 明天', '', '```md', '- [ ] fake', '```',
        \ '', '> 1. [ ] 交付 🚢', '', 'prose [ ] example'])
  let s:c = s:Source(s:root .. '/docs/main.py', ['# Test', 'print("hi")'])
  setlocal filetype=python
  let s:win = win_getid()
  call setqflist([{'bufnr': s:c, 'lnum': 1, 'text': 'keep'}])
  let s:qf = getqflist({'id': 0, 'changedtick': 0})
  " A cursor move cancels the entire in-flight collection.
  SimpleMarkdownProjectTasks
  call cursor(2, 1)
  call s:Wait('simplemarkdown#core#PendingCount() == 0')
  call assert_equal({}, g:received)
  call assert_equal(s:c, bufnr())
  SimpleMarkdownProjectTasks 交付
  call s:Wait('s:real ? bufname() ==# "SimpleFinder" : !empty(g:received)')
  if s:real
    call assert_match('计划 2.md.*交付.*明天', getline(4))
    call feedkeys("\<CR>", 'xt')
    call assert_equal([s:b, 7, 6], [bufnr(), line('.'), col('.')])
    execute 'buffer ' .. s:c
  else
    call assert_equal('交付', g:received.query)
    call assert_match('2/3 open', g:received.title)
    call assert_equal([[s:a, 3, 3], [s:b, 7, 6]],
          \ map(copy(g:received.items), {_, row -> [row.bufnr, row.lnum, row.col]}))
    call assert_match('docs/计划 2.md.*交付.*明天', g:received.items[1].display)
    call assert_true(g:received.Validate(g:received.items[1]))
  endif
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  for s:skip in [s:outside, s:remote, s:large, s:binary, s:unlisted, s:c]
    call assert_equal({}, getbufvar(s:skip, 'simplemarkdown_tasks', {}))
  endfor
  let g:received = {}
  SimpleMarkdownProjectTasks! done
  call assert_equal(0, simplemarkdown#core#PendingCount(), 'both task indexes reused')
  if s:real
    call feedkeys("\<C-L>", 'xt')
    lclose
    call assert_equal([[s:a, 4, 3]], map(getloclist(s:win), {_, item -> [item.bufnr, item.lnum, item.col]}))
  else
    call assert_equal(3, len(g:received.items))
    call assert_match('work.md.*\[x\] done.*Ship', g:received.items[1].display)
  endif
  if s:real
    SimpleMarkdownProjectTasks
    call feedkeys("\<C-Q>", 'xt')
    cclose
    call assert_equal([[s:a, 3, 3, 'review'], [s:b, 7, 6, '交付 🚢']],
          \ map(getqflist(), {_, item -> [item.bufnr, item.lnum, item.col, item.text]}))
    let s:qf = getqflist({'id': 0, 'changedtick': 0})
  endif
  " A suspended picker must check the target again even with the same tick.
  SimpleMarkdownProjectTasks review
  if s:real
    call feedkeys("\<Esc>", 'xt')
  endif
  call setbufvar(s:a, 'vimrc_remote_read', {'pending': 1})
  if s:real
    SimpleFinderResume
    call feedkeys("\<C-Q>", 'xt')
    call assert_equal('SimpleFinder', bufname(), 'resumed export refused')
    call feedkeys("\<Esc>", 'xt')
  else
    call assert_false(g:received.Validate(g:received.items[0]))
  endif
  call setbufvar(s:a, 'vimrc_remote_read', {})
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  SimpleMarkdownProjectTasks review
  call setbufline(s:a, 3, '- [ ] changed')
  if s:real
    call feedkeys("\<CR>\<C-Q>", 'xt')
    call assert_equal('SimpleFinder', bufname(), 'stale row rejected')
    call feedkeys("\<Esc>", 'xt')
  else
    call assert_false(g:received.Validate(g:received.items[0]))
  endif
  call assert_equal(s:c, bufnr())
  call assert_equal(s:win, win_getid())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  let g:received = {}
  SimpleMarkdownProjectTasks changed
  call setbufline(s:b, 7, '> 1. [ ] modified')
  call s:Wait('simplemarkdown#core#PendingCount() == 0')
  call assert_equal({}, g:received, 'a changed hidden buffer invalidates the collection')
  call assert_equal(s:c, bufnr())
  " An oversized document stops collection, even with a warm index.
  let s:oversize = s:Source(s:root .. '/big.md', [repeat('a', 2 * 1024 * 1024)])
  let b:simplemarkdown_tasks = {'tick': b:changedtick, 'entries': [], 'toc': []}
  execute 'buffer ' .. s:c
  SimpleMarkdownProjectTasks
  call s:Wait('simplemarkdown#core#PendingCount() == 0')
  call assert_match('2 MiB', execute('SimpleMarkdownProjectTasks'))
  call assert_equal({}, g:received)
  call assert_equal(s:c, bufnr())
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  let g:simpleremote_workspace = {'id': 5, 'root': '/remote'}
  call assert_match('local', execute('SimpleMarkdownProjectTasks'))
  unlet g:simpleremote_workspace
  call assert_equal(['on disk'], readfile(s:root .. '/work.md'))
  call assert_equal(['on disk'], readfile(s:root .. '/docs/计划 2.md'))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call simplemarkdown#Stop()
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
