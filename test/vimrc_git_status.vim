vim9script

set nomore
const TMP = tempname()
const ROOT = TMP .. '/代码 [one]: #%'
const TREE = TMP .. '/linked tree'
const DUAL = 'dual.txt'
const BEFORE = 'before "name" \old.txt'
const AFTER = '  after [%]:# | 中\ "name" '
const NEW = 'sub/中文 \#:%$ [x] "file"  '
const GIT = ['git', '-c', 'user.name=Review Test', '-c', 'user.email=test@example.invalid',
  '-c', 'core.hooksPath=/dev/null', '-c', 'commit.gpgSign=false']
mkdir(ROOT, 'p')
unlet! $GIT_DIR $GIT_WORK_TREE $GIT_INDEX_FILE $GIT_COMMON_DIR $GIT_OBJECT_DIRECTORY
$GIT_CONFIG_NOSYSTEM = '1'
$GIT_CONFIG_GLOBAL = '/dev/null'

def Git(argv: list<string>, repo: string = ROOT, status: number = 0): string
  var output = system(join(mapnew(GIT + ['-C', repo] + argv, (_, arg) => shellescape(arg)), ' '))
  assert_equal(status, v:shell_error, string(argv) .. ' ' .. output)
  return trim(output)
enddef

var replies: list<dict<any>> = []
def Done(result: dict<any>)
  add(replies, result)
enddef

def Wait(): dict<any>
  for n in range(500)
    if !empty(replies)
      return remove(replies, 0)
    endif
    sleep 10m
  endfor
  throw 'timed out waiting for git status'
enddef

def Scan(repo: string = ROOT): dict<any>
  g:VimrcGitScan(repo, Done)
  return Wait()
enddef

def Row(data: dict<any>, layer: string, name: string): dict<any>
  var matches = filter(copy(data.rows), (_, row) => row.path ==# name && row.layer ==# layer)
  assert_equal(1, len(matches), layer .. ' ' .. name .. ' ' .. string(data))
  return get(matches, 0, {})
enddef

# Initiate scans in a scratch review panel; they must never touch a source
# buffer, location/quickfix history, window directory or the Git index.
new
setlocal buftype=nofile filetype=vimrcgitreview
setqflist([{bufnr: bufnr(), lnum: 1, text: 'search history'}])
setloclist(0, [{bufnr: bufnr(), lnum: 1, text: 'compiler'}])
const QF = getqflist({changedtick: 0, id: 0})
const LOC = getloclist(0, {changedtick: 0, id: 0})
const SOURCE = [bufnr(), win_getid(), getcwd()]
assert_match('Git', Scan().error)
Git(['init', '-q', '-b', 'main'])
Git(['config', 'core.filemode', 'true'])
assert_equal({rows: [], branch: 'main', skipped: 0, limited: false}, Scan())
for path in [DUAL, BEFORE, 'gone', 'gone-work', 'conflict', 'missing', 'mode']
  writefile(['old ' .. path], ROOT .. '/' .. path)
endfor
setfperm(ROOT .. '/mode', 'rw-r--r--')
writefile(['ignored.txt'], ROOT .. '/.gitignore')
Git(['add', '.'])
var result = Scan()
assert_equal('', Row(result, 'staged', DUAL).head)
assert_equal(Git(['rev-parse', ':' .. DUAL]), Row(result, 'staged', DUAL).index)
Git(['commit', '-qm', 'init'])

# A linked worktree has a .git file. Construct a genuine unmerged record
# there, independent of the ordinary staged and unstaged cases below.
Git(['worktree', 'add', '-q', '-b', 'other', TREE])
writefile(['main'], ROOT .. '/conflict')
delete(ROOT .. '/missing')
Git(['commit', '-qam', 'main'])
writefile(['other'], TREE .. '/conflict')
writefile(['other side'], TREE .. '/missing')
Git(['commit', '-qam', 'other'], TREE)
Git(['merge', 'main'], TREE, 1)
result = Scan(TREE)
assert_equal('other', result.branch)
assert_equal(2, len(result.rows))
assert_equal({path: 'conflict', status: 'UU', layer: 'conflict', head: '', index: '', orig: '',
  base: Git(['rev-parse', ':1:conflict'], TREE), ours: Git(['rev-parse', ':2:conflict'], TREE),
  theirs: Git(['rev-parse', ':3:conflict'], TREE)},
  Row(result, 'conflict', 'conflict'))
assert_equal({path: 'missing', status: 'UD', layer: 'conflict', head: '', index: '', orig: '',
  base: Git(['rev-parse', ':1:missing'], TREE), ours: Git(['rev-parse', ':2:missing'], TREE),
  theirs: ''}, Row(result, 'conflict', 'missing'))

writefile(['index'], ROOT .. '/' .. DUAL)
Git(['add', DUAL])
writefile(['disk'], ROOT .. '/' .. DUAL)
Git(['mv', BEFORE, AFTER])
writefile(['after renaming'], ROOT .. '/' .. AFTER)
Git(['rm', '-q', 'gone'])
Git(['update-index', '--chmod=+x', 'mode'])
delete(ROOT .. '/gone-work')
writefile(['intent'], ROOT .. '/intent')
Git(['add', '-N', 'intent'])
mkdir(ROOT .. '/sub')
for path in [NEW, 'ignored.txt', "bad\ntab", "bad\tfile", "bad\001file"]
  writefile(['new'], ROOT .. '/' .. path)
endfor
system('ln -s dual.txt ' .. shellescape(ROOT .. '/link'))
assert_equal(0, v:shell_error)
var head = Git(['rev-parse', 'HEAD:' .. DUAL])
var index = Git(['rev-parse', ':' .. DUAL])
var old = Git(['rev-parse', 'HEAD:' .. BEFORE])
writefile(['#!/bin/sh', 'touch ran-fsmonitor'], ROOT .. '/.git/monitor')
setfperm(ROOT .. '/.git/monitor', 'rwx------')
Git(['config', 'core.fsmonitor', './.git/monitor'])
const INDEX = ROOT .. '/.git/index'
system('touch -t 200101010101 ' .. shellescape(INDEX))
const IMAGE = readblob(INDEX)
const MTIME = getftime(INDEX)
result = Scan()
assert_equal('main', result.branch)
assert_false(result.limited)
assert_equal(4, result.skipped)
assert_equal(10, len(result.rows), string(result))
for layer in ['staged', 'working']
  assert_equal({path: DUAL, layer: layer, status: 'M', head: head, index: index, orig: ''}, Row(result, layer, DUAL))
endfor
var staged = Row(result, 'staged', 'mode')
var working = Row(result, 'working', 'mode')
assert_equal(['100644', '100755'], [staged.old_mode, staged.new_mode])
assert_equal(['100755', '100644'], [working.old_mode, working.new_mode])
assert_equal(staged.head, staged.index)
assert_equal({path: AFTER, layer: 'staged', status: 'R', head: old, index: old, orig: BEFORE},
  Row(result, 'staged', AFTER))
assert_equal('M', Row(result, 'working', AFTER).status)
assert_equal('', Row(result, 'working', AFTER).orig)
assert_equal('', Row(result, 'staged', 'gone').index)
assert_equal('D', Row(result, 'working', 'gone-work').status)
assert_equal({path: 'intent', layer: 'working', status: 'A', head: '', index: '', orig: ''},
  Row(result, 'working', 'intent'))
assert_equal({path: NEW, layer: 'untracked', status: '?', head: '', index: '', orig: ''},
  Row(result, 'untracked', NEW))
assert_equal(IMAGE, readblob(INDEX))
assert_equal(MTIME, getftime(INDEX))
assert_false(filereadable(ROOT .. '/.git/index.lock'))
assert_false(filereadable(ROOT .. '/ran-fsmonitor'))
assert_equal(['disk'], readfile(ROOT .. '/' .. DUAL))
assert_equal(SOURCE, [bufnr(), win_getid(), getcwd()])
assert_equal(QF, getqflist({changedtick: 0, id: 0}))
assert_equal(LOC, getloclist(0, {changedtick: 0, id: 0}))

$GIT_INDEX_FILE = ROOT .. '/other-index'
assert_match('环境变量', Scan().error)
unlet $GIT_INDEX_FILE
g:simpleremote_workspace = {kind: 'ssh'}
assert_match('本地', Scan().error)
unlet g:simpleremote_workspace

# Force split output, cancellation, timeout, malformed responses, failure
# after valid output, and a response exceeding the row limit.
const PATH = $PATH
mkdir(TMP .. '/bin')
var fixture =<< trim END
  #!/bin/sh
  printf '# branch.head fake\n'
  case "$SCAN_FIXTURE" in
    chunked) printf '? du'; sleep .05; printf 'al.txt\n' ;;
    malformed) echo '1 incomplete' ;;
    truncated) printf '? dual.txt' ;;
    long) printf '%40000s\n' x ;;
    failed) echo '? dual.txt'; echo 'failed' >&2; exit 1 ;;
    limited) i=0; while [ "$i" -lt 1002 ]; do echo '? dual.txt'; i=$((i + 1)); done ;;
    *) exec sleep 30 ;;
  esac
END
writefile(fixture, TMP .. '/bin/git')
setfperm(TMP .. '/bin/git', 'rwx------')
$PATH = TMP .. '/bin:' .. PATH
$SCAN_FIXTURE = 'chunked'
assert_equal(DUAL, Scan().rows[0].path)
$SCAN_FIXTURE = 'malformed'
assert_match('解析', Scan().error)
$SCAN_FIXTURE = 'truncated'
assert_match('不完整', Scan().error)
$SCAN_FIXTURE = 'long'
assert_match('过长', Scan().error)
$SCAN_FIXTURE = 'failed'
assert_match('failed', Scan().error)
$SCAN_FIXTURE = 'limited'
result = Scan()
assert_true(result.limited)
assert_equal(1000, len(result.rows))
$SCAN_FIXTURE = 'slow'
g:vimrc_git_scan_timeout = 60
assert_match('超时', Scan().error)
g:VimrcGitScan(ROOT, Done)
g:VimrcStopGitScan()
g:VimrcGitScan(ROOT, Done)
g:VimrcConfigureGitScan()
g:VimrcGitScan(ROOT, Done)
$PATH = PATH
unlet g:vimrc_git_scan_timeout
assert_equal('main', Scan().branch)
g:VimrcGitScan(ROOT, Done)
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
sleep 100m
assert_equal([], replies)
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
