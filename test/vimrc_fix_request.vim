vim9script

set nomore hidden
const BASE = tempname()
const BIN = BASE .. '/tools with spaces'
const ROOT = BASE .. '/项目 [one]'
const PY = ROOT .. '/a $(touch INJECTION).py'
const SH = ROOT .. '/b shell.sh'
const CODE = ["\t'中😀e\u0301' + 11", 'import os']
const SCRIPT = ['#!/bin/sh', "\techo \"\t中😀e\u0301\" $FILE && echo $name"]
const ORIGINAL = ['# on disk']
const PATH = $PATH
mkdir(BIN, 'p')
mkdir(ROOT .. '/.git', 'p')
writefile(ORIGINAL, PY)
writefile(ORIGINAL, SH)

def PythonIssue(): dict<any>
  return {filename: PY, code: 'F401', message: 'unused import', cell: v:null,
    location: {row: 2, column: 8}, end_location: {row: 2, column: 10},
    fix: {message: 'Remove unused import', applicability: 'safe', edits: [
      {location: {row: 2, column: 1}, end_location: {row: 3, column: 1}, content: ''}]}}
enddef

def ShellIssue(col: number): dict<any>
  return {file: '-', code: 2086, level: 'info', line: 2, column: col,
    endLine: 2, endColumn: col + 5, message: 'Double quote to prevent globbing and word splitting.',
    fix: {replacements: [
      {line: 2, endLine: 2, column: col, endColumn: col, replacement: '"',
        insertionPoint: 'afterEnd', precedence: 8},
      {line: 2, endLine: 2, column: col + 5, endColumn: col + 5, replacement: '"',
        insertionPoint: 'beforeStart', precedence: 8}]}}
enddef

def Reject(data: any, python: bool = true)
  try
    if python
      g:VimrcFixItems('ruff', PY, CODE, data)
    else
      g:VimrcFixItems('shellcheck', SH, SCRIPT, data)
    endif
    assert_report('Invalid fix accepted')
  catch
    # Malformed coordinates must never produce a partial result.
  endtry
enddef

var extra = PythonIssue()
extra.code = 'T101'
extra.location = {row: 1, column: 4}
extra.end_location = {row: 1, column: 7}
extra.fix.message = v:null
extra.message = '测试 Unicode'
extra.fix.edits = [{location: extra.location, end_location: extra.end_location, content: 'abc'}]
var unsafe = PythonIssue()
unsafe.fix.applicability = 'unsafe'
const PYTHON = [unsafe, extend(PythonIssue(), {filename: PY .. '.other'}),
  extend(PythonIssue(), {cell: 1}), extend(PythonIssue(), {fix: v:null}), extra, PythonIssue()]
const ITEMS = g:VimrcFixItems('ruff', PY, CODE, PYTHON)
assert_equal(2, len(ITEMS))
assert_equal([1, 4, 'T101', '测试 Unicode'], [ITEMS[0].lnum, ITEMS[0].col, ITEMS[0].code, ITEMS[0].title])
assert_equal([{line: 0, character: 3, end_line: 0, end_character: 7, new_text: 'abc'}], ITEMS[0].edits)
assert_equal('Remove unused import', ITEMS[1].title)
assert_equal([{line: 1, character: 0, end_line: 2, end_character: 0, new_text: ''}], ITEMS[1].edits)
const SHELL = {comments: [ShellIssue(15), extend(ShellIssue(15), {file: SH}),
  extend(ShellIssue(15), {fix: v:null}), ShellIssue(29)]}
const QUOTES = g:VimrcFixItems('shellcheck', SH, SCRIPT, SHELL)
assert_equal(2, len(QUOTES))
for i in [0, 1]
  var col = i == 0 ? 15 : 29
  assert_equal([2, col, 'SC2086'], [QUOTES[i].lnum, QUOTES[i].col, QUOTES[i].code])
  assert_equal([
    {line: 1, character: col, end_line: 1, end_character: col, new_text: '"'},
    {line: 1, character: col + 5, end_line: 1, end_character: col + 5, new_text: '"'}], QUOTES[i].edits)
endfor
assert_equal([], g:VimrcFixItems('ruff', PY, CODE, []))
assert_equal([], g:VimrcFixItems('shellcheck', SH, SCRIPT, {comments: []}))
Reject({})
Reject({comments: 'bad'}, false)
Reject([v:null])
Reject([extend(PythonIssue(), {fix: []})])
Reject({comments: [extend(ShellIssue(15), {code: 'not-a-number'})]}, false)
Reject({comments: [extend(ShellIssue(15), {code: -1})]}, false)
Reject([extend(PythonIssue(), {code: 'bad code'})])
Reject([extend(PythonIssue(), {location: {row: 0, column: 1}})])
Reject(repeat([PythonIssue()], 513))
for pos in [[1, -1], [1, 0], [1, 20], [3, 2], [4, 1], [1, '4'], [false, 1]]
  var bad = PythonIssue()
  bad.fix.edits[0].end_location = {row: pos[0], column: pos[1]}
  Reject([PythonIssue(), bad])
endfor
var bad = ShellIssue(15)
bad.fix.replacements[1].endColumn = 2
Reject({comments: [ShellIssue(15), bad]}, false)
bad = ShellIssue(15)
bad.fix.replacements[1].replacement = v:null
Reject({comments: [bad]}, false)

# A private PATH and two fake tools make these tests independent of the
# installed analyzers. Verify stdin, argv and exit status, including code 1.
$VIMRC_TEST_FIX = BASE
$SHELLCHECK_OPTS = 'do-not-inherit'
$PATH = BIN
g:VimrcConfigureFixRequest()
assert_equal('', g:VimrcFixTool('python'))
assert_equal('', g:VimrcFixTool('sh'))
var stub =<< trim END
  #!/bin/sh
  set -eu
  /bin/cat > "$VIMRC_TEST_FIX/input"
  printf '%s\n' "$0" "$@" > "$VIMRC_TEST_FIX/args"
  printf '%s\n' "$PWD" "$SHELLCHECK_OPTS" > "$VIMRC_TEST_FIX/env"
  case "$VIMRC_TEST_MODE" in
    slow) exec /bin/sleep 10 ;;
    bad) printf 'not json' ;;
    failed) printf 'check failed\n' >&2; exit 2 ;;
    success) /bin/cat "$VIMRC_TEST_FIX/output"; exit 0 ;;
    *) /bin/cat "$VIMRC_TEST_FIX/output"; exit 1 ;;
  esac
END
for tool in ['ruff', 'shellcheck']
  writefile(stub, BIN .. '/' .. tool)
  assert_equal(1, setfperm(BIN .. '/' .. tool, 'rwx------'))
endfor
assert_equal('', g:VimrcFixTool('python'))
g:VimrcConfigureFixRequest()
$PATH = PATH
assert_equal('ruff', g:VimrcFixTool('python'))
assert_equal('shellcheck', g:VimrcFixTool('bash'))
assert_equal('', g:VimrcFixTool('rust'))

var replies: list<dict<any>> = []

def Receive(result: dict<any>)
  add(replies, result)
enddef

def Start(mode: string = 'issues')
  $VIMRC_TEST_MODE = mode
  g:VimrcFixRequest(Receive)
enddef

def Wait(): dict<any>
  for i in range(250)
    if !empty(replies)
      assert_equal(1, len(replies))
      return remove(replies, 0)
    endif
    sleep 10m
  endfor
  throw 'No quick fix response'
enddef

execute 'edit ' .. fnameescape(PY)
setlocal filetype=python
setline(1, CODE)
var win = win_getid()
var dir = getcwd()
setqflist([{bufnr: bufnr(), lnum: 2, text: 'search history'}])
setloclist(0, [{bufnr: bufnr(), lnum: 1, text: 'compiler'}])
const QF = getqflist({changedtick: 0, id: 0})
const LOC = getloclist(0, {changedtick: 0, id: 0})
writefile([json_encode(PYTHON)], BASE .. '/output')
Start()
assert_equal(ITEMS, Wait().items)
assert_equal(CODE, readfile(BASE .. '/input'))
assert_equal([ROOT, ''], readfile(BASE .. '/env'))
var args = readfile(BASE .. '/args')
assert_equal([BIN .. '/ruff', 'check'], args[0 : 1])
for arg in ['--no-cache', '--no-fix', '--no-fix-only', '--no-unsafe-fixes', '--output-format=json']
  assert_true(index(args, arg) >= 0)
endfor
assert_equal(['--stdin-filename', PY, '-'], args[-3 : ])
assert_false(filereadable(ROOT .. '/INJECTION'))
assert_equal(ORIGINAL, readfile(PY))
assert_equal(CODE, getline(1, '$'))
assert_true(&modified)

execute 'edit ' .. fnameescape(SH)
setlocal filetype=sh
setline(1, SCRIPT)
writefile([json_encode(SHELL)], BASE .. '/output')
Start('success')
assert_equal(QUOTES, Wait().items)
assert_equal(SCRIPT, readfile(BASE .. '/input'))
assert_equal([BIN .. '/shellcheck', '--norc', '--format=json1', '-'], readfile(BASE .. '/args'))
assert_equal([ROOT, ''], readfile(BASE .. '/env'))
Start('failed')
assert_match('check failed', Wait().error)
Start('bad')
assert_true(!empty(Wait().error))
Start()
setline(1, '# changed while waiting')
assert_match('变化', Wait().error)
setline(1, SCRIPT)
Start('slow')
g:VimrcStopFixRequest()
Start()
assert_equal(QUOTES, Wait().items)
Start('slow')
g:VimrcConfigureFixRequest()
sleep 60m
assert_equal([], replies)
setlocal readonly
Start()
assert_true(!empty(Wait().error))
setlocal noreadonly
g:simpleremote_workspace = {kind: 'ssh'}
Start()
assert_true(!empty(Wait().error))
unlet g:simpleremote_workspace
assert_equal(ORIGINAL, readfile(SH))
assert_equal(SCRIPT, getline(1, '$'))
assert_true(&modified)
assert_equal(win, win_getid())
assert_equal(dir, getcwd())
assert_equal(QF, getqflist({changedtick: 0, id: 0}))
assert_equal(LOC, getloclist(0, {changedtick: 0, id: 0}))

delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
