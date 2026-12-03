vim9script
# Real Git and native filesystem events from outside the current view.
set nocompatible
set nomore
set lines=60 columns=180

var repo = fnamemodify(expand('<sfile>:p:h'), ':h')
var daemon = repo .. '/target/debug/simpletree-daemon'
var base = resolve(tempname())
var project = base .. '/project'
var linked = base .. '/linked'
var subtree = project .. '/subtree'
var linked_subtree = linked .. '/subtree'
var leaf = subtree .. '/leaf.txt'
var linked_leaf = linked_subtree .. '/leaf.txt'

g:simpletree_daemon_path = daemon
g:simpletree_persist_width = 0
g:simpletree_persist_state = 0
g:simpletree_git_status = 0
g:simpletree_auto_refresh = 0
g:simpletree_git_ignore = 1
g:simpletree_use_watcher = 1
g:simpletree_bookmarks_file = base .. '/bookmarks'
execute 'set runtimepath^=' .. fnameescape(repo)
runtime plugin/simpletree.vim

def Vars(): dict<any>
  var sid = getscriptinfo({name: 'autoload/simpletree.vim'})[0].sid
  return getscriptinfo({sid: sid})[0].variables
enddef

def WaitFor(Cond: func(): bool): bool
  for _ in range(160)
    if Cond()
      return true
    endif
    sleep 50m
  endfor
  return Cond()
enddef

def Row(path: string): number
  var rows = Vars().s_line_index
  for i in range(len(rows))
    if get(rows[i], 'path', '') ==# path
      return i + 1
    endif
  endfor
  return 0
enddef

def Git(dir: string, args: string): string
  var output = system('git -C ' .. shellescape(dir) .. ' ' .. args)
  assert_equal(0, v:shell_error, output)
  return trim(output)
enddef

try
  mkdir(subtree, 'p')
  Git(project, 'init -q')
  Git(project, '-c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m init')
  Git(project, 'worktree add -q --detach ' .. shellescape(linked))
  mkdir(linked_subtree, 'p')
  writefile(['main'], leaf)
  writefile(['linked'], linked_leaf)
  mkdir(project .. '/.git/info', 'p')
  var exclude = Git(linked, 'rev-parse --path-format=absolute --git-path info/exclude')
  assert_equal(project .. '/.git/info/exclude', exclude)

  execute 'SimpleTree ' .. fnameescape(subtree)
  assert_true(WaitFor(() => Row(leaf) > 0), 'initial main-worktree leaf missing')
  assert_true(index(simpletree#TestGetState().caps, 'watch-ignore-policy') >= 0,
    'native external policy watcher required')

  var parent_policy = project .. '/.gitignore'
  writefile(['subtree/leaf.txt'], parent_policy)
  assert_true(WaitFor(() => Row(leaf) == 0), 'policy above the visible root did not apply')
  delete(parent_policy)
  assert_true(WaitFor(() => Row(leaf) > 0), 'deleting parent policy did not restore the leaf')

  writefile(['subtree/leaf.txt'], exclude)
  assert_true(WaitFor(() => Row(leaf) == 0), 'main worktree ignored the common exclude notification')
  writefile([], exclude)
  assert_true(WaitFor(() => Row(leaf) > 0), 'main worktree did not restore the leaf')

  assert_true(simpletree#ExternalSetRoot(linked_subtree, 'watch-policy-test'))
  assert_true(WaitFor(() => Row(linked_leaf) > 0), 'initial linked-worktree leaf missing')
  writefile(['subtree/leaf.txt'], exclude)
  assert_true(WaitFor(() => Row(linked_leaf) == 0), 'linked worktree ignored the common exclude notification')
  delete(exclude)
  assert_true(WaitFor(() => Row(linked_leaf) > 0), 'linked worktree did not restore the leaf')
catch
  assert_report('unexpected exception: ' .. v:exception .. ' @ ' .. v:throwpoint)
endtry

silent! SimpleTreeClose
delete(base, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
