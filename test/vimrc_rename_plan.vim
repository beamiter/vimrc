vim9script

set nomore hidden
const TMP = tempname()
const ROOT = TMP .. '/代码 root'
const A = ROOT .. '/a [b] #.txt'
const B = ROOT .. '/src/b.txt'
const C = ROOT .. '/empty'
const URI = 'file://' .. substitute(substitute(A, ' ', '%20', 'g'), '#', '%23', 'g')
const OUT = ROOT .. '-other/file'
mkdir(ROOT .. '/src', 'p')
mkdir(ROOT .. '-other')
mkdir(TMP .. '/autoload')
writefile(['vim9script',
  'export def UriToPath(uri: string): string',
  "  var path = substitute(strpart(uri, 7), '%20', ' ', 'g')",
  "  return substitute(path, '%23', '#', 'g')",
  'enddef'], TMP .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc.vim')
const PREFIX = "😀e\u0301文 "
const RAW = ["\uFEFF" .. PREFIX .. "old old\r", "two\r", 'three']
writefile(RAW, A, 'b')
writefile(['disk'], B)
writefile([], C)
writefile(['out'], OUT)

def Edit(row: number, col: number, end_row: number, last: number, text: string): dict<any>
  return {line: row, character: col, end_line: end_row, end_character: last, new_text: text}
enddef

const FIRST = Edit(0, 6, 0, 9, 'renamed')
const INSERT = Edit(0, 0, 0, 0, 'start')
def Op(uri: string, edits: list<any> = [INSERT]): dict<any>
  return {kind: 'edit', uri: uri, edits: edits}
enddef

def Reject(edit: dict<any>, versions: dict<any> = {}, root: string = ROOT)
  try
    g:VimrcRenamePlan(root, edit, versions)
    assert_report('should have rejected ' .. strpart(string(edit), 0, 150))
  catch
    assert_notmatch('^Vim', v:exception, v:throwpoint)
  endtry
enddef

execute 'edit ' .. fnameescape(B)
setline(1, ['unsaved old', 'tail'])
cursor(2, 2)
@/ = 'preserved'
const VERSIONS = {[B]: {buf: bufnr(), tick: b:changedtick}}
const BUFFERS = mapnew(getbufinfo(), (_, info) => info.bufnr)
const WORK = {operations: [Op(B, [Edit(0, 8, 1, 1, "new\r\nmore ")]),
  Op(URI, [Edit(0, 10, 0, 13, 'x'), FIRST])], changes: [{uri: A, edits: [FIRST]}]}
const PLAN = g:VimrcRenamePlan(ROOT, WORK, VERSIONS)
assert_equal([A, B], mapnew(PLAN, (_, f) => f.path))
assert_equal({path: A, buf: 0, tick: -1, mtime: getftime(A), size: getfsize(A),
  disk_hash: sha256(join(RAW, "\n")), before: [PREFIX .. 'old old', 'two', 'three'],
  after: [PREFIX .. 'renamed x', 'two', 'three'], count: 2, lnum: 1, col: strlen(PREFIX) + 1}, PLAN[0])
assert_equal({path: B, buf: bufnr(), tick: b:changedtick, mtime: getftime(B), size: getfsize(B),
  disk_hash: sha256("disk\n"), before: ['unsaved old', 'tail'],
  after: ['unsaved new', 'more ail'], count: 1, lnum: 1, col: 9}, PLAN[1])
const LEGACY = {changes: [{uri: C, edits: [INSERT, Edit(0, 0, 0, 0, "\nend")]}]}
var file = g:VimrcRenamePlan(ROOT .. '/', LEGACY, {})[0]
assert_equal([''], file.before)
assert_equal(['start', 'end'], file.after)
file = g:VimrcRenamePlan(ROOT, {operations: [Op(A, [Edit(0, 0, 2, 5, '')])]}, {})[0]
assert_equal([''], file.after)
file = g:VimrcRenamePlan(ROOT, {operations: [Op(A, [Edit(0, 3, 0, 4, '')])]}, {})[0]
assert_equal('😀e文 old old', file.after[0])

for kind in ['create', 'rename', 'delete', 'unknown']
  Reject({operations: [Op(A), {kind: kind, uri: C}], changes: LEGACY.changes})
endfor
for edit in [{}, {operations: 1}, {changes: {}}, {operations: [{}]}, {operations: [{kind: 3}]},
    {operations: [Op(A, [])]}, {operations: [Op(A), Op(URI)]},
    {operations: [Op(A, repeat([INSERT], 4097))]}, {operations: repeat([Op(A)], 101)}]
  Reject(edit)
endfor
for edits in [[{}], [4], [{line: 0, character: false, new_text: ''}],
    [Edit(0, 1, 0, 2, 'x')], [Edit(0, 0, 0, 1, 'x')],
    [Edit(0, 0, 0, 14, '')], [Edit(-1, 0, 0, 2, '')], [Edit(2, 0, 3, 0, '')],
    [Edit(1, 0, 0, 0, '')], [Edit(1, 0, 1, 1, "a\rb")], [Edit(1, 0, 1, 1, "\xff")],
    [FIRST, FIRST], [Edit(0, 4, 1, 2, ''), FIRST], [FIRST, Edit(0, 7, 0, 7, 'x')],
    [Edit(0, 0, 0, 0, repeat('a', 20000))], [Edit(0, 6, 0, 9, 'old')]]
  Reject({operations: [Op(A, edits)]})
endfor
for uri in [OUT, 'relative', ROOT .. '/missing', 'file://host' .. A, 'file:////' .. A,
    'file://' .. C .. '%00', 'file://' .. C .. '?query', 'file://' .. C .. '#fragment',
    ROOT .. '//empty', ROOT .. '/src/../empty', ROOT .. '/src', ROOT .. "/\nempty"]
  Reject({operations: [Op(A), Op(uri)]})
endfor
if executable('ln')
  system('ln -s ' .. shellescape(C) .. ' ' .. shellescape(ROOT .. '/link'))
  assert_equal(0, v:shell_error)
  Reject({operations: [Op(ROOT .. '/link')]})
endif
for bad in [["a\nb"], ["\xff"], ["\xed\xa0\x80"], ["one\r", 'two', 'three']]
  writefile(bad, C, 'b')
  Reject(LEGACY)
endfor
writefile([], C)
g:vimrc_remote_workspace = {kind: 'ssh'}
Reject(LEGACY)
unlet g:vimrc_remote_workspace
Reject(WORK)
Reject(WORK, {[B]: {buf: bufnr() + 1, tick: b:changedtick}})
Reject(WORK, {[B]: {buf: bufnr(), tick: b:changedtick - 1}})
Reject(LEGACY, {[C]: {buf: 31, tick: 2}})
setlocal readonly
Reject(WORK, VERSIONS)
setlocal noreadonly
assert_equal(BUFFERS, mapnew(getbufinfo(), (_, info) => info.bufnr))
assert_equal([VERSIONS[B].buf, VERSIONS[B].tick, 2, 2], [bufnr(), b:changedtick, line('.'), col('.')])
assert_equal('preserved', @/)
assert_equal(['unsaved old', 'tail'], getline(1, '$'))
assert_true(&modified)
assert_equal(RAW, readfile(A, 'b'))
assert_equal(['disk'], readfile(B))
assert_equal([], readfile(C))
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
