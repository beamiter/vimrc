vim9script

set nomore hidden
unlet! $GIT_DIR $GIT_WORK_TREE $GIT_INDEX_FILE $GIT_COMMON_DIR $GIT_OBJECT_DIRECTORY
$GIT_CONFIG_NOSYSTEM = '1'
$GIT_CONFIG_GLOBAL = '/dev/null'
const TMP = tempname()
const ROOT = TMP .. '/代码 [one]'
const REL = 'sub/新 💡:#% | let g:injected=1 | .txt'
const ORIG = 'old.txt'
const PATH = ROOT .. '/' .. REL
mkdir(ROOT .. '/sub', 'p')

def Git(args: string): string
  var output = system('git -C ' .. shellescape(ROOT) .. ' ' .. args)
  assert_equal(0, v:shell_error, output)
  return trim(output)
enddef

def Blob(lines: list<string>): string
  writefile(lines, ROOT .. '/fixture', 'b')
  return Git('hash-object -w --no-filters -- fixture')
enddef

Git('init -q')
const HEAD = Blob(['head', ''])
const INDEX = Blob(["\ufeff暂存\r", 'second'])
const BINARY = Blob(["a\nb"])
const EMPTY = Blob([])
const LARGE = Blob(repeat([repeat('a', 8191)], 641))
const DISK = ['disk', 'unchanged']
writefile(["\ufeff暂存\r", 'second'], PATH, 'b')
Git('add -- ' .. shellescape(REL))
const ORIGINAL_INDEX = readblob(ROOT .. '/.git/index')
writefile(DISK, PATH)
execute 'silent edit ' .. fnameescape(PATH)
setline(1, 'editor only')
const SOURCE = bufnr()
const TICK = b:changedtick
botright new
setlocal buftype=nofile bufhidden=wipe nobuflisted noswapfile filetype=vimrcgitreview
setline(1, ['header', 'selected'])
setlocal nomodified nomodifiable
cursor(2, 1)
const PANEL = win_getid()
const LAYOUT = winlayout()
const HISTORY = getjumplist()
const CWD = getcwd()
setqflist([{bufnr: SOURCE, lnum: 1, text: 'qf'}])
setloclist(0, [{bufnr: SOURCE, lnum: 1, text: 'loc'}])
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})

def Row(layer: string, status: string = 'M', head: string = HEAD, index: string = INDEX): dict<any>
  return {path: REL, layer: layer, status: status, head: head, index: index, orig: ''}
enddef

def Panel()
  assert_equal(1, tabpagenr('$'))
  assert_equal(PANEL, win_getid())
  assert_equal(LAYOUT, winlayout())
  assert_equal('selected', getline('.'))
  assert_equal(HISTORY, getjumplist())
  assert_equal(TICK, getbufvar(SOURCE, 'changedtick'))
  assert_equal('editor only', getbufline(SOURCE, 1)[0])
  assert_equal(ORIGINAL_INDEX, readblob(ROOT .. '/.git/index'))
  assert_equal(CWD, getcwd())
  assert_equal(QF, getqflist({id: 0, changedtick: 0}))
  assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))
  assert_false(exists('g:injected'))
enddef

def Side(name: string, title: string, lines: list<string>)
  assert_equal('vimrcdiskdiff', &filetype)
  assert_equal('nofile', &buftype)
  assert_equal(name, b:vimrc_diff_name)
  assert_equal(title, b:vimrc_diff_label)
  assert_true(&readonly && &diff)
  assert_false(&modified || &modifiable || &buflisted || &swapfile || &modeline)
  assert_equal(lines, getline(1, '$'))
enddef

def Compare(row: dict<any>, left: string, before: list<string>, right: string, after: list<string>,
    pair: string = 'sides')
  assert_true(g:VimrcGitDiff(ROOT, row, pair))
  for i in range(250)
    if tabpagenr('$') > 1
      break
    endif
    sleep 10m
  endfor
  if tabpagenr('$') != 2
    assert_report('comparison never opened ' .. string(row))
    writefile(v:errors, '/dev/stderr')
    cquit 1
  endif
  assert_equal(2, winnr('$'))
  Side(REL, right, after)
  wincmd h
  Side(empty(row.orig) ? REL : row.orig, left, before)
  normal q
  Panel()
enddef

const INDEX_LABEL = '暂存区  CRLF BOM 无末尾换行'
const INDEX_LINES = ['暂存', 'second']
Compare(Row('staged'), 'HEAD  LF', ['head'], INDEX_LABEL, INDEX_LINES)
Compare(Row('working'), INDEX_LABEL, INDEX_LINES, '磁盘  LF', DISK)
Compare(Row('staged', 'A', ''), 'HEAD  无此文件', [''], INDEX_LABEL, INDEX_LINES)
Compare(Row('staged', 'A', '', EMPTY), 'HEAD  无此文件', [''], '暂存区  LF 无末尾换行', [''])
Compare(Row('staged', 'D', HEAD, ''), 'HEAD  LF', ['head'], '暂存区  已删除', [''])
Compare(extend(Row('staged', 'R'), {orig: ORIG}), 'HEAD  LF', ['head'], INDEX_LABEL, INDEX_LINES)
Compare(extend(Row('staged', 'M', HEAD, HEAD), {old_mode: '100644', new_mode: '100755'}),
  'HEAD 100644  LF', ['head'], '暂存区 100755  LF', ['head'])
const OURS = '阶段 2 · ours'
const THEIRS = '阶段 3 · theirs'
const BASE_LABEL = '阶段 1 · base'
Compare(extend(Row('conflict', 'UU'), {base: INDEX, ours: HEAD, theirs: INDEX}),
  BASE_LABEL .. '  CRLF BOM 无末尾换行', INDEX_LINES, OURS .. '  LF', ['head'], 'ours')
Compare(extend(Row('conflict', 'AA'), {base: '', ours: HEAD, theirs: INDEX}),
  BASE_LABEL .. '  无此文件', [''], THEIRS .. '  CRLF BOM 无末尾换行', INDEX_LINES, 'theirs')
Compare(extend(Row('conflict', 'UD'), {base: HEAD, ours: INDEX, theirs: ''}),
  BASE_LABEL .. '  LF', ['head'], THEIRS .. '  已删除', [''], 'theirs')
assert_false(g:VimrcGitDiff(ROOT, Row('staged'), 'ours'))
assert_false(g:VimrcGitDiff(ROOT, extend(Row('conflict'), {base: '', ours: '', theirs: INDEX}), 'ours'))
Compare(extend(Row('conflict', 'UU'), {ours: HEAD, theirs: INDEX}),
  OURS .. '  LF', ['head'], THEIRS .. '  CRLF BOM 无末尾换行', INDEX_LINES)
Compare(extend(Row('conflict', 'UD'), {ours: HEAD, theirs: ''}),
  OURS .. '  LF', ['head'], THEIRS .. '  已删除', [''])
Compare(extend(Row('conflict', 'DU'), {ours: '', theirs: INDEX}),
  OURS .. '  已删除', [''], THEIRS .. '  CRLF BOM 无末尾换行', INDEX_LINES)
assert_false(g:VimrcGitDiff(ROOT, extend(Row('conflict', 'DD'), {ours: '', theirs: ''})))
Compare(Row('untracked', '?', '', ''), '暂存区  无此文件', [''], '磁盘  LF', DISK)
Compare(Row('working', 'A', '', ''), '暂存区  无此文件', [''], '磁盘  LF', DISK)
delete(PATH)
Compare(Row('working', 'D'), INDEX_LABEL, INDEX_LINES, '磁盘  已删除', [''])
writefile(DISK, PATH)
assert_false(g:VimrcGitDiff(ROOT, Row('conflict')))
assert_false(g:VimrcGitDiff(ROOT, Row('staged', 'M', '--filters')))
assert_false(g:VimrcGitDiff(ROOT, Row('working', 'M', '', '')))
assert_false(g:VimrcGitDiff(ROOT, extend(Row('working'), {path: '../other'})))
assert_false(g:VimrcGitDiff(ROOT, Row('working', 'D')))
assert_false(g:VimrcGitDiff(ROOT, extend(Row('untracked', '?', '', ''), {path: '.git/config'})))
g:simpleremote_workspace = {kind: 'ssh'}
assert_false(g:VimrcGitDiff(ROOT, Row('working')))
unlet g:simpleremote_workspace
$GIT_DIR = TMP
assert_false(g:VimrcGitDiff(ROOT, Row('working')))
unlet $GIT_DIR
Panel()

def WaitFailure(message: string)
  for i in range(250)
    if stridx(execute('messages'), message) >= 0
      Panel()
      return
    endif
    sleep 10m
  endfor
  assert_report('Missing error ' .. message .. ' in ' .. execute('messages'))
enddef

for [oid, message] in [[BINARY, '二进制'], [LARGE, 'Git 文件过大'], [repeat('f', 40), '对象不可用']]
  messages clear
  assert_true(g:VimrcGitDiff(ROOT, Row('working', 'M', HEAD, oid)))
  WaitFailure(message)
endfor

# The disk right side must still match when the asynchronous read finishes.
messages clear
assert_true(g:VimrcGitDiff(ROOT, Row('working')))
writefile(['DISK', 'unchanged'], PATH)
WaitFailure('对比期间工作区内容已变化')
writefile(DISK, PATH)

# Moving to another row, leaving the panel or refreshing invalidates a job.
assert_true(g:VimrcGitDiff(ROOT, Row('staged')))
cursor(1, 1)
sleep 150m
cursor(2, 1)
Panel()
assert_true(g:VimrcGitDiff(ROOT, Row('staged')))
wincmd p
sleep 100m
assert_equal(SOURCE, bufnr())
win_gotoid(PANEL)
Panel()
assert_true(g:VimrcGitDiff(ROOT, Row('working')))
doautocmd FocusLost
sleep 100m
Panel()
assert_true(g:VimrcGitDiff(ROOT, Row('staged')))
setlocal modifiable
setline(1, 'refreshed')
setlocal nomodified nomodifiable
sleep 100m
Panel()
assert_true(g:VimrcGitDiff(ROOT, Row('staged')))
Compare(Row('working'), INDEX_LABEL, INDEX_LINES, '磁盘  LF', DISK)
sleep 100m
Panel()

# Test timeouts and explicit cancellation without relying on system Git
# being slow. No temporary output or stale callback may survive retirement.
const BIN = TMP .. '/bin'
const SAVED_PATH = $PATH
mkdir(BIN)
writefile(['#!/bin/sh', 'exec sleep 2'], BIN .. '/git')
setfperm(BIN .. '/git', 'rwx------')
$PATH = BIN .. ':' .. SAVED_PATH
const TEMP_DIR = fnamemodify(tempname(), ':h')
const BEFORE = readdir(TEMP_DIR)
messages clear
g:vimrc_git_diff_timeout = 25
assert_true(g:VimrcGitDiff(ROOT, Row('staged')))
WaitFailure('读取 Git 对象超时')
unlet g:vimrc_git_diff_timeout
assert_true(g:VimrcGitDiff(ROOT, Row('working')))
g:VimrcStopGitDiff()
assert_true(g:VimrcGitDiff(ROOT, Row('working')))
doautocmd User SimpleRemoteWorkspaceChanged
assert_true(g:VimrcGitDiff(ROOT, Row('working')))
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
sleep 100m
assert_equal(BEFORE, readdir(TEMP_DIR))
$PATH = SAVED_PATH
Panel()
assert_equal(DISK, readfile(PATH))

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
