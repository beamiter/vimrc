vim9script

set nomore hidden
const ROOT = tempname() .. '/project [一]'
const FILE = ROOT .. '/main #.rs'
const EMPTY = ROOT .. '/empty.rs'
const PREFIX = "😀e\u0301文"
const OLD = ['use b;', 'use a;', PREFIX .. '  ']
const RAW = ["\uFEFFuse b;\r", "use a;\r", OLD[2]]
mkdir(ROOT .. '/.git', 'p')
writefile(RAW, FILE, 'b')
writefile([], EMPTY)
execute 'edit ' .. fnameescape(FILE)
setlocal nofixendofline
const BUF = bufnr()
const TICK = b:changedtick
const FORMAT = [&fileformat, &bomb, &endofline, &fixendofline]
assert_equal(['dos', true, false, false], FORMAT)
assert_equal(OLD, getline(1, '$'))
assert_equal('替换', g:VimrcLastEditName())

def Edit(row: number, col: number, last: number, endcol: number, text: string): dict<any>
  return {line: row, character: col, end_line: last, end_character: endcol, new_text: text}
enddef

def Plan(edits: list<any>): list<dict<any>>
  return g:VimrcDocumentPlan(ROOT, BUF, getbufvar(BUF, 'changedtick'), edits)
enddef

def Reject(edits: list<any>, tick: number = TICK, buf: number = BUF, root: string = ROOT)
  try
    g:VimrcDocumentPlan(root, buf, tick, edits)
    assert_report('should have rejected ' .. strpart(string(edits), 0, 100))
  catch
    assert_notmatch('^Vim', v:exception, v:throwpoint)
  endtry
enddef

def RejectApply(files: list<dict<any>>, kind: string = 'format')
  try
    g:VimrcApplyDocument(ROOT, files, kind)
    assert_report('accepted invalid ' .. kind .. ' plan')
  catch
    assert_notmatch('^Vim', v:exception, v:throwpoint)
  endtry
enddef

# Full-document formatting may address the virtual empty line after the
# last LF sent by SimpleCC. No edit may override local EOL policy.
const ORDERED = ['use a;', 'use b;', PREFIX .. '  ']
const TRIM = Edit(2, 5, 2, 7, '')
const INSERT = Edit(3, 0, 3, 0, "tail\r\n")
const WHOLE = Edit(0, 0, 3, 0, join(ORDERED, "\r\n") .. "\r\n")
const SAME = Edit(0, 0, 1, 0, "use b;\n")
assert_equal([], Plan([]))
assert_equal([], Plan([SAME]))
assert_equal([], Plan([Edit(0, 0, 3, 0, join(OLD, "\n") .. "\n")]))
assert_equal([], Plan([Edit(2, 7, 3, 0, '')]))
assert_equal(ORDERED, Plan([WHOLE])[0].after)
assert_equal(ORDERED, Plan([Edit(0, 0, 3, 0, join(ORDERED, "\n"))])[0].after)
assert_equal(OLD + ['tail'], Plan([INSERT])[0].after)
assert_equal(OLD + ['tail'], Plan([Edit(2, 7, 2, 7, "\ntail")])[0].after)
assert_equal(OLD + [''], Plan([Edit(3, 0, 3, 0, "\n")])[0].after)
assert_equal([''], Plan([Edit(0, 0, 3, 0, '')])[0].after)
assert_equal(OLD[: 1], Plan([Edit(2, 0, 3, 0, '')])[0].after)
assert_equal([OLD[0], OLD[1], '😀e文  '], Plan([Edit(2, 3, 2, 4, '')])[0].after)
for engine in [0, 1, 2]
  &regexpengine = engine
  assert_equal(["\u0301one", "\u0301two", "\u0301three"],
    Plan([Edit(0, 0, 3, 0, "\u0301one\n\u0301two\r\n\u0301three\n")])[0].after)
endfor
set regexpengine&
var example = Plan([INSERT, TRIM, SAME])[0]
assert_equal(OLD, example.before)
assert_equal(['use b;', 'use a;', PREFIX, 'tail'], example.after)
assert_equal([BUF, TICK, 2, 3, strlen(PREFIX) + 1], [example.buf, example.tick, example.count, example.lnum, example.col])
assert_equal(sha256(join(RAW, "\n")), example.disk_hash)
assert_equal(TICK, b:changedtick)
assert_false(&modified)

for invalid in [Edit(3, 1, 3, 1, ''), Edit(0, 0, 4, 0, 'bad'),
    Edit(2, 1, 2, 2, ''), Edit(2, 0, 2, 8, ''), Edit(3, 0, 2, 0, ''),
    Edit(1, 0, 1, 1, "bad\r"), Edit(0, 0, 1, 0, "\xff"),
    Edit(0, 0, 1, 0, "😀\xed\xa0\x80"), Edit(0, 0, 1, 0, "\xed\xbf\xbf😀"), {}]
  Reject([invalid])
endfor
Reject([SAME, WHOLE])
Reject([TRIM, TRIM])
Reject(repeat([INSERT], 4097))
Reject([INSERT], TICK + 1)
Reject([INSERT], TICK, 0)
Reject([INSERT], TICK, BUF, ROOT .. '/.git')
setlocal readonly
Reject([WHOLE])
setlocal noreadonly
g:simpleremote_workspace = {kind: 'ssh'}
Reject([WHOLE])
unlet g:simpleremote_workspace
RejectApply([])
RejectApply([example, example])
RejectApply([example], 'rename')
RejectApply([extend(copy(example), {buf: 0, tick: -1})])
assert_equal(TICK, b:changedtick)

for [kind, label, changes, expected] in [
    ['imports', '整理导入', [WHOLE], ORDERED],
    ['format', '格式化', [INSERT, TRIM], example.after],
    ['fix', '快速修复', [Edit(1, 0, 3, 0, '')], ['use b;']]]
  var plan = Plan(changes)
  assert_equal(len(changes), g:VimrcApplyDocument(ROOT, plan, kind))
  assert_equal(kind, g:VimrcLastEditKind())
  assert_equal(label, g:VimrcLastEditName())
  assert_equal(expected, getline(1, '$'))
  assert_equal(FORMAT, [&fileformat, &bomb, &endofline, &fixendofline])
  assert_equal(RAW, readfile(FILE, 'b'))
  assert_true(&modified)
  g:VimrcCheckReplacement(ROOT, BUF)
  RejectApply(plan)
  assert_true(g:VimrcCanUndoReplacements(ROOT))
  assert_equal(len(changes), g:VimrcUndoReplacements())
  assert_equal(OLD, getline(1, '$'))
  assert_false(&modified)
  assert_equal('替换', g:VimrcLastEditName())
endfor

# Hidden buffers retain previous edits through grouped undo. An intervening
# change, even to another line, invalidates a reviewed plan.
var stale = Plan([WHOLE])
setline(1, '// unsaved')
RejectApply(stale)
execute 'edit ' .. fnameescape(EMPTY)
var hidden = Plan([TRIM])
assert_equal(1, g:VimrcApplyDocument(ROOT, hidden, 'fix'))
assert_equal(['// unsaved', 'use a;', PREFIX], getbufline(BUF, 1, '$'))
try
  g:VimrcCheckReplacement(ROOT, BUF)
  assert_report('allowed saving unrelated edits')
catch
  assert_match('快速修复', v:exception)
endtry
assert_equal(1, g:VimrcUndoReplacements())
assert_equal(['// unsaved', 'use a;', OLD[2]], getbufline(BUF, 1, '$'))
assert_true(getbufvar(BUF, '&modified'))
assert_equal(RAW, readfile(FILE, 'b'))
assert_equal([''], getline(1, '$'))
assert_equal([], g:VimrcDocumentPlan(ROOT, bufnr(), b:changedtick, [Edit(0, 0, 1, 0, '')]))
var blank = g:VimrcDocumentPlan(ROOT, bufnr(), b:changedtick, [Edit(0, 0, 1, 0, "first\n\n")])
assert_equal(1, g:VimrcApplyDocument(ROOT, blank, 'format'))
assert_equal(['first', ''], getline(1, '$'))
assert_equal(1, g:VimrcUndoReplacements())
assert_equal([''], getline(1, '$'))
assert_false(&modified)
assert_equal([], readfile(EMPTY))

# readfile(..., 'b') turns a NUL into an embedded newline. A combining
# character after it must not hide that byte from the raw digest guard.
const EXTRA = ROOT .. '/combining.rs'
writefile(['line', "\u0301word"], EXTRA)
execute 'edit ' .. fnameescape(EXTRA)
setline(1, 'dirty')
var dirty = g:VimrcDocumentPlan(ROOT, bufnr(), b:changedtick, [Edit(0, 0, 0, 5, 'fixed')])
writefile(["line\n\u0301word"], EXTRA)
dirty[0].mtime = getftime(EXTRA)
RejectApply(dirty)
assert_equal('dirty', getline(1))

delete(fnamemodify(ROOT, ':h'), 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
