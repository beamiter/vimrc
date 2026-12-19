" Drive Git through the real daemon. The working directory is intentionally
" outside the project, with two literal pathspecs in the same subdirectory.
set nocompatible encoding=utf-8 hidden noswapfile nomore
let s:plugin = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:plugin)
let s:repo = tempname() .. ' 工作树'
call mkdir(s:repo .. '/src', 'p')
let s:git = 'git -C ' .. shellescape(s:repo) .. ' '
let s:live = s:repo .. '/src/[a] $HOME.txt'
let s:hidden = s:repo .. '/src/a $HOME.txt'
let s:disk = s:repo .. '/src/b:1.txt'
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
  call writefile(['base'], s:live)
  call writefile(['base'], s:hidden)
  call writefile(['gone', 'start', 'old', 'middle', 'end', 'delete'], s:disk)
  for name in ['binary', 'link', 'deleted', 'staged']
    call writefile(['base'], s:repo .. '/' .. name)
  endfor
  call s:Git('add -A')
  call s:Git('-c user.name=Test -c user.email=t@example.com -c commit.gpgSign=false commit -qm base')
  call writefile(['new staged text'], s:repo .. '/staged')
  call s:Git('add staged')
  call writefile(['untracked'], s:repo .. '/other')
  call writefile(["a\nb"], s:repo .. '/binary')
  call delete(s:repo .. '/deleted')
  if has('unix')
    call writefile(['other project'], s:outside)
    call delete(s:repo .. '/link')
    call system('ln -s ' .. shellescape(s:outside) .. ' ' .. shellescape(s:repo .. '/link'))
  endif
  call writefile(['start', 'new', 'middle', 'add one', 'add two', 'end'], s:disk)
  call writefile(['disk'], s:hidden)
  execute 'edit ' .. fnameescape(s:hidden)
  call setline(1, 'hidden')
  let s:hiddenbuf = bufnr()
  execute 'edit ' .. fnameescape(s:live)
  call append(1, '中文 live')
  let s:index = s:Git('write-tree')
  let s:source = [win_getid(), bufnr(), b:changedtick]
  call setloclist(0, [{'lnum': 1, 'text': 'preserve'}])
  call setqflist([], ' ', {'title': 'first', 'items': []})
  call setqflist([], ' ', {'title': 'second', 'items': []})
  silent colder
  SimpleGitProjectHunks
  call s:Wait('s:events == 1')
  call assert_equal(s:source, [win_getid(), bufnr(), b:changedtick])
  call assert_equal('preserve', getloclist(0)[0].text)
  call assert_equal('second', getqflist({'title': 0, 'nr': 2}).title)
  call assert_equal('project_hunks', getqflist({'context': 0}).context.simplegit)
  let s:qf = getqflist()
  call assert_equal(6, len(s:qf))
  call assert_equal([bufnr(), s:hiddenbuf], map(copy(s:qf[0:1]), 'v:val.bufnr'))
  call assert_match('add +1 -0  中文 live', s:qf[0].text)
  call assert_match('change +1 -1  hidden ← base', s:qf[1].text)
  call assert_equal(s:disk, fnamemodify(bufname(s:qf[2].bufnr), ':p'))
  call assert_false(bufloaded(s:qf[2].bufnr))
  call assert_equal([[2,2], [1,1], [1,1], [2,2], [4,5], [6,6]],
        \ map(copy(s:qf), '[v:val.lnum, v:val.end_lnum]'))
  call assert_equal({'old_start': 1, 'old_count': 1, 'new_start': 0, 'new_count': 0}, s:qf[2].user_data)
  call assert_match('delete +0 -1  gone', s:qf[2].text)
  call assert_match('add +2 -0  add one', s:qf[4].text)
  call assert_equal(s:index, s:Git('write-tree'))
  call assert_equal(['base'], readfile(s:live))
  call assert_equal(['disk'], readfile(s:hidden))
  if $SIMPLEGIT_TEST_FINDER ==# '1'
    execute 'set runtimepath^=' .. fnameescape(s:plugin .. '/../simplefinder')
    runtime plugin/simplefinder.vim
    SimpleFinderQuickfix delete
    call feedkeys("\<C-l>", 'xt')
    lclose
    call assert_equal([1, 6], map(getloclist(0), 'v:val.lnum'))
    call assert_equal(s:qf[2].user_data, getloclist(0)[0].user_data)
  endif
  let s:previous = s:events
  let g:simplegit_live_max_bytes = 0
  let s:meta = getqflist({'id': 0, 'changedtick': 0})
  SimpleGitProjectHunks
  call s:Wait('execute("messages") =~# "live diff limit"')
  call assert_equal(s:meta, getqflist({'id': 0, 'changedtick': 0}))
  let g:simplegit_live_max_bytes = 1048576
  SimpleGitProjectHunks
  call setqflist([{'lnum': 1, 'text': 'new list'}])
  call s:Wait('execute("messages") =~# "quickfix changed during review"')
  call assert_equal('new list', getqflist()[0].text)
  call assert_equal(s:previous, s:events)

  " A clean secondary worktree has no candidates. Once edited, its .git
  " file points at its own index. Neither result should reuse the main one.
  let s:linked = tempname() .. ' linked'
  call s:Git('worktree add --detach -q ' .. shellescape(s:linked) .. ' HEAD')
  execute 'edit ' .. fnameescape(s:linked .. '/staged')
  SimpleGitProjectHunks
  call s:Wait('execute("messages") =~# "No unstaged project hunks"')
  call assert_equal('new list', getqflist()[0].text)
  call setline(1, 'linked change')
  SimpleGitProjectHunks
  call s:Wait('s:events > s:previous')
  call assert_equal(1, len(getqflist()))
  call assert_equal(bufnr(), getqflist()[0].bufnr)
  call assert_match('linked change ← base', getqflist()[0].text)
  call assert_equal(['base'], readfile(s:linked .. '/staged'))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  SimpleGitDisable
  call delete(s:repo, 'rf')
  call delete(s:outside)
  if exists('s:linked') | call delete(s:linked, 'rf') | endif
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
