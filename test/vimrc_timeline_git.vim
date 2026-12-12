vim9script

set nomore
const TMP = tempname()
const ROOT = TMP .. '/代码 [one]: #%'
const TREE = TMP .. '/linked tree'
const BEFORE = '  源 "name" \old.txt '
const AFTER = ':(glob)*'
const STAGED = 'sub/新 [x] #:%$ | \ "name"  '
const GIT = ['git', '--literal-pathspecs', '-c', 'user.name=时间线 Test', '-c', 'user.email=test@example.invalid',
  '-c', 'core.hooksPath=/dev/null', '-c', 'commit.gpgSign=false', '-c', 'core.fsmonitor=false']
mkdir(ROOT, 'p')
unlet! $GIT_DIR $GIT_WORK_TREE $GIT_INDEX_FILE $GIT_COMMON_DIR $GIT_OBJECT_DIRECTORY $GIT_ALTERNATE_OBJECT_DIRECTORIES
unlet! $GIT_AUTHOR_NAME $GIT_AUTHOR_EMAIL $GIT_AUTHOR_DATE $GIT_COMMITTER_DATE
$GIT_CONFIG_NOSYSTEM = '1'
$GIT_CONFIG_GLOBAL = '/dev/null'

def Git(argv: list<string>, repo: string = ROOT): string
  var output = system(join(mapnew(GIT + ['-C', repo] + argv, (_, arg) => shellescape(arg)), ' '))
  assert_equal(0, v:shell_error, string(argv) .. ' ' .. output)
  return trim(output)
enddef

var replies: list<dict<any>> = []
def Done(result: dict<any>)
  add(replies, result)
enddef

def Query(path: string, repo: string = ROOT, limit: number = 200): dict<any>
  g:VimrcTimelineGit(repo, repo .. '/' .. path, limit, Done)
  for n in range(500)
    if !empty(replies)
      return remove(replies, 0)
    endif
    sleep 10m
  endfor
  throw 'timed out waiting for git timeline'
enddef

const SOURCE = [bufnr(), win_getid(), getcwd()]
const EMPTY = {rows: [], limited: false, error: ''}
assert_match('本地', Query(BEFORE).error)
Git(['init', '-q', '-b', 'main'])
Git(['config', 'core.filemode', 'true'])
assert_match('尚无提交', Query(BEFORE).error)
writefile(['v1'], ROOT .. '/' .. BEFORE)
setfperm(ROOT .. '/' .. BEFORE, 'rw-r--r--')
writefile(['unrelated'], ROOT .. '/plain')
writefile(['* diff=timeline'], ROOT .. '/.gitattributes')
Git(['add', '.'])
Git(['commit', '-qm', "初始\nsecond line\n\nbody"])
const FIRST = Git(['rev-parse', 'HEAD'])
const OLD = Git(['rev-parse', 'HEAD:' .. BEFORE])
const ROW = {sha: FIRST, author: '时间线 Test', time: str2nr(Git(['log', '-1', '--format=%at'])),
  subject: '初始 second line', path: BEFORE, orig: '', oid: OLD, previous: '',
  status: 'A', mode: '100644', old_mode: '000000'}
assert_equal({rows: [ROW], limited: false, error: ''}, Query(BEFORE))
assert_equal(EMPTY, Query('untracked'))

# The current name is also a Git pathspec which would match every file.
Git(['mv', BEFORE, AFTER])
Git(['commit', '-qm', 'rename'])
const RENAME = Git(['rev-parse', 'HEAD'])
writefile(['v2'], ROOT .. '/' .. AFTER)
writefile(['changed'], ROOT .. '/plain')
Git(['commit', '-qa', '--allow-empty-message', '-m', ''])
const NEW = Git(['rev-parse', 'HEAD:' .. AFTER])
setfperm(ROOT .. '/' .. AFTER, 'rwxr-xr-x')
Git(['add', AFTER])
Git(['commit', '-qm', 'executable'])
var result = Query(AFTER)
assert_equal('', result.error)
assert_equal(['M', 'M', 'R', 'A'], mapnew(result.rows, (_, r) => r.status))
assert_equal(['100644', '100755'], [result.rows[0].old_mode, result.rows[0].mode])
assert_equal([NEW, NEW], [result.rows[0].previous, result.rows[0].oid])
assert_equal([OLD, NEW, ''], [result.rows[1].previous, result.rows[1].oid, result.rows[1].subject])
assert_equal([RENAME, BEFORE, AFTER, OLD, OLD], [result.rows[2].sha, result.rows[2].orig,
  result.rows[2].path, result.rows[2].previous, result.rows[2].oid])
assert_equal(ROW, result.rows[3])
assert_equal({rows: result.rows[0 : 1], limited: true, error: ''}, Query(AFTER, ROOT, 2))
assert_equal(result, Query(AFTER, ROOT, 4))

# A linked worktree has a .git file. Compare the merge with its first
# parent, without also listing the side branch's copy of that change.
Git(['worktree', 'add', '-q', '-b', 'side', TREE])
assert_equal(result, Query(AFTER, TREE))
writefile(['v3'], TREE .. '/' .. AFTER)
Git(['commit', '-qam', 'side change'], TREE)
Git(['merge', '-q', '--no-ff', '-m', 'merge side', 'side'])
result = Query(AFTER)
assert_equal(5, len(result.rows))
assert_equal(['merge side', NEW, Git(['rev-parse', 'HEAD:' .. AFTER])],
  [result.rows[0].subject, result.rows[0].previous, result.rows[0].oid])
Git(['rm', '-q', AFTER], TREE)
Git(['commit', '-qm', 'deleted'], TREE)
var deleted = Query(AFTER, TREE).rows[0]
assert_equal(['D', '', result.rows[0].oid, '000000'], [deleted.status, deleted.oid, deleted.previous, deleted.mode])

# Follow the staged move without writing the index, executing filters,
# invoking fsmonitor or consulting the unstaged contents of the new file.
mkdir(ROOT .. '/sub')
Git(['mv', AFTER, STAGED])
writefile(['unstaged'], ROOT .. '/' .. STAGED)
writefile(['#!/bin/sh', 'touch ran-helper'], ROOT .. '/.git/helper')
setfperm(ROOT .. '/.git/helper', 'rwx------')
for option in ['core.fsmonitor', 'diff.external', 'diff.timeline.textconv']
  Git(['config', option, './.git/helper'])
endfor
const INDEX = ROOT .. '/.git/index'
const IMAGE = readblob(INDEX)
const MTIME = getftime(INDEX)
assert_equal(result, Query(STAGED))
assert_equal(IMAGE, readblob(INDEX))
assert_equal(MTIME, getftime(INDEX))
assert_false(filereadable(ROOT .. '/ran-helper'))
assert_false(filereadable(ROOT .. '/.git/index.lock'))
assert_equal(['unstaged'], readfile(ROOT .. '/' .. STAGED))
assert_equal(SOURCE, [bufnr(), win_getid(), getcwd()])

system('ln -s plain ' .. shellescape(ROOT .. '/link'))
assert_equal(0, v:shell_error)
for invalid in ['../plain', 'sub/../plain', 'sub//plain', 'sub', '.git/config', 'link', "bad\ntab", "bad\tfile"]
  assert_match('路径', Query(invalid).error, invalid)
endfor
Git(['init', '-q', 'nested'])
assert_match('路径', Query('nested/file').error)
assert_match('正数', Query(STAGED, ROOT, 0).error)
g:VimrcTimelineGit(ROOT, ROOT .. 'other/plain', 2, Done)
assert_match('路径', remove(replies, 0).error)
$GIT_DIR = TREE .. '/.git'
assert_match('环境变量', Query(STAGED).error)
unlet $GIT_DIR
g:simpleremote_workspace = {kind: 'ssh'}
assert_match('本地', Query(STAGED).error)
unlet g:simpleremote_workspace

const SHA256 = TMP .. '/sha256'
if system('git init -q --object-format=sha256 ' .. shellescape(SHA256)) ==# '' && !v:shell_error
  writefile(['old'], SHA256 .. '/file')
  Git(['add', '.'], SHA256)
  Git(['commit', '-qm', 'first'], SHA256)
  writefile(['new'], SHA256 .. '/file')
  Git(['commit', '-qam', 'second'], SHA256)
  var rows = Query('file', SHA256).rows
  assert_equal(64, strlen(rows[0].sha))
  assert_equal(64, strlen(rows[0].oid))
  assert_equal(rows[1].oid, rows[0].previous)
endif

# Feed the raw channel split, malformed, truncated and oversized replies.
const PATH = $PATH
mkdir(TMP .. '/bin')
var fixture =<< trim END
  #!/bin/sh
  case " $* " in
    *" rev-parse "*) printf '%040d\n' 1; exit ;;
    *" diff "*) exit 0 ;;
  esac
  case "$TIMELINE_FIXTURE" in
    slow) exec sleep 30 ;;
    long) printf '%40000s\n' x; exit ;;
    huge) printf '%4194305s' x >&2; exit ;;
    failed) echo failed >&2; exit 1 ;;
  esac
  printf '%040d 1700000000\nauthor\nsubject\n:100644 100644 %040d %040d M\tpl' 1 2 3
  case "$TIMELINE_FIXTURE" in
    chunked) sleep .05; printf 'ain\n' ;;
    malformed) printf 'ain2\n' ;;
  esac
END
writefile(fixture, TMP .. '/bin/git')
setfperm(TMP .. '/bin/git', 'rwx------')
$PATH = TMP .. '/bin:' .. PATH
$TIMELINE_FIXTURE = 'chunked'
assert_equal('plain', Query('plain').rows[0].path)
$TIMELINE_FIXTURE = 'malformed'
assert_match('解析', Query('plain').error)
$TIMELINE_FIXTURE = 'truncated'
assert_match('不完整', Query('plain').error)
$TIMELINE_FIXTURE = 'long'
assert_match('过长', Query('plain').error)
$TIMELINE_FIXTURE = 'huge'
assert_match('过大', Query('plain').error)
$TIMELINE_FIXTURE = 'failed'
assert_match('failed', Query('plain').error)
$TIMELINE_FIXTURE = 'slow'
g:vimrc_timeline_timeout = 100
assert_match('超时', Query('plain').error)
unlet g:vimrc_timeline_timeout
g:VimrcTimelineGit(ROOT, ROOT .. '/plain', 1, Done)
g:VimrcStopTimelineGit()
g:VimrcTimelineGit(ROOT, ROOT .. '/plain', 1, Done)
g:VimrcConfigureTimelineGit()
g:VimrcTimelineGit(ROOT, ROOT .. '/plain', 1, Done)
$PATH = PATH
assert_equal(result, Query(STAGED))
g:VimrcTimelineGit(ROOT, ROOT .. '/' .. STAGED, 1, Done)
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
sleep 100m
assert_equal([], replies)
assert_equal(result, Query(STAGED))
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
