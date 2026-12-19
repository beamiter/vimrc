vim9script
# Live daemon, unopened directories and both result list types.
set nocompatible nomore hidden noswapfile encoding=utf-8
var repo = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set runtimepath^=' .. fnameescape(repo)
g:simpletree_daemon_path = repo .. '/target/debug/simpletree-daemon'
if !executable(g:simpletree_daemon_path)
  g:simpletree_daemon_path = repo .. '/lib/simpletree-daemon'
endif
g:simpletree_git_status = 0
g:simpletree_persist_width = 0
g:simpletree_auto_follow = 0
var base = tempname()
var root = base .. '/project'
var target = root .. '/deep/src/中文 [x].txt'
var top = root .. '/top.txt'
var dotfile = root .. '/.hidden.txt'
var other = root .. '/other.txt'
var outside = base .. '/elsewhere/escape.txt'
mkdir(root .. '/deep/src', 'p')
mkdir(base .. '/elsewhere', 'p')
for name in [target, top, other, outside, dotfile, root .. '/deep/src/neighbor.txt']
  writefile(['text'], name)
endfor
g:simpletree_state_file = base .. '/state.json'
g:simpletree_bookmarks_file = base .. '/bookmarks'
runtime plugin/simpletree.vim
g:filters = []
autocmd User SimpleTreeFilterChanged call add(g:filters, copy(g:simpletree_event))
var tree = 0

def Text(): string
  return join(getbufline(winbufnr(tree), 1, '$'), "\n")
enddef

def Await(name: string)
  for _ in range(200)
    if stridx(Text(), name) >= 0 && simpletree#TestGetState().loading_count == 0
      return
    endif
    sleep 20m
  endfor
  assert_report('timed out waiting for ' .. name .. ' in ' .. Text())
enddef

try
  var source = win_getid()
  setloclist(0, [{filename: other, lnum: 1}])
  execute 'SimpleTree ' .. fnameescape(root)
  tree = filter(getwininfo(), (_, w) => getbufvar(w.bufnr, '&filetype') ==# 'simpletree')[0].winid
  Await('top.txt')
  assert_notmatch('中文', Text())
  setqflist([{filename: top, lnum: 1}])
  SimpleTreeMarkQuickfix
  assert_equal([top], simpletree#ExternalMarkedPaths())

  var rows = [{filename: target, lnum: 1}, {filename: target, lnum: 2},
    {filename: outside, lnum: 1}, {filename: root .. '/deep', lnum: 1},
    {filename: top, lnum: 1, valid: 0}, {filename: root .. '/gone', lnum: 1}]
  if has('unix')
    # Use targets Vim has not already interned under their resolved name.
    writefile(['x'], base .. '/elsewhere/unseen.txt')
    system('ln -s ' .. shellescape(root .. '/deep/src/neighbor.txt') .. ' ' .. shellescape(root .. '/link'))
    system('ln -s ' .. shellescape(base .. '/elsewhere') .. ' ' .. shellescape(root .. '/away'))
    add(rows, {filename: root .. '/link', lnum: 1})
    add(rows, {filename: root .. '/away/unseen.txt', lnum: 1})
  endif
  setqflist(rows)
  var qf = getqflist({id: 0, idx: 0, changedtick: 0, items: 0})
  var ll = getloclist(source, {id: 0, idx: 0, changedtick: 0, items: 0})
  win_gotoid(tree)
  simpletree#TestSetFilter('top')
  feedkeys('gQ', 'xt')
  Await('中文')
  assert_notmatch('top.txt\|other.txt\|neighbor\|away\|link', Text())
  assert_match('deep', Text())
  assert_match('filter:quickfix(1)', simpletree#StatusLine())
  assert_equal('quickfix', simpletree#FilterSource())
  assert_equal('quickfix', g:filters[-1].source)
  assert_equal(1, g:filters[-1].count)
  assert_equal([top], simpletree#ExternalMarkedPaths())
  assert_false(bufloaded(qf.items[0].bufnr))
  assert_equal(tree, win_getid())

  # A refresh and a selection on a forced-open file do not persist expansion.
  search('中文')
  SimpleTreeRefresh
  Await('中文')
  assert_notmatch('other.txt', Text())
  feedkeys('gF', 'xt')
  Await('top.txt')
  assert_notmatch('中文', Text())
  assert_equal('', simpletree#FilterSource())
  assert_equal('', g:filters[-1].source)

  win_gotoid(source)
  SimpleTreeFilterQuickfix!
  Await('other.txt')
  assert_notmatch('top.txt\|deep', Text())
  assert_equal(source, win_getid())
  assert_equal('location', simpletree#FilterSource())
  assert_equal(qf, getqflist({id: 0, idx: 0, changedtick: 0, items: 0}))
  assert_equal(ll, getloclist(source, {id: 0, idx: 0, changedtick: 0, items: 0}))

  # Empty, over-limit or missing trees leave the current snapshot untouched.
  var before = len(g:filters)
  setqflist([])
  SimpleTreeFilterQuickfix
  g:simpletree_filter_max_results = 1
  setqflist([{filename: target, lnum: 1}, {filename: top, lnum: 1}])
  SimpleTreeFilterQuickfix
  tabnew
  SimpleTreeClearFilter
  SimpleTreeFilterQuickfix
  tabclose
  assert_equal(before, len(g:filters))
  assert_equal('location', simpletree#FilterSource())
  SimpleTreeRefresh
  Await('other.txt')
  assert_notmatch('top.txt\|deep', Text())
  SimpleTreeClearFilter
  Await('top.txt')
  assert_equal([top], simpletree#ExternalMarkedPaths())

  # H controls visibility without discarding the imported paths. Turning
  # hidden files off while on one must not trigger an automatic reveal.
  g:simpletree_filter_max_results = 500
  setqflist([{filename: dotfile, lnum: 1}, {filename: top, lnum: 1}])
  win_gotoid(tree)
  SimpleTreeFilterQuickfix
  Await('top.txt')
  assert_notmatch('hidden.txt', Text())
  feedkeys('H', 'xt')
  Await('hidden.txt')
  search('hidden.txt')
  feedkeys('H', 'xt')
  Await('top.txt')
  assert_notmatch('hidden.txt', Text())
  assert_equal(1, g:simpletree_hide_dotfiles)
  SimpleTreeClearFilter
  win_gotoid(source)

  # An imported list uses list entries even under the legacy filter mode.
  g:simpletree_filter_mode = 'loaded'
  setqflist([{filename: target, lnum: 1}])
  SimpleTreeFilterQuickfix
  Await('中文')
  simpletree#TestSetFilter('top')
  Await('top.txt')
  assert_equal('loaded', simpletree#FilterSource())
  assert_notmatch('中文', Text())
  SimpleTreeFilterQuickfix
  SimpleTreeClose
  assert_equal('', simpletree#FilterSource())
  execute 'SimpleTree ' .. fnameescape(root)
  tree = filter(getwininfo(), (_, w) => getbufvar(w.bufnr, '&filetype') ==# 'simpletree')[0].winid
  Await('top.txt')
  SimpleTreeFilterQuickfix
  Await('中文')
  simpletree#ExternalSetRoot(base .. '/elsewhere')
  Await('escape.txt')
  assert_equal('', simpletree#FilterSource())
catch
  assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  SimpleTreeClose
  simpletree#Stop()
  delete(base, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
