" A real repository with pathspec punctuation and a file rename. The
" standalone gate captures the picker API. vim-finder drives real keypresses.
set nocompatible encoding=utf-8 hidden noswapfile nomore columns=132
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:finder = $SIMPLEGIT_TEST_FINDER ==# '1'
let s:tmp = tempname()
let s:repo = s:tmp .. '/项目 demo'
let s:source = s:repo .. '/[x] 内容.py'
call mkdir(s:repo, 'p')
call mkdir(s:tmp .. '/autoload')
let s:git = 'git -C ' .. shellescape(s:repo) .. ' '
let g:simplegit_auto_enable = 0
let g:simplegit_line_blame = 0
let g:simplegit_watch = 0
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 38
let g:simplegit_daemon_path = s:root .. '/target/debug/simplegit-daemon'
let g:received = {}
function! s:Visible() abort
  return s:finder ? bufname() ==# 'SimpleFinder' : !empty(g:received)
endfunction

function! s:Wait(show) abort
  for i in range(600)
    if a:show ? bufname() =~# '^simplegit://commit ' : s:Visible()
      return
    endif
    sleep 10m
  endfor
  throw 'missing picker or commit ' .. execute('messages')
endfunction

function! s:Git(args) abort
  let text = system(s:git .. a:args)
  if v:shell_error | throw text | endif
  return trim(text)
endfunction

try
  call s:Git('init -q')
  call s:Git('config user.name "Demo Author"')
  call s:Git('config user.email "picker@example.com"')
  call s:Git('config commit.gpgsign false')
  call writefile(['original'], s:repo .. '/old.py')
  call s:Git('add old.py')
  call s:Git('commit -qm ' .. shellescape('旧版 first |let g:injected=1'))
  let s:first = s:Git('rev-parse HEAD')
  call s:Git('mv old.py ' .. shellescape(s:source))
  call s:Git('commit -qm "renamed"')
  call s:Git('branch topic/example')
  call s:Git('tag -a release -m annotated')
  call writefile(['other'], s:repo .. '/unrelated.txt')
  call s:Git('add unrelated.txt')
  call s:Git('commit -qm "separate"')
  let s:latest = s:Git('rev-parse --short HEAD')
  let s:index = s:Git('write-tree')
  if s:finder
    execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
    runtime plugin/simplefinder.vim
  else
    call writefile(['function! simplefinder#Pick(spec) abort',
          \ '  let g:received = deepcopy(a:spec)', 'endfunction'],
          \ s:tmp .. '/autoload/simplefinder.vim')
    execute 'source ' .. fnameescape(s:tmp .. '/autoload/simplefinder.vim')
  endif
  runtime plugin/simplegit.vim
  runtime plugin/simplegit.vim
  call assert_match('SimpleGitPickLog!', maparg('<Plug>(simplegit-pick-file-log)', 'n'))
  execute 'edit ' .. fnameescape(s:source)
  let s:owner = win_getid()
  let s:origin = bufnr()
  call setline(1, 'unsaved')
  set nohidden autowriteall
  let s:qf = getqflist({'id': 0, 'changedtick': 0})
  if !s:finder
    SimpleGitPickLog
    call assert_false(simplegit#core#IsRunning())
    let g:simplefinder_pick_validate = 1
  endif
  SimpleGitPickLog separate
  call s:Wait(0)
  if s:finder
    call assert_match('separate', getline(4))
    call assert_match('Demo Author', join(getbufline(winbufnr(popup_list()[0]), 1, '$')))
    call feedkeys("\<C-q>\<CR>", 'xt')
  else
    call assert_equal('separate', g:received.query)
    call assert_equal(3, len(g:received.items))
    call assert_equal(s:latest, g:received.items[0].sha)
    call assert_match('separate.*Demo Author.*HEAD', g:received.items[0].display)
    call g:received.Accept(g:received.items[0], 'edit')
  endif
  call s:Wait(1)
  call assert_match('^commit ' .. s:latest, getline(1))
  call assert_false(&modifiable)
  close
  call assert_equal(s:owner, win_getid())
  let g:received = {}
  SimpleGitPickLog! 旧版
  call s:Wait(0)
  if s:finder
    call assert_match('旧版', getline(4))
    call feedkeys("\<CR>", 'xt')
  else
    call assert_equal('旧版', g:received.query)
    call assert_equal(2, len(g:received.items))
    call assert_equal(s:first, g:received.items[1].sha)
    call assert_match('旧版 first', g:received.items[1].search)
    call g:received.Accept(g:received.items[1], 'edit')
  endif
  call s:Wait(1)
  call assert_match('^commit ' .. s:first, getline(1))
  close
  call assert_equal(s:origin, bufnr())
  call assert_equal('unsaved', getline(1))
  call assert_true(&modified)
  call assert_equal(['original'], readfile(s:source))
  call assert_equal(s:index, s:Git('write-tree'))
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call assert_false(exists('g:injected'))
  if s:finder
    let b:vimrc_remote_read = {'pending': 1}
    SimpleFinderResume
    call feedkeys("\<CR>", 'xt')
    call assert_equal('SimpleFinder', bufname(), 'stale commit cannot be opened')
    call feedkeys("\<Esc>", 'xt')
    unlet b:vimrc_remote_read
  endif
  let g:received = {}
  call assert_match('SimpleGitPickDiff', maparg('<Plug>(simplegit-pick-diff)', 'n'))
  SimpleGitPickDiff release
  call s:Wait(0)
  if s:finder
    call assert_match('tags/release', getline(4))
    call feedkeys("\<CR>", 'xt')
  else
    call assert_equal('release', g:received.query)
    let s:tags = filter(copy(g:received.items), {_, row -> row.display =~# '^tags/release'})
    call assert_equal(1, len(s:tags))
    call assert_match('heads/topic/example', join(map(copy(g:received.items), 'v:val.display')))
    call g:received.Accept(s:tags[0], 'edit')
  endif
  for i in range(500)
    if &filetype ==# 'simplegitref' | break | endif
    sleep 10m
  endfor
  if &filetype !=# 'simplegitref' | throw 'comparison missing: ' .. execute('messages') | endif
  call assert_equal(2, winnr('$'))
  call assert_equal(2, tabpagenr('$'))
  call assert_true(&diff && &readonly && !&modifiable)
  call assert_equal('unsaved', getline(1))
  call assert_equal(['original'], getbufline(winbufnr(1), 1, '$'))
  call assert_false(getbufvar(winbufnr(1), '&modifiable'))
  call feedkeys('q', 'xt')
  call assert_equal(s:owner, win_getid())
  call assert_equal(s:origin, bufnr())
  call assert_false(&diff)
  call assert_equal('unsaved', getline(1))
  call assert_true(&modified)
  call assert_equal(['original'], readfile(s:source))
  call assert_equal(s:index, s:Git('write-tree'))
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  if s:finder
    let b:vimrc_remote_read = {'pending': 1}
    SimpleFinderResume
    call feedkeys("\<CR>", 'xt')
    call assert_equal('SimpleFinder', bufname(), 'stale comparison cannot be opened')
    call feedkeys("\<Esc>", 'xt')
    unlet b:vimrc_remote_read
  else
    call setline(1, 'changed')
    call assert_false(g:received.Validate(s:tags[0]))
    call g:received.Accept(s:tags[0], 'edit')
    call assert_equal(1, tabpagenr('$'))
    call setline(1, 'unsaved')
    let g:simplegit_log_limit = 1
    let g:received = {}
    SimpleGitPickLog separate|let g:injected=1
    call s:Wait(0)
    call assert_equal(1, len(g:received.items))
    call assert_equal('separate|let g:injected=1', g:received.query)
    call assert_false(exists('g:injected'))
    let s:item = g:received.items[0]
    call assert_true(g:received.Validate(s:item))
    let b:simpleremote_path = '/remote/a'
    call assert_false(g:received.Validate(s:item))
    unlet b:simpleremote_path
    let s:cwd = getcwd()
    execute 'lcd ' .. fnameescape(s:tmp)
    call assert_false(g:received.Validate(s:item))
    execute 'lcd ' .. fnameescape(s:cwd)
    call assert_true(g:received.Validate(s:item))
  endif
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  set noautowriteall
  SimpleGitDisable
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
