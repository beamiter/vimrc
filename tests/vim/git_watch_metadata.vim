" Real Vim + native daemon: a linked worktree has metadata outside its watch.
set nocompatible nomore
let s:repo = fnamemodify(expand('<sfile>'), ':p:h:h:h')
execute 'set runtimepath^=' .. fnameescape(s:repo)
let g:simpleline_daemon_path = s:repo .. '/target/debug/simpleline-daemon'
if !executable(g:simpleline_daemon_path) || !executable('git')
  call writefile(['FAIL tests/vim/git_watch_metadata.vim: build simpleline-daemon and install Git'], '/dev/stderr')
  cquit
endif
let s:base = tempname()
let s:main = s:base .. '/main'
let s:linked = s:base .. '/linked'
call mkdir(s:main, 'p')
let g:simpleline_auto_enable = 0
let g:simpleline_git_provider = 'daemon'
let g:simpleline_git_enabled = 1
let g:simpleline_git_interval = 250
let g:simpleline_nerdfont = 0
runtime plugin/simpleline.vim

function! s:Git(directory, ...) abort
  let l:cmd = 'git -C ' .. shellescape(a:directory) .. ' '
        \ .. join(map(copy(a:000), 'shellescape(v:val)'), ' ')
  let l:out = systemlist(l:cmd)
  if v:shell_error
    throw l:cmd .. ': ' .. join(l:out, ' ')
  endif
  return l:out
endfunction

function! s:Until(Check, description) abort
  for l:i in range(240)
    if call(a:Check, [])
      return
    endif
    sleep 10m
  endfor
  call assert_report(a:description .. ': ' .. simpleline#ActiveStatusline())
endfunction

try
  call s:Git(s:main, 'init', '-q', '-b', 'main')
  call writefile(['stable'], s:main .. '/tracked.txt')
  call s:Git(s:main, 'add', 'tracked.txt')
  call s:Git(s:main, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
        \ '-c', 'commit.gpgsign=false', 'commit', '-qm', 'base')
  call s:Git(s:main, 'branch', 'metadata-alternate')
  call s:Git(s:main, 'worktree', 'add', '-q', '-b', 'metadata-linked', s:linked)
  let s:gitdir = s:Git(s:linked, 'rev-parse', '--absolute-git-dir')[0]
  call assert_equal(-1, stridx(s:gitdir, s:linked .. '/'))
  execute 'edit ' .. fnameescape(s:linked .. '/tracked.txt')
  call simpleline#Enable()
  call s:Until({-> simpleline#ActiveStatusline() =~# 'metadata-linked'}, 'initial linked branch')
  call s:Until({-> execute('SimpleLineHealth') =~# 'off\|refused\|this one watched'},
        \ 'watch decision observed')
  call assert_match('this one polled', execute('SimpleLineHealth'),
        \ 'an incomplete watch must not stop polling')
  call assert_match('1 refused', execute('SimpleLineHealth'),
        \ 'the native daemon explicitly refuses the linked worktree watch')

  let s:before = readfile(s:linked .. '/tracked.txt', 'b')
  sleep 400m
  call s:Git(s:main, '--git-dir=' .. s:gitdir, 'symbolic-ref', 'HEAD', 'refs/heads/metadata-alternate')
  " Do not touch the linked checkout after writing HEAD, even for a read:
  " access notifications would give a granted worktree watch a false positive.
  call s:Until({-> simpleline#ActiveStatusline() =~# 'metadata-alternate'},
        \ 'normal timer must see an external metadata-only change')
  call assert_equal(['metadata-alternate'], s:Git(s:linked, 'branch', '--show-current'))
  call assert_equal(['main'], s:Git(s:main, 'branch', '--show-current'))
  call assert_equal(s:before, readfile(s:linked .. '/tracked.txt', 'b'))
catch
  call assert_report(v:exception .. ' @ ' .. v:throwpoint)
endtry

call simpleline#Disable()
call delete(s:base, 'rf')
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
