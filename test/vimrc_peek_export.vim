vim9script

set nomore hidden
const ROOT = tempname()
mkdir(ROOT)
const ORIGIN = ROOT .. '/origin.txt'
const LIVE = ROOT .. '/live.txt'
const DISK = ROOT .. '/代码 [工] # | let g:injected=1 | .txt'
const PREFIX = "😀e\u0301中文"
const TEXT = PREFIX .. '目标()'
const NEXT = 'return 目标'
var source = mapnew(range(1, 256), (_, n) => printf('line %d', n))
source[120] = TEXT
source[122] = NEXT
writefile(source, DISK)
writefile(['source'], ORIGIN)
writefile(['not on the disk'], LIVE)
execute 'edit ' .. fnameescape(LIVE)
const OTHER = bufnr()
setline(1, NEXT)
execute 'edit ' .. fnameescape(ORIGIN)
const WIN = win_getid()
const BUF = bufnr()
setline(1, 'unsaved')
cursor(1, 3)
@/ = 'preserved'
setreg('"', 'intact')
setqflist([{bufnr: BUF, lnum: 1, text: 'old search'}])
setloclist(0, [{bufnr: OTHER, lnum: 1, text: 'old build'}])
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})
const HISTORY = getjumplist()
const VIEW = winsaveview()
const HIT = {path: DISK, lnum: 121, character: 6, end_character: 8, needle: '目标'}
const LSP = {path: LIVE, lnum: 1, character: 7, end_character: 9}
const LAST = {path: DISK, lnum: 123, character: 7, end_character: 9}
const STALE = extend(copy(HIT), {needle: '目标2'})
const INVALID = [
  STALE, extend(copy(HIT), {character: 1}), extend(copy(HIT), {end_character: 7}),
  extend(copy(HIT), {end_character: 9}), extend(copy(HIT), {end_character: 900}),
  {path: DISK, lnum: 121, character: 6, needle: '目标'}, {path: DISK, lnum: 300, character: 0},
  {path: ROOT .. '/missing', lnum: 1, character: 0}, {path: 'relative', lnum: 1, character: 1},
]
for row in INVALID
  try
    g:VimrcPeekTarget(row)
    assert_report('accepted invalid result ' .. string(row))
  catch
    assert_notmatch('^Vim', v:exception)
  endtry
endfor

# The requested excerpt size is part of the jump confirmation.
const WIDE = g:VimrcPeekTarget(HIT, 150)
assert_equal([21, 201, strlen(PREFIX) + 1, strlen('目标')],
  [WIDE.first, len(WIDE.lines), WIDE.col, WIDE.length])
assert_equal(g:VimrcPeekTarget(HIT), g:VimrcPeekTarget(HIT, -3))
assert_false(bufexists(DISK))
assert_equal(0, g:VimrcPeekExport([], 'empty', false))
assert_equal(0, g:VimrcPeekExport(INVALID, 'stale', true))
setbufvar(OTHER, 'vimrc_remote_read', {pending: true})
assert_equal(0, g:VimrcPeekExport([LSP], 'remote', false))
setbufvar(OTHER, 'vimrc_remote_read', {})
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))
assert_false(bufexists(DISK))

# Preserve selection through omitted invalid rows and interleaved files.
const FIELDS = {title: 0, nr: 0, idx: 0, context: 0, items: 0}
assert_equal(3, g:VimrcPeekExport([HIT, STALE, INVALID[1], LSP, LAST], '查看目标', false, 3))
var qf = getqflist(FIELDS)
assert_equal(['查看目标', 2, 2, 'peek', 2, false],
  [qf.title, qf.nr, qf.idx, qf.context.vimrc, qf.context.skipped, qf.context.limited])
assert_equal([TEXT, NEXT, NEXT], mapnew(qf.items, (_, item) => item.text))
const COLUMN = strlen(PREFIX) + 1
assert_equal([COLUMN, 8, 8], mapnew(qf.items, (_, item) => item.col))
assert_equal([COLUMN + 6, 14, 14], mapnew(qf.items, (_, item) => item.end_col))
assert_equal({vimrc_grep: true, line: TEXT, matches: [[COLUMN - 1, COLUMN + 5]]},
  qf.items[0].user_data)
assert_equal(OTHER, qf.items[1].bufnr)
assert_equal(DISK, fnamemodify(bufname(qf.items[0].bufnr), ':p'))
assert_false(bufloaded(DISK))
assert_equal(QF, getqflist({nr: 1, id: 0, changedtick: 0})->filter((k, _) => k !=# 'nr'))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))
assert_false(exists('g:injected'))

# Re-read dirty buffers, including removed matches. A list on the owning
# window must not replace the quickfix stack or open any new windows.
const LIVE_HIT = extend(copy(LSP), {needle: '目标'})
assert_equal(1, g:VimrcPeekExport([LIVE_HIT], '局部', true))
var loc = getloclist(WIN, FIELDS)
assert_equal([2, OTHER, NEXT], [loc.nr, loc.items[0].bufnr, loc.items[0].text])
setbufline(OTHER, 1, 'return 其他')
assert_equal(0, g:VimrcPeekExport([LIVE_HIT], 'stale', true))
assert_equal(loc, getloclist(WIN, FIELDS))
assert_equal(qf, getqflist(FIELDS))
assert_equal([WIN, BUF, 1, 'unsaved', 'intact', 'preserved'],
  [win_getid(), bufnr(), winnr('$'), getline(1), getreg('"'), @/])
assert_equal(HISTORY, getjumplist())
assert_equal(VIEW, winsaveview())

# Cap large result sets, preserving the original order of the bounded prefix.
var many = repeat([HIT], 513)
assert_equal(512, g:VimrcPeekExport(many, 'many', false, 512))
qf = getqflist(FIELDS)
assert_true(qf.context.limited)
assert_equal([512, 1], [qf.idx, qf.context.skipped])
assert_false(bufloaded(DISK))

# A repeated hit in the first file must not charge the read budget twice.
# Each file costs 4 MiB. The last one would exceed the 16 MiB allowance.
var files: list<dict<any>> = []
for i in range(5)
  var path = ROOT .. '/part-' .. i
  writefile(repeat([repeat('x', 4095)], 1024), path)
  add(files, {path: path, lnum: 1, character: 0})
endfor
insert(files, {path: files[0].path, lnum: 40, character: 20})
assert_equal(5, g:VimrcPeekExport(files, 'bounded', true))
loc = getloclist(WIN, FIELDS)
assert_true(loc.context.limited)
assert_equal(1, loc.context.skipped)
assert_false(bufexists(files[-1].path))
assert_equal([40, 1, 1, 1, 1], mapnew(loc.items, (_, item) => item.lnum))

g:VimrcPeekJump(HIT, WIDE, false)
assert_equal([DISK, 121, COLUMN], [expand('%:p'), line('.'), col('.')])
execute "normal! \<C-O>"
assert_equal([BUF, 1, 3], [bufnr(), line('.'), col('.')])
# Explicit split requests must not steal an existing target pane.
set switchbuf=useopen,usetab
execute 'vertical split ' .. fnameescape(DISK)
const PEER = win_getid()
cursor(1, 1)
win_gotoid(WIN)
g:VimrcPeekJump(HIT, g:VimrcPeekTarget(HIT, 72), true)
assert_equal([3, 121, COLUMN], [winnr('$'), line('.'), col('.')])
assert_notequal(PEER, win_getid())
assert_equal(1, line('.', PEER))
assert_equal(BUF, winbufnr(WIN))
# Reuse native match spans for one-buffer multi-edit, including two hits on
# a single line. Keep the selected occurrence primary and undo in one step.
execute 'set runtimepath^=' .. fnameescape(g:vimrc_root .. '/runtime')
runtime plugin/simplemulti.vim
const ORIGINAL = ['开头😀猫x，猫x', '保留', '尾猫x']
setline(1, ORIGINAL)
cursor(2, 1)
var matches = mapnew([[1, 4], [1, 7], [3, 1]], (_, pos) =>
  ({path: DISK, lnum: pos[0], character: pos[1], end_character: pos[1] + 2, needle: '猫x'}))
assert_equal(4, g:VimrcPeekExport(matches + [LSP], 'multi', false, 1))
SimpleMultiFromQuickfix
assert_equal(repeat(['猫x'], 3), simplemulti#SelectionTexts())
assert_equal(2, simplemulti#Summary().primary)
&l:undolevels = &l:undolevels
SimpleMultiReplace 新
assert_equal(['开头😀新，新', '保留', '尾新'], getline(1, 3))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(ORIGINAL, getline(1, 3))

# Direct selection never round-trips through quickfix. The selected row
# stays primary even if other-file rows are skipped and spans are sorted.
const BEFORE_QF = getqflist({id: 0, changedtick: 0})
const BEFORE_LOC = getloclist(0, {id: 0, changedtick: 0})
cursor(3, 4)
assert_true(g:VimrcPeekSelect([LSP, matches[2], matches[0]], 0))
assert_equal(2, simplemulti#Summary().primary, 'other-file focus falls back to the source caret')
cursor(2, 1)
const BEFORE_CURSOR = getcurpos()
assert_true(g:VimrcPeekSelect([matches[2], LSP, matches[1], matches[0]], 2))
assert_equal(repeat(['猫x'], 3), simplemulti#SelectionTexts())
assert_equal(2, simplemulti#Summary().primary)
assert_equal(BEFORE_CURSOR, getcurpos())
const SNAPSHOT = simplemulti#SelectionSnapshot()
const START_ONLY = {path: DISK, lnum: 3, character: 1}
const BROKEN = [
  extend(copy(matches[1]), {needle: '过期'}),
  extend(copy(matches[2]), {lnum: 300}),
  extend(copy(matches[0]), {character: 3}),
  extend(copy(START_ONLY), {end_character: 100}),
  START_ONLY, matches[0],
  {path: DISK, lnum: 1, character: 5, end_character: 7},
]
for invalid in BROKEN
  assert_false(g:VimrcPeekSelect([matches[0], invalid], 0))
  assert_equal(SNAPSHOT, simplemulti#SelectionSnapshot())
endfor
assert_false(g:VimrcPeekSelect([LSP], 0))
assert_false(g:VimrcPeekSelect(matches, -1))
assert_false(simplemulti#SelectRanges([{lnum: 2, col: 1, length: 3}], {lnum: 1}))
setlocal readonly
assert_false(g:VimrcPeekSelect(matches, 0))
setlocal noreadonly
g:simplemulti_max_selections = 2
assert_false(g:VimrcPeekSelect(matches, 0))
g:simplemulti_max_selections = 1000
assert_equal(SNAPSHOT, simplemulti#SelectionSnapshot())
# A semantic range can be passed without a literal. Apply only the two
# filtered spans, leaving the other occurrence on the first line alone.
assert_true(g:VimrcPeekSelect([LSP, extend(copy(START_ONLY), {end_character: 3}), matches[0]], 1))
assert_equal(2, simplemulti#Summary().primary)
assert_equal(repeat(['猫x'], 2), simplemulti#SelectionTexts())
&l:undolevels = &l:undolevels
SimpleMultiReplace 新
assert_equal(['开头😀新，猫x', '保留', '尾新'], getline(1, 3))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(ORIGINAL, getline(1, 3))
assert_equal(BEFORE_QF, getqflist({id: 0, changedtick: 0}))
assert_equal(BEFORE_LOC, getloclist(0, {id: 0, changedtick: 0}))
assert_equal(['return 其他'], getbufline(OTHER, 1))
assert_equal(['source'], readfile(ORIGIN))
assert_equal(['not on the disk'], readfile(LIVE))
delete(ROOT, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
