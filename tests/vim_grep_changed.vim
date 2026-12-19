" Search a real Git status, including a tracked buffer with no disk change.
set nocompatible encoding=utf-8 hidden noswapfile nomore
let s:plugin = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:plugin)
let s:repo = tempname() .. ' 中'
call mkdir(s:repo .. '/src', 'p')
let s:git = 'git -C ' .. shellescape(s:repo) .. ' '
let s:live = s:repo .. '/src/[a] $HOME:3.txt'
let s:other = s:repo .. '/src/a $HOME:3.txt'
let s:renamed = s:repo .. '/new 名字:42'
let s:outside = tempname()
let g:simplegit_auto_enable = 0
let g:simplegit_line_blame = 0
let g:simplegit_watch = 0
let g:simplegit_daemon_path = s:plugin .. '/target/debug/simplegit-daemon'
if !executable(g:simplegit_daemon_path)
  let g:simplegit_daemon_path = s:plugin .. '/lib/simplegit-daemon'
endif
let s:events = 0
autocmd User SimpleResultsChanged let s:events += 1
autocmd User SimpleResultsChanged throw 'broken observer'
runtime plugin/simplegit.vim

function! s:Git(command) abort
  let out = system(s:git .. a:command)
  if v:shell_error | throw a:command .. ': ' .. out | endif
  return out
endfunction

function! s:Wait(condition) abort
  for i in range(400)
    if eval(a:condition) | return | endif
    sleep 10m
  endfor
  throw 'timeout ' .. a:condition .. ' ' .. execute('messages')
endfunction

try
  call s:Git('init -q')
  call writefile(['ignore.me'], s:repo .. '/.gitignore')
  call writefile(['saved'], s:live)
  call writefile(['needle.+ untouched'], s:other)
  call writefile(['needle.+ renamed'], s:repo .. '/old')
  call writefile(['needle.+ deleted'], s:repo .. '/gone')
  call writefile(['saved'], s:repo .. '/src/hidden')
  call s:Git('add -A')
  call s:Git('-c user.name=Test -c user.email=t@example.com -c commit.gpgSign=false commit -qm base')
  call s:Git('mv old ' .. shellescape('new 名字:42'))
  call delete(s:repo .. '/gone')
  call mkdir(s:repo .. '/untracked')
  call writefile(["needle.+ new\r"], s:repo .. '/untracked/a.txt')
  call writefile(["needle.+\nbinary"], s:repo .. '/untracked/b.bin')
  call writefile(['needle.+ secret'], s:outside)
  if has('unix')
    call system('ln -s ' .. shellescape(s:outside) .. ' ' .. shellescape(s:repo .. '/link'))
  endif
  call writefile(['ignored'], s:repo .. '/ignore.me')
  execute 'edit ' .. fnameescape(s:repo .. '/ignore.me')
  call setline(1, 'needle.+ ignored')
  call writefile(['needle.+ disk'], s:repo .. '/src/hidden')
  execute 'edit ' .. fnameescape(s:repo .. '/src/hidden')
  call setline(1, 'needle.+ hidden')
  execute 'edit ' .. fnameescape(s:live)
  call setline(1, '  中 needle.+ needle.+')
  let s:index = s:Git('write-tree')
  let s:source = [win_getid(), bufnr(), b:changedtick]
  let @/ = 'keep'
  call setqflist([], ' ', {'title': 'before', 'items': []})
  call setqflist([], ' ', {'title': 'after', 'items': []})
  silent colder
  SimpleGitGrepChanged! needle.+
  call s:Wait('s:events == 1')
  call assert_equal(s:source, [win_getid(), bufnr(), b:changedtick])
  call assert_equal('keep', @/)
  call assert_equal('after', getqflist({'title': 0, 'nr': 2}).title)
  let s:qf = getqflist()
  call assert_equal(['needle.+ renamed', '  中 needle.+ needle.+', 'needle.+ hidden', 'needle.+ new'],
        \ map(copy(s:qf), 'v:val.text'))
  call assert_equal(s:renamed, fnamemodify(bufname(s:qf[0].bufnr), ':p'))
  call assert_false(bufloaded(s:qf[0].bufnr))
  call assert_equal([bufnr(), 1, 7, 1, 15], [s:qf[1].bufnr, s:qf[1].lnum, s:qf[1].col,
        \ s:qf[1].end_lnum, s:qf[1].end_col])
  call assert_equal({'vimrc_grep': v:true, 'line': getline(1), 'matches': [[6, 14], [15, 23]]},
        \ s:qf[1].user_data)
  if $SIMPLEGIT_TEST_FINDER ==# '1'
    execute 'set runtimepath^=' .. fnameescape(s:plugin .. '/../simplefinder')
    runtime plugin/simplefinder.vim
    SimpleFinderQuickfix needle
    call feedkeys("\<C-l>", 'xt')
    lclose
    call assert_equal(4, len(getloclist(0)))
    if isdirectory(s:plugin .. '/../simplemulti')
      execute 'set runtimepath^=' .. fnameescape(s:plugin .. '/../simplemulti')
      runtime plugin/simplemulti.vim
      if exists(':SimpleMultiFromQuickfix') == 2
        SimpleMultiFromQuickfix!
        call assert_equal(['needle.+', 'needle.+'], simplemulti#SelectionTexts())
        SimpleMultiClear
      endif
    endif
    let s:tree = s:plugin .. '/../simpletree'
    if executable(s:tree .. '/tests/fake_tree_daemon.py')
      execute 'set runtimepath^=' .. fnameescape(s:tree)
      let g:simpletree_daemon_path = s:tree .. '/tests/fake_tree_daemon.py'
      let g:simpletree_git_status = 0
      let g:simpletree_persist_width = 0
      let g:simpletree_state_file = tempname()
      let g:simpletree_bookmarks_file = tempname()
      runtime plugin/simpletree.vim
      if exists(':SimpleTreeMarkQuickfix') == 2
        execute 'SimpleTree ' .. s:repo
        SimpleTreeMarkQuickfix
        call assert_equal([s:renamed, s:live, s:repo .. '/src/hidden', s:repo .. '/untracked/a.txt'],
              \ simpletree#ExternalMarkedPaths())
        SimpleTreeClose
        call simpletree#Stop()
        call assert_equal(s:source[0], win_getid())
      endif
    endif
  endif
  let s:meta = getqflist({'id': 0, 'changedtick': 0})
  SimpleGitGrepChanged untouched\|ignored\|deleted\|secret\|disk\|binary
  call s:Wait('execute("messages") =~# "No matching lines"')
  SimpleGitGrepChanged \(
  call assert_equal(s:meta, getqflist({'id': 0, 'changedtick': 0}))
  call writefile([repeat('x', 4097), repeat('x', 257), 'xx'], s:repo .. '/many')
  SimpleGitGrepChanged x
  call s:Wait('getqflist({"id": 0}).id != s:meta.id')
  call assert_equal([v:true, v:true, v:false],
        \ map(getqflist(), 'get(v:val.user_data, "truncated", v:false)'))
  call assert_equal([[0, 1], [1, 2]], getqflist()[2].user_data.matches)
  let s:meta = getqflist({'id': 0, 'changedtick': 0})
  SimpleGitGrepChanged ^xx\zs$
  call s:Wait('getqflist({"id": 0}).id != s:meta.id')
  call assert_equal(1, len(getqflist()))
  call assert_equal({'vimrc_grep': v:true, 'truncated': v:true}, getqflist()[0].user_data)
  let s:meta = getqflist({'id': 0, 'changedtick': 0})
  call writefile(repeat(['overflow'], 2001), s:repo .. '/many')
  SimpleGitGrepChanged overflow
  call s:Wait('execute("messages") =~# "more than 2000 matching lines"')
  call assert_equal(s:meta, getqflist({'id': 0, 'changedtick': 0}))
  call assert_equal(s:index, s:Git('write-tree'))
  call assert_equal(['saved'], readfile(s:live))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  SimpleGitDisable
  call delete(s:repo, 'rf')
  call delete(s:outside)
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
