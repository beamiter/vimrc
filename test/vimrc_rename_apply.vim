vim9script

set nomore
const TMP = tempname()
const ROOT = TMP .. '/代码 root'
mkdir(ROOT .. '/.git', 'p')
const A = ROOT .. '/first.vim'
const B = ROOT .. '/中 [a]:b%#|.vim'
const C = ROOT .. '/empty.vim'
const D = ROOT .. '/hook.vim'
const DISK = ['first', 'old old', 'tail']
writefile(DISK, A)
writefile(["\ufefffirst\r", "old old\r", "tail\r"], B)
writefile([], C)
writefile(DISK, D)
mkdir(TMP .. '/autoload')
writefile(['vim9script', 'g:cc_renames = {}',
  'export def OnTextChanged()',
  "  g:cc_renames[string(bufnr())] = getline(1, '$')",
  'enddef'], TMP .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc.vim')

def Plan(path: string, buf: number, after: list<string>, count: number = 1): dict<any>
  var before = buf == 0 ? readfile(path) : getbufline(buf, 1, '$')
  return {path: path, buf: buf, tick: buf == 0 ? -1 : getbufvar(buf, 'changedtick'),
    size: getfsize(path), mtime: getftime(path), disk_hash: sha256(join(readfile(path, 'b'), "\n")),
    before: empty(before) ? [''] : before, after: after, count: count, lnum: 1, col: 1}
enddef

def Reject(files: list<dict<any>>, reason: string)
  try
    g:VimrcApplyRename(ROOT, files)
    assert_report('should have refused ' .. reason)
  catch
    assert_match(reason, v:exception)
  endtry
enddef

def RejectSave(buf: number, reason: string)
  try
    g:VimrcCheckReplacement(ROOT, buf)
    assert_report('should have refused to save ' .. reason)
  catch
    assert_match(reason, v:exception)
  endtry
enddef

assert_equal('', g:VimrcLastEditKind())
Reject([], '没有可应用')
execute 'edit ' .. fnameescape(A)
const ONE = bufnr()
setline(1, 'unsaved')
const OLD = getline(1, '$')
const NEW = ['unsaved', '名字😀', 'extra', '名字😀', 'tail']
const SHORT = ['new', 'tail']
const RAW = readfile(B, 'b')
var plans = [Plan(A, ONE, copy(NEW), 2), Plan(B, 0, copy(SHORT), 3), Plan(C, 0, ['new'])]
Reject([plans[0], plans[0]], '重复文件')
Reject([plans[0], extend(copy(plans[1]), {after: ["one\ntwo"]})], '无效')
g:vimrc_remote_workspace = {kind: 'ssh'}
Reject(plans, '本地')
unlet g:vimrc_remote_workspace
b:vimrc_remote = {path: A}
Reject([plans[0]], '可编辑')
unlet b:vimrc_remote
Reject([plans[1], extend(copy(plans[0]), {before: ['wrong', 'old old', 'tail']})], '原文已变化')
assert_equal(OLD, getline(1, '$'))
assert_equal(DISK, getbufline(bufadd(B), 1, '$'))
assert_false(bufloaded(C))
const ORIGIN = win_getid()
cursor(3, 2)
normal! ma
setreg('"', 'intact')
setreg('/', 'last search')
assert_equal(6, g:VimrcApplyRename(ROOT, plans))
const TWO = bufadd(B)
const THREE = bufadd(C)
assert_equal(ORIGIN, win_getid())
assert_equal(ONE, bufnr())
assert_equal(NEW, getline(1, '$'))
assert_equal(SHORT, getbufline(TWO, 1, '$'))
assert_equal(['new'], getbufline(THREE, 1, '$'))
assert_equal(5, line("'a"))
assert_equal(NEW, g:cc_renames[string(ONE)])
assert_equal(SHORT, g:cc_renames[string(TWO)])
assert_equal(['new'], g:cc_renames[string(THREE)])
assert_true(buflisted(TWO))
assert_true(buflisted(THREE))
assert_true(getbufvar(TWO, '&bomb'))
assert_equal('dos', getbufvar(TWO, '&fileformat'))
assert_equal('rename', g:VimrcLastEditKind())
assert_true(g:VimrcCanUndoReplacements(ROOT))
assert_true(g:VimrcHasReplacementChanges(ROOT))
assert_equal([[ONE, true, 2], [TWO, false, 3], [THREE, false, 1]],
  mapnew(g:VimrcReplacementFiles(ROOT), (_, f) => [f.buf, f.dirty, f.count]))
RejectSave(ONE, '不属于.*重命名')
g:VimrcCheckReplacement(ROOT, TWO)
g:VimrcCheckReplacement(ROOT, THREE)
assert_equal(DISK, readfile(A))
assert_equal(RAW, readfile(B, 'b'))
assert_equal([], readfile(C))
# The preview is discarded after application. A subsequent failed batch
# must neither alias its text nor replace its undo record.
plans[0].before[1] = 'discarded'
plans[0].after[2] = 'discarded'
plans[1].before[1] = 'discarded'
Reject([plans[0]], '已变化')
assert_equal('rename', g:VimrcLastEditKind())
assert_equal(6, g:VimrcUndoReplacements())
assert_equal('', g:VimrcLastEditKind())
assert_equal(OLD, getline(1, '$'))
assert_equal(DISK, getbufline(TWO, 1, '$'))
assert_equal([''], getbufline(THREE, 1, '$'))
assert_equal(3, line("'a"))
assert_true(&modified)
assert_false(getbufvar(TWO, '&modified'))
assert_false(getbufvar(THREE, '&modified'))
assert_equal(DISK, g:cc_renames[string(TWO)])
assert_equal('intact', getreg('"'))
assert_equal('last search', getreg('/'))
assert_equal([], popup_list())

# Exercise the splice boundaries, including inserts before the first line
# and after the last, and native undo across both a change and insertion.
for text in [['head'] + OLD, OLD + ['end'], OLD[1 :], OLD[ : -2], ['only'], ['a', 'b', 'c'], copy(NEW)]
  assert_equal(1, g:VimrcApplyRename(ROOT, [Plan(A, ONE, text)]))
  assert_equal(text, getline(1, '$'))
  undo
  assert_equal(OLD, getline(1, '$'))
  assert_true(&modified)
  assert_false(g:VimrcCanUndoReplacements())
endfor
try
  g:VimrcUndoReplacements()
  assert_report('should have refused grouped undo after native undo')
catch
  assert_match('没有可撤回的重命名', v:exception)
endtry

# Both workflows share only the most recent batch and its ordinary row count.
var row = {path: A, buf: ONE, tick: b:changedtick, size: getfsize(A), mtime: getftime(A),
  before: OLD[1], after: 'first edit', lnum: 2}
assert_equal(1, g:VimrcApplyReplacements(ROOT, [row]))
assert_equal('replace', g:VimrcLastEditKind())
assert_equal(1, g:VimrcReplacementFiles(ROOT)[0].count)
assert_equal(2, g:VimrcApplyRename(ROOT, [Plan(A, ONE, NEW, 2)]))
assert_equal(2, g:VimrcUndoReplacements())
assert_equal('first edit', getline(2))
assert_false(g:VimrcCanUndoReplacements())

# A later load hook can invalidate an earlier version. No other edit lands.
var good = Plan(B, TWO, SHORT)
var first = Plan(A, ONE, NEW)
autocmd BufReadPost hook.vim ++once call setbufline(ONE, 3, 'hook modified')
Reject([good, first, Plan(D, 0, NEW)], '已变化')
assert_equal(['unsaved', 'first edit', 'hook modified'], getline(1, '$'))
assert_equal(DISK, getbufline(TWO, 1, '$'))
assert_false(getbufvar(TWO, '&modified'))
assert_equal(DISK, getbufline(bufadd(D), 1, '$'))

# Match the current mtime and size to isolate the raw digest check, even
# for a dirty source whose in-memory version intentionally differs.
first = Plan(A, ONE, NEW)
writefile(["first\nold old", 'tail'], A)
first.mtime = getftime(A)
Reject([good, first], '磁盘文件已变化')
writefile(['other', 'old old', 'tail'], A)
first.mtime = getftime(A)
Reject([good, first], '磁盘文件已变化')
assert_equal(DISK, getbufline(TWO, 1, '$'))
assert_false(getbufvar(TWO, '&modified'))
assert_equal(2, g:VimrcApplyRename(ROOT, [good, Plan(A, ONE, NEW)]))
writefile(["\ufeffother\r", "old old\r", "tail\r"], B)
RejectSave(TWO, '磁盘文件已变化')
try
  g:VimrcUndoReplacements()
  assert_report('should have rejected undo of overwritten file')
catch
  assert_match('磁盘文件已变化', v:exception)
endtry
assert_equal(NEW, getline(1, '$'))
assert_equal(SHORT, getbufline(TWO, 1, '$'))
assert_true(getbufvar(TWO, '&modified'))

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
