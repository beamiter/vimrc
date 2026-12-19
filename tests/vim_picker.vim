" Exercise the asynchronous hunk picker with a delayed daemon, or test the
" whole path with a real Git index and the adjacent SimpleFinder.
set nocompatible encoding=utf-8 hidden noswapfile nomore
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:real = $SIMPLEGIT_TEST_FINDER ==# '1'
let s:repo = tempname()
call mkdir(s:repo .. '/autoload', 'p')
let s:disk = ['first', 'old version', 'third', 'fourth', 'fifth', 'gone here', 'last']
call writefile(s:disk, s:repo .. '/sample.txt')
let g:simplegit_auto_enable = 0
let g:simplegit_line_blame = 0
let g:simplegit_watch = 0
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 38
let g:received = {}

function! s:Visible() abort
  return s:real ? bufname() ==# 'SimpleFinder' : !empty(g:received)
endfunction

function! s:Wait() abort
  for i in range(500)
    if s:Visible()
      return
    endif
    sleep 10m
  endfor
  throw 'No Git picker ' .. execute('messages')
endfunction

try
  if s:real
    let s:git = 'git -C ' .. shellescape(s:repo) .. ' '
    call system(s:git .. 'init -q && ' .. s:git .. 'add -- sample.txt')
    call assert_equal(0, v:shell_error)
    let s:index = system(s:git .. 'write-tree')
    let g:simplegit_daemon_path = s:root .. '/lib/simplegit-daemon'
    call assert_true(executable(g:simplegit_daemon_path))
    execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
    runtime plugin/simplefinder.vim
  else
    call mkdir(s:repo .. '/.git')
    let g:simplegit_daemon_path = s:root .. '/tests/simplegit_fake_daemon.py'
    let $SIMPLEGIT_FAKE_LOG = s:repo .. '/requests'
    let $SIMPLEGIT_FAKE_STATUS_ROOT = s:repo
    let $SIMPLEGIT_FAKE_CAPS = 'repository_file_ops,changed_search'
    let $SIMPLEGIT_FAKE_STATUS_DELAYS = '0,0,150,0,150,0,150,150,150'
    let $SIMPLEGIT_FAKE_STATUS_ENTRIES = json_encode([[
          \ {'xy': 'M.', 'path': 'sample.txt'}, {'xy': 'uUU', 'path': 'conflict.txt'},
          \ {'xy': '??', 'path': 'untracked.txt'}]])
    let $SIMPLEGIT_FAKE_HUNKS_DELAY_MS = '120'
    let $SIMPLEGIT_FAKE_HUNKS = json_encode([
          \ {'old_start': 2, 'old_count': 1, 'new_start': 2, 'new_count': 1,
          \  'lines': ['@@ -2 +2 @@', "-old version\r", '+unsaved 中文']},
          \ {'old_start': 6, 'old_count': 1, 'new_start': 5, 'new_count': 0,
          \  'lines': ['@@ -6 +5,0 @@', '-gone here']}])
    call writefile(['function! simplefinder#Pick(spec) abort',
          \ '  let g:received = deepcopy(a:spec)', 'endfunction'],
          \ s:repo .. '/autoload/simplefinder.vim')
    execute 'source ' .. fnameescape(s:repo .. '/autoload/simplefinder.vim')
  endif
  runtime plugin/simplegit.vim
  call assert_false(empty(maparg('<Plug>(simplegit-pick-hunk)', 'n')))
  SimpleGitEnable
  execute 'edit ' .. fnameescape(s:repo .. '/sample.txt')
  let s:buf = bufnr()
  call setline(2, 'unsaved 中文')
  call deletebufline(s:buf, 6)
  call cursor(1, 1)
  let s:qf = getqflist()
  SimpleGitPickStatus staged
  call s:Wait()
  if s:real
    call assert_match('sample.txt', getline(4))
    call feedkeys("\<CR>", 'xt')
    call assert_equal(s:buf, bufnr())
    call assert_equal('unsaved 中文', getline(2))
    SimpleGitPickStatus staged
    call s:Wait()
    call feedkeys("\<C-l>", 'xt')
    lclose
    call assert_match('staged.*sample.txt', getloclist(0)[0].text)
    call assert_equal(s:buf, getloclist(0)[0].bufnr)
  else
    call assert_equal('staged', g:received.query)
    call assert_match('staged', g:received.items[0].display)
    call assert_match('conflict', g:received.items[1].display)
    call assert_match('conflict.*conflict.txt', g:received.items[1].text)
    call assert_match('untracked', g:received.items[2].display)
    call writefile(['disk'], s:repo .. '/untracked.txt')
    let s:other = bufadd(s:repo .. '/untracked.txt')
    call bufload(s:other)
    call setbufline(s:other, 1, 'unsaved in hidden buffer')
    set nohidden
    let s:count = winnr('$')
    call g:received.Accept(g:received.items[2], 'edit')
    call assert_equal(s:count + 1, winnr('$'))
    call assert_equal(s:other, bufnr())
    call assert_equal('unsaved in hidden buffer', getline(1))
    set hidden
    close
    call assert_equal(s:buf, bufnr())
    call assert_equal('unsaved 中文', getline(2))
    call assert_equal(s:repo .. '/sample.txt', g:received.items[0].path)
    let g:received = {}
    " Opening the picker from the scratch view addresses its repository,
    " even when the working directory points somewhere else.
    SimpleGitStatus
    for s:i in range(300)
      if bufname() ==# 'simplegit://status' | break | endif
      sleep 10m
    endfor
    call assert_match('fake-2', getline(1))
    SimpleGitStatus
    SimpleGitPickStatus staged
    call s:Wait()
    sleep 250m
    call assert_match('fake-3', getline(1), 'picker invalidated a pending refresh')
    let s:requests = map(readfile($SIMPLEGIT_FAKE_LOG), 'json_decode(v:val)')
    let s:statuses = filter(s:requests, 'v:val.type ==# "status"')
    call assert_equal(s:repo, s:statuses[-1].path)
    let g:received = {}
    SimpleGitPickStatus conflict
    SimpleGitStatus
    call s:Wait()
    call assert_equal('conflict', g:received.query)
    call assert_match('fake-6', getline(1), 'refresh invalidated a pending picker')
    close
    let g:received = {}
    SimpleGitGrepChanged unsaved
    call setqflist([], ' ', {'title': 'newer', 'items': []})
    let s:latest = getqflist({'id': 0, 'changedtick': 0})
    sleep 250m
    call assert_equal(s:latest, getqflist({'id': 0, 'changedtick': 0}))
    SimpleGitGrepChanged unsaved
    call setline(2, 'unsaved change')
    sleep 250m
    call assert_equal(s:latest, getqflist({'id': 0, 'changedtick': 0}))
    call setline(2, 'unsaved 中文')
    SimpleGitGrepChanged unsaved
    split
    sleep 250m
    call assert_equal(s:latest, getqflist({'id': 0, 'changedtick': 0}))
    close
  endif
  SimpleGitPickHunk unsaved
  call s:Wait()
  if s:real
    call assert_match('unsaved', getline(4))
    let s:popup = popup_list()[0]
    let s:diff = getbufline(winbufnr(s:popup), 1, '$')
    call assert_true(index(s:diff, '-old version') >= 0, string(s:diff))
    call assert_true(index(s:diff, '+unsaved 中文') >= 0, string(s:diff))
    call assert_equal('diff', getbufvar(winbufnr(s:popup), '&syntax'))
    call feedkeys("\<CR>", 'xt')
    call assert_equal([s:buf, 2], [bufnr(), line('.')])
    SimpleGitPickHunk gone
    call s:Wait()
    call assert_match('delete', getline(4))
    call assert_match('-gone here', join(getbufline(winbufnr(popup_list()[0]), 1, '$')))
    call feedkeys("\<CR>", 'xt')
    call assert_equal([s:buf, 5], [bufnr(), line('.')])
    if get(g:, 'simplefinder_pick_validate', 0)
      SimpleFinderResume
      call feedkeys("\<C-l>", 'xt')
      lclose
      let s:delete = getloclist(0)
      call assert_equal(1, len(s:delete))
      call assert_equal(0, s:delete[0].user_data.new_count)
      call simplegit#OnBufWrite()
      SimpleFinderResume
      call feedkeys("\<C-q>\<CR>", 'xt')
      call assert_equal('SimpleFinder', bufname(), 'recomputed index invalidates old hunks')
      call assert_equal(s:qf, getqflist())
      call feedkeys("\<Esc>", 'xt')
    endif
    SimpleGitHunkList
    for s:i in range(300)
      if getloclist(0, {'title': 0}).title =~# 'SimpleGit unstaged' | break | endif
      sleep 10m
    endfor
    call assert_equal([2, 5], map(getloclist(0), 'v:val.lnum'))
    call assert_match('unsaved 中文', getloclist(0)[0].text)
    call assert_equal(0, getloclist(0)[1].user_data.new_count)
    if exists('s:delete')
      call assert_equal(s:delete[0], getloclist(0)[1])
    endif
    call assert_equal(s:index, system(s:git .. 'write-tree'))
  else
    call assert_equal('unsaved', g:received.query)
    call assert_equal(2, len(g:received.items))
    call assert_equal('-old version', g:received.items[0].preview_lines[1])
    call assert_equal(b:changedtick, g:received.items[0].changedtick)
    call assert_match('delete.*gone', g:received.items[1].display)
    call assert_equal(5, g:received.items[1].lnum)
    let g:received = {}
    SimpleGitPickHunk
    split
    sleep 350m
    call assert_false(s:Visible(), 'late results cannot steal a different split')
    close
    SimpleGitPickHunk
    call setline(1, 'modified again')
    sleep 350m
    call assert_false(s:Visible(), 'editing invalidates the pending picker')
    call setloclist(0, [], ' ', {'title': 'retain', 'items': []})
    let s:current = getloclist(0, {'id': 0, 'changedtick': 0})
    SimpleGitHunkList
    call setline(1, 'edited during request')
    sleep 350m
    call assert_equal(s:current, getloclist(0, {'id': 0, 'changedtick': 0}))
    let g:simplegit_live_max_bytes = 0
    SimpleGitPickHunk
    sleep 350m
    call assert_false(s:Visible(), 'no disk fallback for unsaved text')
    SimpleGitHunkList
    sleep 350m
    call assert_equal(s:current, getloclist(0, {'id': 0, 'changedtick': 0}),
          \ 'an oversized unsaved buffer cannot publish an on-disk hunk list')
  endif
  call assert_equal(s:disk, readfile(s:repo .. '/sample.txt'))
  call assert_equal(s:qf, getqflist())
finally
  SimpleGitDisable
  call delete(s:repo, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
