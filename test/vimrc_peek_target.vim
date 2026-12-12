vim9script

set nomore hidden
const TMP = tempname()
const ROOT = TMP .. '/代码 root'
const ORIGIN = ROOT .. '/origin.txt'
const FILE = ROOT .. '/src/二 [x] # | let g:injected=1 | .txt'
const EXTERNAL = ROOT .. '-other/lib.txt'
mkdir(ROOT .. '/src', 'p')
mkdir(ROOT .. '-other')
mkdir(TMP .. '/autoload')
writefile(['vim9script',
  'export def UriToPath(uri: string): string',
  '  g:decoded += 1',
  "  var path = substitute(strpart(uri, 7), '%20', ' ', 'g')",
  "  return substitute(path, '%23', '#', 'g')",
  'enddef'], TMP .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc.vim')
g:decoded = 0
writefile(['source', 'old'], ORIGIN)
writefile(['disk'], EXTERNAL)
const PREFIX = "😀e\u0301文  "
var disk = mapnew(range(1, 21), (_, n) => 'disk ' .. n)
disk[9] = PREFIX .. '目标 = 1'
writefile(disk, FILE)
execute 'edit ' .. fnameescape(EXTERNAL)
const OTHER = bufnr()
setline(1, 'unsaved')
execute 'edit ' .. fnameescape(ORIGIN)
const SOURCE = bufnr()
const WIN = win_getid()
setline(2, 'changed')
cursor(2, 4)
@/ = 'preserved'
setreg('"', 'intact')
setqflist([{bufnr: SOURCE, lnum: 1, text: 'search'}])
setloclist(0, [{bufnr: OTHER, lnum: 1, text: 'local'}])
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})
const HISTORY = getjumplist()

def Rejected(row: dict<any>, snapshot: dict<any> = {})
  try
    if empty(snapshot)
      g:VimrcPeekTarget(row)
    else
      g:VimrcPeekJump(row, snapshot, false)
    endif
    assert_report('should have rejected ' .. string(row))
  catch
    assert_notmatch('^Vim', v:exception)
  endtry
  assert_equal(SOURCE, bufnr())
  assert_equal(WIN, win_getid())
enddef

const URI = 'file://' .. substitute(substitute(FILE, ' ', '%20', 'g'), '#', '%23', 'g')
const LOCATION = {uri: URI, line: 9, character: 7, end_line: 9, end_character: 9}
const SECOND = {uri: EXTERNAL, line: 0, character: 0}
var invalid: list<any> = [0, {}, {uri: 1, line: 0, character: 0},
  {uri: FILE, line: true, character: 0}, {uri: FILE, line: 0, character: -1}]
for uri in ['file://remote/etc/a', 'file://localhost/etc/a', 'file:///bad%00name',
    'file:////remote/path', 'remote://host/path', '/foo/../bar', 'relative', "/bad\nname"]
  add(invalid, {uri: uri, line: 0, character: 0})
endfor
var result = g:VimrcPeekLocations([LOCATION, SECOND, LOCATION] + invalid, ROOT)
assert_equal(len(invalid), result.skipped)
assert_false(result.limited)
assert_equal(2, len(result.rows))
assert_equal(1, g:decoded, 'one decode per distinct file URI')
const TARGET = result.rows[0]
const LIB = result.rows[1]
assert_equal(FILE, TARGET.path)
assert_equal(strpart(FILE, strlen(ROOT) + 1), TARGET.label)
assert_equal(EXTERNAL, LIB.label)
assert_equal(10, TARGET.lnum)
assert_equal(7, TARGET.character)
var many = mapnew(range(600), (_, n) => ({uri: URI, line: n, character: 1}))
result = g:VimrcPeekLocations(many, ROOT)
assert_true(result.limited)
assert_equal(512, len(result.rows))
assert_equal(512, result.rows[-1].lnum)
assert_equal(2, g:decoded)

# The disk preview reads neither a buffer nor Vim modelines, and uses UTF-16
# offsets even when the prefix has both a surrogate pair and a combining mark.
const SNAP = g:VimrcPeekTarget(TARGET)
assert_equal(0, SNAP.buf)
assert_equal(4, SNAP.first)
assert_equal(disk[3 : 15], SNAP.lines)
assert_equal(strlen(PREFIX) + 1, SNAP.col)
assert_equal(strlen('目标'), SNAP.length)
assert_false(has_key(g:VimrcPeekTarget(extend(copy(TARGET), {end_character: 200})), 'length'))
Rejected(extend(copy(TARGET), {character: 1}))
Rejected(extend(copy(TARGET), {character: 999}))
Rejected(extend(copy(TARGET), {lnum: 90}))
assert_false(bufexists(FILE))
# Vim's getbufinfo(string) would treat these as patterns for origin.txt.
for name in ['origin', 'origin.*', '[o]rigin.txt', 'o?igin.txt']
  var literal = ROOT .. '/' .. name
  writefile([name], literal)
  var sample = g:VimrcPeekTarget({path: literal, lnum: 1, character: 0})
  assert_equal([name], sample.lines)
  assert_equal(0, sample.buf)
endfor
const LIVE = g:VimrcPeekTarget(LIB)
assert_equal(['unsaved'], LIVE.lines)
assert_equal(OTHER, LIVE.buf)
setbufline(OTHER, 1, 'another')
Rejected(LIB, LIVE)
setbufvar(OTHER, 'vimrc_large_file', 1)
Rejected(LIB)
setbufvar(OTHER, 'vimrc_large_file', 0)
setbufvar(OTHER, '&binary', 1)
Rejected(LIB)
setbufvar(OTHER, '&binary', 0)
g:simpleremote_workspace = {kind: 'ssh'}
Rejected(TARGET)
unlet g:simpleremote_workspace
setlocal bufhidden=wipe
Rejected(TARGET, SNAP)
setlocal bufhidden=
assert_equal(HISTORY, getjumplist())

# An equal-length edit outside the excerpt still invalidates confirmation.
writefile(['DISK 1'] + disk[1 :], FILE)
Rejected(TARGET, SNAP)
var bad = TMP .. '/bad.txt'
var row = {path: bad, lnum: 1, character: 0}
for content in [["a\nb"], ["bad\xff"], ["\xed\xa0\x80"], ["\xf4\x90\x80\x80"], [repeat('a', 20000)]]
  writefile(content, bad)
  Rejected(row)
endfor
delete(bad)
Rejected(row)
writefile(disk, FILE)
assert_false(bufexists(FILE))

# Explicit jumps retain history and never save the dirty source, even with
# autowriteall enabled. A split jump also leaves the original window in place.
set nohidden autowriteall
g:VimrcPeekJump(TARGET, g:VimrcPeekTarget(TARGET), false)
set hidden noautowriteall
assert_equal(FILE, expand('%:p'))
assert_equal([10, SNAP.col], [line('.'), col('.')])
assert_false(exists('g:injected'))
execute "normal! \<C-O>"
assert_equal([SOURCE, 2, 4], [bufnr(), line('.'), col('.')])
assert_equal(['source', 'old'], readfile(ORIGIN))
assert_true(&modified)
g:VimrcPeekJump(LIB, g:VimrcPeekTarget(LIB), true)
assert_equal(2, winnr('$'))
assert_equal(OTHER, bufnr())
assert_equal('another', getline(1))
assert_equal(SOURCE, winbufnr(WIN))
close
row = {path: ORIGIN, lnum: 1, character: 1}
g:VimrcPeekJump(row, g:VimrcPeekTarget(row), false)
assert_equal([1, 2], [line('.'), col('.')])
execute "normal! \<C-O>"
assert_equal([SOURCE, 2, 4], [bufnr(), line('.'), col('.')])
assert_equal('preserved', @/)
assert_equal('intact', getreg('"'))
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(WIN, {id: 0, changedtick: 0}))
assert_equal(['disk'], readfile(EXTERNAL))
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
