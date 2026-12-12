vim9script

set nomore
const TMP = tempname()
const ROOT = TMP .. '/工作区 [demo] # %'
const LINKED = TMP .. '/linked'
const FIRST = '  :"old" [1] # % \ 中文😀 '
const MOVED = 'sub/新 "file" | # \ [2]  '
const MAGIC = ':(glob)*'
const COMBINING = "\u0301name"
const GIT = ['git', '--literal-pathspecs', '-c', 'user.name=Tester', '-c', 'user.email=test@example.invalid',
  '-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false', '-c', 'commit.gpgSign=false']
mkdir(ROOT, 'p')
unlet! $GIT_DIR $GIT_WORK_TREE $GIT_INDEX_FILE $GIT_COMMON_DIR $GIT_OBJECT_DIRECTORY $GIT_ALTERNATE_OBJECT_DIRECTORIES
$GIT_CONFIG_NOSYSTEM = '1'
$GIT_CONFIG_GLOBAL = '/dev/null'

def Git(argv: list<string>, repo: string = ROOT, data: string = ''): string
  var output = system(join(mapnew(GIT + ['-C', repo] + argv, (_, arg) => shellescape(arg)), ' '), data)
  assert_equal(0, v:shell_error, string(argv) .. ' ' .. output)
  return trim(output)
enddef

var replies: list<dict<any>> = []
def Done(result: dict<any>)
  add(replies, result)
enddef

def Query(path: string, kind: string = 'index', repo: string = ROOT): dict<any>
  assert_equal([], replies)
  g:VimrcRestoreGit(repo, repo .. '/' .. path, kind, Done)
  for n in range(500)
    if !empty(replies)
      return remove(replies, 0)
    endif
    sleep 10m
  endfor
  throw 'timed out waiting for git ' .. kind .. ' ' .. path
enddef

def Entry(path: string, oid: string, mode: string = '100644'): dict<any>
  return {path: path, oid: oid, mode: mode}
enddef

const SOURCE = [bufnr(), win_getid(), getcwd(), b:changedtick]
assert_match('本地', Query('file').error)
Git(['init', '-q', '-b', 'main'])
Git(['config', 'core.filemode', 'true'])
writefile(['first', 'two', 'three', 'four', 'five', 'six', 'seven'], ROOT .. '/' .. FIRST)
writefile(['literal'], ROOT .. '/' .. MAGIC)
writefile(['unicode'], ROOT .. '/' .. COMBINING)
writefile(['* diff=restore filter=restore'], ROOT .. '/.gitattributes')
writefile([], ROOT .. '/empty')
system('ln -s empty ' .. shellescape(ROOT .. '/symlink'))
assert_equal(0, v:shell_error)
Git(['add', '.'])
const OLD = Git(['rev-parse', ':' .. FIRST])
const ORIGINAL = Entry(FIRST, OLD)
assert_match('HEAD', Query(FIRST, 'head').error)
assert_equal(ORIGINAL, Query(FIRST))
assert_equal(Entry('empty', Git(['rev-parse', ':empty'])), Query('empty'))
Git(['commit', '-qm', 'first'])
const COMMIT = Git(['rev-parse', 'HEAD'])
for name in [MAGIC, COMBINING]
  var row = Entry(name, Git(['rev-parse', 'HEAD:' .. name]))
  assert_equal(row, Query(name, 'head'))
  assert_equal(row, Query(name))
endfor
Git(['worktree', 'add', '-q', '--detach', LINKED])
writefile(['linked'], LINKED .. '/' .. FIRST)
Git(['add', FIRST], LINKED)
assert_equal(ORIGINAL, Query(FIRST, 'head', LINKED))
assert_equal(Entry(FIRST, Git(['rev-parse', ':' .. FIRST], LINKED)), Query(FIRST, 'index', LINKED))
assert_equal(ORIGINAL, Query(FIRST))

# Check actual mode and object IDs after both a rename and a staged edit.
# Neither the bytes on disk nor any index flags may be refreshed.
mkdir(ROOT .. '/sub')
Git(['mv', FIRST, MOVED])
writefile(['eight'], ROOT .. '/' .. MOVED, 'a')
setfperm(ROOT .. '/' .. MOVED, 'rwxr-xr-x')
Git(['add', MOVED])
const NEW = Entry(MOVED, Git(['rev-parse', ':' .. MOVED]), '100755')
writefile(['unstaged'], ROOT .. '/' .. MOVED)
assert_notequal(OLD, NEW.oid)
writefile(['#!/bin/sh', 'touch ran-helper'], ROOT .. '/.git/helper')
setfperm(ROOT .. '/.git/helper', 'rwx------')
for option in ['core.fsmonitor', 'diff.external', 'diff.restore.textconv', 'filter.restore.clean', 'filter.restore.smudge']
  Git(['config', option, './.git/helper'])
endfor
const INDEX = ROOT .. '/.git/index'
const IMAGE = readblob(INDEX)
const MTIME = getftime(INDEX)
const OBJECTS = Git(['count-objects', '-v'])
assert_equal(ORIGINAL, Query(MOVED, 'head'))
assert_equal(NEW, Query(MOVED))
assert_match('暂存区', Query(FIRST).error)
assert_equal(IMAGE, readblob(INDEX))
assert_equal(MTIME, getftime(INDEX))
assert_equal(OBJECTS, Git(['count-objects', '-v']))
assert_false(filereadable(ROOT .. '/ran-helper'))
assert_false(filereadable(ROOT .. '/.git/index.lock'))
assert_equal(['unstaged'], readfile(ROOT .. '/' .. MOVED))
assert_equal(SOURCE, [bufnr(), win_getid(), getcwd(), b:changedtick])
for option in ['core.fsmonitor', 'diff.external', 'diff.restore.textconv', 'filter.restore.clean', 'filter.restore.smudge']
  Git(['config', '--unset', option])
endfor

# Intent-to-add placeholders, missing entries, conflicts, symlinks, gitlinks,
# remote projections and nested repositories cannot supply a stage-zero file.
writefile(['not staged'], ROOT .. '/ita')
Git(['add', '-N', 'ita'])
assert_match('暂存区', Query('ita').error)
assert_match('HEAD', Query('ita', 'head').error)
assert_match('暂存区', Query('untracked').error)
Git(['update-index', '--index-info'], ROOT, printf("100644 %s 2\tconflict\n100644 %s 3\tconflict\n", OLD, NEW.oid))
assert_match('冲突', Query('conflict').error)
assert_match('路径', Query('symlink').error)
delete(ROOT .. '/symlink')
writefile(['ordinary'], ROOT .. '/symlink')
for kind in ['index', 'head']
  assert_match('普通文件', Query('symlink', kind).error)
endfor
Git(['update-index', '--add', '--cacheinfo', '160000,' .. COMMIT .. ',module'])
assert_true(has_key(Query('module'), 'error'))
Git(['init', '-q', 'nested'])
for path in ['../plain', 'sub/../plain', 'sub//plain', 'sub', '.git/config', 'nested/file', "bad\ntab", "bad\tfile"]
  assert_match('路径', Query(path).error, path)
endfor
assert_match('head', Query(MOVED, 'bad').error)
g:VimrcRestoreGit(ROOT, ROOT .. 'other/empty', 'index', Done)
assert_match('路径', remove(replies, 0).error)
$GIT_INDEX_FILE = INDEX
assert_match('环境变量', Query(MOVED).error)
unlet $GIT_INDEX_FILE
g:vimrc_remote_workspace = {kind: 'ssh'}
assert_match('本地', Query(MOVED).error)
unlet g:vimrc_remote_workspace

const SHA256 = TMP .. '/sha256'
if system('git init -q --object-format=sha256 ' .. shellescape(SHA256)) ==# '' && !v:shell_error
  writefile(['old'], SHA256 .. '/old')
  Git(['add', '.'], SHA256)
  Git(['commit', '-qm', 'first'], SHA256)
  Git(['mv', 'old', 'new'], SHA256)
  var id = Git(['rev-parse', 'HEAD:old'], SHA256)
  assert_equal(64, strlen(id))
  assert_equal(Entry('old', id), Query('new', 'head', SHA256))
  assert_equal(Entry('new', id), Query('new', 'index', SHA256))
endif

# Split, malformed, oversized and stalled output. Retire a request before
# callback delivery so that the callback can start its own second request.
const PATH = $PATH
mkdir(TMP .. '/bin')
var fixture =<< trim END
  #!/bin/sh
  case "$RESTORE_FIXTURE" in
    change) sleep .03; printf '%040d\n' 1; exit ;;
    slow) exec sleep 30 ;;
    long) printf '%65536s' x; exit ;;
    failed) exit 1 ;;
  esac
  printf '100644 blob %040d\tfi' 1
  case "$RESTORE_FIXTURE" in
    chunked) sleep .03; printf 'le\n' ;;
    wrong) printf 'le2\n' ;;
    multiple) printf 'le\n100644 blob %040d\tfile\n' 2 ;;
  esac
END
writefile(fixture, TMP .. '/bin/git')
setfperm(TMP .. '/bin/git', 'rwx------')
$PATH = TMP .. '/bin:' .. PATH
$RESTORE_FIXTURE = 'chunked'
assert_equal(Entry('file', printf('%040d', 1)), Query('file', 'head'))
for variant in ['failed', 'wrong', 'multiple', 'truncated', 'long']
  $RESTORE_FIXTURE = variant
  assert_true(has_key(Query('file', 'head'), 'error'), variant)
endfor
$RESTORE_FIXTURE = 'change'
g:VimrcRestoreGit(ROOT, ROOT .. '/file', 'index', Done)
$GIT_INDEX_FILE = INDEX
for i in range(500)
  if !empty(replies)
    break
  endif
  sleep 10m
endfor
assert_match('环境变量', remove(replies, 0).error)
unlet $GIT_INDEX_FILE
$RESTORE_FIXTURE = 'slow'
g:vimrc_git_diff_timeout = 100
assert_match('超时', Query('file', 'head').error)
unlet g:vimrc_git_diff_timeout
for event in ['WinLeave', 'BufLeave', 'FocusLost']
  g:VimrcRestoreGit(ROOT, ROOT .. '/file', 'head', Done)
  execute 'doautocmd vimrc_restore_git ' .. event
endfor
g:VimrcRestoreGit(ROOT, ROOT .. '/file', 'head', Done)
g:VimrcConfigureRestoreGit()
g:VimrcRestoreGit(ROOT, ROOT .. '/file', 'head', Done)
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
g:VimrcRestoreGit(ROOT, ROOT .. '/file', 'head', Done)
$PATH = PATH
assert_equal(NEW, Query(MOVED))

def Again(result: dict<any>)
  assert_equal(NEW, result)
  g:VimrcRestoreGit(ROOT, ROOT .. '/' .. MOVED, 'head', Done)
enddef

g:VimrcRestoreGit(ROOT, ROOT .. '/' .. MOVED, 'index', Again)
for i in range(500)
  if !empty(replies)
    break
  endif
  sleep 10m
endfor
assert_equal([ORIGINAL], replies)
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
