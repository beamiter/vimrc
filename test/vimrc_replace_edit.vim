vim9script

set nomore
const TMP = tempname()
const PROJECT = TMP .. '/代码 root'
mkdir(PROJECT .. '/sub', 'p')
mkdir(PROJECT .. '/.git')
mkdir(PROJECT .. '-other')
const A = PROJECT .. '/first.vim'
const B = PROJECT .. '/sub/中 [a]:b%#|.vim'
const C = PROJECT .. '/sub/hidden.vim'
const D = PROJECT .. '/sub/visited.vim'
const OUTSIDE = PROJECT .. '-other/other.vim'
const DISK = ['first', 'two', 'third']
for path in [A, B, C, D, OUTSIDE]
  writefile(DISK, path)
endfor
mkdir(TMP .. '/autoload')
writefile(['vim9script',
  'g:cc_events = {}',
  'export def OnTextChanged()',
  '  g:cc_events[string(bufnr())] = [win_gettype(), win_getid(), getline(1), &modified]',
  '  if bufnr() == g:cc_throw',
  "    throw 'provider failed'",
  '  endif',
  'enddef'], TMP .. '/autoload/simplecc.vim')
execute 'set runtimepath^=' .. fnameescape(TMP)

def Open(path: string): number
  execute 'edit ' .. fnameescape(path)
  return bufnr()
enddef

def Row(path: string, buf: number, lnum: number, after: string = 'updated'): dict<any>
  return {path: path, buf: buf, lnum: lnum, after: after,
    before: buf == 0 ? readfile(path)[lnum - 1] : getbufline(buf, lnum)[0],
    tick: buf == 0 ? -1 : getbufvar(buf, 'changedtick'), mtime: getftime(path), size: getfsize(path)}
enddef

def Reject(rows: list<dict<any>>, reason: string, root: string = PROJECT)
  try
    g:VimrcApplyReplacements(root, rows)
    assert_report('should have refused ' .. reason)
  catch
    assert_match(reason, v:exception)
  endtry
enddef

def RejectUndo(reason: string)
  try
    g:VimrcUndoReplacements()
    assert_report('should have refused undo ' .. reason)
  catch
    assert_match(reason, v:exception)
  endtry
enddef

assert_false(g:VimrcCanUndoReplacements())
Reject([], '没有选中')
RejectUndo('没有可撤回')
const TWO = Open(B)
setline(3, 'hidden unsaved')
const ONE = Open(A)
setline(2, 'active unsaved')
setlocal undolevels=53
cursor(2, 4)
setqflist([{bufnr: ONE, lnum: 2, text: 'search'}])
setloclist(0, [{bufnr: TWO, lnum: 1, text: 'diagnostic'}])
setreg('"', 'intact')
setreg('/', 'last search')
redraw
const ORIGIN = win_getid()
const BEFORE = winsaveview()
const HISTORY = getjumplist()
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})
const LITERAL = '\=bad()&~\1|quit 中文😀'
var rows = [Row(B, TWO, 3), Row(A, ONE, 3, ''), Row(C, 0, 2), Row(A, ONE, 1, LITERAL), Row(B, TWO, 1)]
assert_false(bufexists(C))
assert_equal(5, g:VimrcApplyReplacements(PROJECT, rows))
const THREE = bufadd(C)
assert_true(buflisted(THREE))
assert_equal('vim', getbufvar(THREE, '&filetype'))
assert_equal([LITERAL, 'active unsaved', ''], getline(1, '$'))
assert_equal(['updated', 'two', 'updated'], getbufline(TWO, 1, '$'))
assert_equal(['first', 'updated', 'third'], getbufline(THREE, 1, '$'))
assert_equal(53, &l:undolevels)
assert_equal(-123456, getbufvar(TWO, '&l:undolevels'))
assert_true(&modified)
assert_true(getbufvar(TWO, '&modified'))
assert_true(getbufvar(THREE, '&modified'))
assert_true(g:VimrcCanUndoReplacements(PROJECT))
assert_false(g:VimrcCanUndoReplacements(PROJECT .. '-other'))
for path in [A, B, C]
  assert_equal(DISK, readfile(path))
endfor
# The preview can be discarded or mutated without altering the undo record.
rows[0].before = 'changed after applying'
assert_equal(5, g:VimrcUndoReplacements())
assert_false(g:VimrcCanUndoReplacements())
assert_equal(['first', 'active unsaved', 'third'], getline(1, '$'))
assert_equal(['first', 'two', 'hidden unsaved'], getbufline(TWO, 1, '$'))
assert_equal(DISK, getbufline(THREE, 1, '$'))
assert_true(&modified)
assert_true(getbufvar(TWO, '&modified'))
assert_false(getbufvar(THREE, '&modified'))
assert_equal(ORIGIN, win_getid())
assert_equal(ONE, bufnr())
assert_equal(BEFORE, winsaveview())
assert_equal(HISTORY, getjumplist())
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))
assert_equal('intact', getreg('"'))
assert_equal('last search', getreg('/'))
assert_false(exists('g:cc_events'), 'replacements must not autoload SimpleCC')

# Simulate a review window with one visible and two hidden targets. A failing
# provider must not leak a popup, drop changes, or silence other notifications.
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc.vim')
g:cc_throw = TWO
var other = popup_create('unrelated', {})
var options = getbufvar(TWO, '&')
var clean = getbufvar(THREE, '&')
botright new
setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted
const REVIEW = win_getid()
const CURSOR = getcurpos(ORIGIN)
const TOPLINE = getwininfo(ORIGIN)[0].topline
assert_equal(3, g:VimrcApplyReplacements(PROJECT,
  [Row(A, ONE, 1), Row(B, TWO, 1), Row(C, THREE, 1)]))
assert_equal(['', ORIGIN, 'updated', true], g:cc_events[string(ONE)])
assert_equal('popup', g:cc_events[string(TWO)][0])
assert_equal(['updated', true], g:cc_events[string(TWO)][2 :])
assert_equal(['updated', true], g:cc_events[string(THREE)][2 :])
assert_equal([other], popup_list())
assert_equal(REVIEW, win_getid())
g:cc_events = {}
assert_equal(3, g:VimrcUndoReplacements())
assert_equal(['', ORIGIN, 'first', true], g:cc_events[string(ONE)])
assert_equal(['first', true], g:cc_events[string(TWO)][2 :])
assert_equal(['first', false], g:cc_events[string(THREE)][2 :])
assert_equal(options, getbufvar(TWO, '&'))
assert_equal(clean, getbufvar(THREE, '&'))
assert_equal(REVIEW, win_getid())
assert_equal([other], popup_list())
assert_equal(CURSOR, getcurpos(ORIGIN))
assert_equal(TOPLINE, getwininfo(ORIGIN)[0].topline)
popup_close(other)
close
assert_equal(ORIGIN, win_getid())
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))

# A single native undo reverts only this batch in that buffer. Subsequent
# grouped undo must refuse to overwrite this intervening individual undo.
assert_equal(3, g:VimrcApplyReplacements(PROJECT,
  [Row(A, ONE, 1), Row(A, ONE, 3), Row(C, THREE, 1)]))
undo
assert_equal(['first', 'active unsaved', 'third'], getline(1, '$'))
assert_false(g:VimrcCanUndoReplacements())
RejectUndo('没有可撤回')
assert_equal(['updated'], getbufline(THREE, 1))
execute 'buffer ' .. THREE
undo
assert_equal(DISK, getline(1, '$'))
assert_false(&modified)
execute 'buffer ' .. ONE

# A disk preview can be visited before application. A subsequent edit or
# write to one file invalidates grouped undo for every member.
var visit = Row(D, 0, 1)
const FOUR = Open(D)
execute 'buffer ' .. ONE
assert_equal(2, g:VimrcApplyReplacements(PROJECT, [Row(A, ONE, 1), visit]))
setbufline(FOUR, 2, 'user edit')
RejectUndo('没有可撤回')
assert_equal('updated', getline(1))
assert_equal(['updated', 'user edit', 'third'], getbufline(FOUR, 1, '$'))
assert_equal(1, g:VimrcApplyReplacements(PROJECT, [Row(A, ONE, 2)]))
write
assert_false(g:VimrcCanUndoReplacements())
RejectUndo('没有可撤回')
assert_equal('updated', readfile(A)[1])

# A stale, non-editable or duplicate target vetoes all selected files.
var good = Row(C, THREE, 2)
var stale = Row(A, ONE, 3)
setline(1, 'user edit')
Reject([good, stale], '已变化')
Reject([good, Row(A, 0, 1, 'other')], '新修改')
Reject([good, good], '重复')
Reject([good, extend(Row(A, ONE, 3), {before: 'stale'})], '第 3 行')
Reject([good, extend(Row(A, ONE, 3), {lnum: 99})], '第 99 行')
Reject([good, Row(A, ONE, 3, "new\nline")], '无效')
setlocal readonly
Reject([good, Row(A, ONE, 3)], '可编辑')
setlocal noreadonly nomodifiable
Reject([good, Row(A, ONE, 3)], '可编辑')
setlocal modifiable
b:vimrc_large_file = 1
Reject([good, Row(A, ONE, 3)], '可编辑')
b:vimrc_large_file = 0
setlocal undolevels=-1
Reject([good, Row(A, ONE, 3)], '可编辑')
setlocal undolevels=53
Reject([good, Row(OUTSIDE, 0, 3)], '普通文件')
Reject([good, Row(PROJECT .. '/../代码 root-other/other.vim', 0, 3)], '普通文件')
var link = PROJECT .. '/alias'
system('ln -s ' .. shellescape(fnamemodify(OUTSIDE, ':h')) .. ' ' .. shellescape(link))
assert_equal(0, v:shell_error)
Reject([good, Row(link .. '/other.vim', 0, 3)], '普通文件')
assert_false(bufloaded(OUTSIDE))
assert_equal(DISK, getbufline(THREE, 1, '$'))
assert_false(getbufvar(THREE, '&modified'))
g:simpleremote_workspace = {kind: 'ssh'}
Reject([good], '本地')
unlet g:simpleremote_workspace

# Loading another buffer can run hooks, so changes during preflight matter.
const HOOK = PROJECT .. '/hook.vim'
writefile(DISK, HOOK)
autocmd BufReadPost hook.vim ++once call setbufline(THREE, 3, 'hook modified')
Reject([good, Row(HOOK, 0, 1)], '已变化')
assert_equal(['first', 'two', 'hook modified'], getbufline(THREE, 1, '$'))
assert_equal(DISK, getbufline(bufadd(HOOK), 1, '$'))

# Same-size disk writes inside a timestamp interval must not result in a
# clean buffer containing older text. A rejected undo leaves all files dirty.
assert_equal(2, g:VimrcApplyReplacements(PROJECT, [Row(HOOK, 0, 1), Row(C, THREE, 1)]))
writefile(['first', 'NEW', 'third'], HOOK)
RejectUndo('不一致\|已变化')
assert_true(getbufvar(bufadd(HOOK), '&modified'))
assert_equal(['updated'], getbufline(THREE, 1))
assert_equal(['first', 'NEW', 'third'], readfile(HOOK))

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
