vim9script

set nocompatible nomore hidden noswapfile encoding=utf-8
const REPO = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set runtimepath^=' .. fnameescape(REPO)
g:simpletree_daemon_path = REPO .. '/target/debug/simpletree-daemon'
if !executable(g:simpletree_daemon_path)
  g:simpletree_daemon_path = REPO .. '/target/release/simpletree-daemon'
endif
g:simpletree_git_status = 0
g:simpletree_use_watcher = 0
g:simpletree_persist_width = 0
g:simpletree_auto_follow = 0
g:simpletree_auto_refresh = 0
const BASE = tempname()
const ROOT = BASE .. '/sub project'
const SOURCE = ROOT .. '/normal.txt'
const PARTIAL = ROOT .. '/deep/已暂存 [x].py'
const OLD_PATH = $PATH
mkdir(ROOT .. '/deep', 'p')
g:simpletree_state_file = BASE .. '/state.json'
g:simpletree_bookmarks_file = BASE .. '/bookmarks'
runtime plugin/simpletree.vim
g:filters = []
autocmd User SimpleTreeFilterChanged call add(g:filters, copy(g:simpletree_event))
var tree = 0

def Git(command: string)
  var msg = system('git -C ' .. shellescape(BASE) .. ' ' .. command)
  assert_equal(0, v:shell_error, msg)
enddef

def Text(): string
  return join(getbufline(winbufnr(tree), 1, '$'), "\n")
enddef

def Await(needle: string)
  for _ in range(300)
    var state = simpletree#TestGetState()
    if !simpletree#GitFilterPending() && state.loading_count == 0 && stridx(Text(), needle) >= 0
      return
    endif
    sleep 10m
  endfor
  assert_report('timeout waiting for ' .. needle .. ' in ' .. Text() .. ' ' .. execute('messages'))
enddef

try
  Git('init -q')
  Git('config status.relativePaths false')
  Git('config color.status always')
  Git('config status.branch true')
  for path in [SOURCE, PARTIAL, ROOT .. '/modified.txt', ROOT .. '/removed.txt', BASE .. '/outside']
    writefile(['base'], path)
  endfor
  writefile(['ignored.txt'], BASE .. '/.gitignore')
  Git('add .')
  Git('-c user.name=Test -c user.email=test@example.test commit -qm base')
  writefile(['index'], PARTIAL)
  Git('add ' .. shellescape(PARTIAL))
  Git('rm -q ' .. shellescape(ROOT .. '/removed.txt'))
  writefile(['worktree'], PARTIAL)
  writefile(['changed'], ROOT .. '/modified.txt')
  writefile(['changed'], BASE .. '/outside')
  writefile(['ignored'], ROOT .. '/ignored.txt')
  if has('unix')
    system('ln -s ' .. shellescape(BASE .. '/outside') .. ' ' .. shellescape(ROOT .. '/link'))
  endif
  execute 'edit ' .. fnameescape(SOURCE)
  setline(1, 'unsaved')
  var source = win_getid()
  setloclist(0, [{filename: PARTIAL, lnum: 1}])
  setqflist([{filename: SOURCE, lnum: 1}])
  var qf = getqflist({id: 0, changedtick: 0})
  var ll = getloclist(source, {id: 0, changedtick: 0})
  simpletree#Toggle(ROOT)
  tree = filter(getwininfo(), (_, w) => getbufvar(w.bufnr, '&filetype') ==# 'simpletree')[0].winid
  Await('normal.txt')
  SimpleTreeMarkQuickfix
  assert_equal([SOURCE], simpletree#ExternalMarkedPaths())
  # This file is newer than the directory cache.
  writefile(['untracked'], ROOT .. '/ new 中文.txt')
  win_gotoid(source)
  SimpleTreeFilterGit
  Await('已暂存')
  Await('new 中文')
  assert_match('modified.txt', Text())
  assert_notmatch('normal.txt\|ignored.txt\|outside\|removed.txt\|link', Text())
  assert_equal('git', simpletree#FilterSource())
  assert_equal(3, g:filters[-1].count)
  assert_equal('git', g:filters[-1].source)
  assert_equal(source, win_getid())
  assert_equal('unsaved', getline(1))
  assert_equal(['base'], readfile(SOURCE))
  win_gotoid(tree)
  feedkeys('gS', 'xt')
  Await('已暂存')
  assert_equal('staged', simpletree#FilterSource())
  assert_equal(1, g:filters[-1].count)
  assert_match('filter:staged(1)', simpletree#StatusLine())
  assert_notmatch('modified.txt\|new 中文', Text())
  assert_equal([SOURCE], simpletree#ExternalMarkedPaths())
  assert_equal(qf, getqflist({id: 0, changedtick: 0}))
  assert_equal(ll, getloclist(source, {id: 0, changedtick: 0}))

  var count_before = len(g:filters)
  g:simpletree_filter_max_results = 1
  feedkeys('gG', 'xt')
  Await('已暂存')
  assert_equal(count_before, len(g:filters))
  assert_equal('staged', simpletree#FilterSource())
  g:simpletree_filter_max_results = 500
  Git('reset -q')
  SimpleTreeFilterGit!
  Await('已暂存')
  assert_equal(count_before, len(g:filters))
  feedkeys('gF', 'xt')
  Await('normal.txt')
  assert_equal('', simpletree#FilterSource())
  assert_notmatch('已暂存', Text())
  assert_equal([SOURCE], simpletree#ExternalMarkedPaths())

  g:simpleremote_workspace = {name: 'test'}
  SimpleTreeFilterGit
  assert_false(simpletree#GitFilterPending())
  unlet g:simpleremote_workspace
  b:simpleremote_path = '/tmp/sample.txt'
  SimpleTreeFilterGit
  assert_false(simpletree#GitFilterPending())
  unlet b:simpleremote_path
  if has('unix')
    # Hold the stdout pipe open after the parent exits. Late rows must be
    # drained, and replacing or clearing the request must cancel ownership.
    mkdir(BASE .. '/bin')
    var git = BASE .. '/bin/git'
    writefile(['#!/bin/sh', '(sleep 0.15; echo " M modified.txt") &', 'exit 0'], git)
    setfperm(git, 'rwxr-xr-x')
    $PATH = BASE .. '/bin:' .. OLD_PATH
    SimpleTreeFilterGit
    assert_true(simpletree#GitFilterPending())
    Await('modified.txt')
    assert_equal('git', simpletree#FilterSource())
    assert_notmatch('normal.txt', Text())
    SimpleTreeClearFilter
    Await('normal.txt')
    SimpleTreeFilterGit
    SimpleTreeClearFilter
    sleep 250m
    assert_equal('', simpletree#FilterSource())
    writefile(['#!/bin/sh', 'echo " M modified.txt"', 'exit 2'], git)
    SimpleTreeFilterGit
    Await('normal.txt')
    assert_equal('', simpletree#FilterSource())
    writefile(['#!/bin/sh', '(sleep 0.15; echo " M modified.txt") &', 'exit 0'], git)
    SimpleTreeFilterGit
    SimpleTreeFilterQuickfix
    sleep 250m
    assert_equal('quickfix', simpletree#FilterSource())
    SimpleTreeFilterGit
    doautocmd <nomodeline> User SimpleRemoteConnecting
    assert_false(simpletree#GitFilterPending())
    SimpleTreeFilterGit
    simpletree#ExternalSetRoot(BASE, 'external', {git: false})
    SimpleTreeFilterGit
    assert_false(simpletree#GitFilterPending())
    sleep 250m
    assert_equal('', simpletree#FilterSource())
  endif
catch
  assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  $PATH = OLD_PATH
  SimpleTreeClose
  simpletree#Stop()
  delete(BASE, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qa!
