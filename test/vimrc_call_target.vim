vim9script

set nomore hidden
const ROOT = tempname()
const ORIGIN = ROOT .. '/main.py'
const OTHER = ROOT .. '/计算 helper.py'
const PREFIX = "😀e\u0301中 "
mkdir(ROOT .. '/autoload', 'p')
writefile(['vim9script',
  'export def UriToPath(uri: string): string',
  '  g:decodes += 1',
  "  return substitute(strpart(uri, 7), '%20', ' ', 'g')",
  'enddef'], ROOT .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(ROOT .. '/autoload/simplecc.vim')
g:decodes = 0
for path in [ORIGIN, OTHER]
  writefile(['def fun():', PREFIX .. 'fun() fun()'], path)
endfor
execute 'edit ' .. fnameescape(ORIGIN)
const SOURCE = bufnr()

def Item(path: string): dict<any>
  var uri = 'file://' .. substitute(path, ' ', '%20', 'g')
  return {uri: uri, line: 0, character: 4, name: 'fun', kind: 'Function',
    detail: "item\ntext", raw: {uri: uri, name: 'fun', kind: 12, tags: [1], data: {key: [0, '中']},
      range: {start: {line: 0, character: 0}, end: {line: 1, character: 17}},
      selectionRange: {start: {line: 0, character: 4}, end: {line: 0, character: 7}}}}
enddef

def Prepare(entries: list<any>): dict<any>
  return g:JVideCallTargets('prepare', {}, {type: 'callHierarchyPrepare', items: entries}, ROOT)
enddef

const FIRST = Item(ORIGIN)
const SECOND = Item(OTHER)
const ROOTS = Prepare([FIRST, FIRST])
assert_equal(1, g:decodes)
assert_equal(1, len(ROOTS.rows))
assert_equal(0, ROOTS.skipped)
assert_false(ROOTS.limited)
const NODE = ROOTS.rows[0]
assert_equal([ORIGIN, 'main.py', 1, 4, 7], [NODE.path, NODE.label, NODE.lnum, NODE.character, NODE.end_character])
assert_equal([], NODE.sites)
assert_equal('item^@text', NODE.detail)
assert_equal(FIRST.raw, g:JVideCallRaw(NODE))
const A = {line: 1, character: 6, end_line: 1, end_character: 9}
const B = {line: 1, character: 12, end_line: 1, end_character: 15}

def Edges(kind: string, entries: list<any>): dict<any>
  return g:JVideCallTargets(kind, NODE, {type: kind .. 'Calls', calls: entries}, ROOT)
enddef

for kind in ['incoming', 'outgoing']
  g:decodes = 0
  var result = Edges(kind, [{item: SECOND, from_ranges: [A]}, {item: SECOND, from_ranges: [A, B]},
    {item: FIRST, from_ranges: [B]}])
  assert_equal(2, g:decodes)
  assert_equal(2, len(result.rows))
  assert_equal(0, result.skipped)
  var row = result.rows[0]
  assert_equal([OTHER, '计算 helper.py'], [row.path, row.label])
  assert_equal(SECOND.raw, g:JVideCallRaw(row))
  assert_equal(NODE.raw, result.rows[1].raw, 'self-recursion hidden')
  assert_equal(2, len(row.sites))
  assert_equal([6, 12], mapnew(row.sites, (_, it) => it.character))
  var owner = kind ==# 'incoming' ? row : NODE
  assert_equal({path: owner.path, label: owner.label, lnum: 2,
    character: 6, end_character: 9}, row.sites[0])
  var first = g:VimrcPeekTarget(row.sites[0])
  assert_equal([strlen(PREFIX) + 1, 3], [first.col, first.length])
  assert_equal(strlen(PREFIX .. 'fun() ') + 1, g:VimrcPeekTarget(row.sites[1]).col)
  assert_equal(5, g:VimrcPeekTarget(row).col)
endfor
assert_equal(SOURCE, bufnr())
assert_false(bufexists(OTHER))
assert_equal([], getqflist())

var invalid: list<any> = [v:null, [], {}, {uri: 1}]
for uri in ['remote://host/path', 'file://host/etc/a', 'file:////server/path',
    'file:///bad%00name', 'file:///bad#id', '/a/../b', 'a.py', "/bad\nfile"]
  var item = Item(OTHER)
  item.uri = uri
  item.raw.uri = uri
  add(invalid, item)
endfor
for fields in [{line: true}, {line: -1}, {character: 20000}, {uri: ORIGIN}, {raw: 0},
    {name: 'mismatch'}, {name: "fun\nbad"}, {kind: 0}, {detail: 0}]
  add(invalid, extend(Item(OTHER), fields))
endfor
var missing = Item(OTHER)
remove(missing, 'uri')
add(invalid, missing)
var bad = Item(OTHER)
bad.raw.selectionRange.start.line = 4
add(invalid, bad)
bad = Item(OTHER)
bad.raw.range.end.line = 100000
add(invalid, bad)
var result = Prepare(invalid)
assert_equal(len(invalid), result.skipped)
assert_equal([], result.rows)
result = Edges('incoming', [0, {item: 1}, {item: FIRST, from_ranges: {}},
  {item: SECOND, from_ranges: [A, true, {}, extend(copy(A), {end_character: 4}),
    extend(copy(A), {end_line: 100000}), extend(copy(A), {character: false})]}])
assert_equal(8, result.skipped)
assert_equal(1, len(result.rows[0].sites))

# One-shot results from an older daemon still have usable locations.
var old = Item(OTHER)
remove(old, 'raw')
result = Edges('incoming', [{item: old, from_ranges: [B]}])
assert_equal({}, result.rows[0].raw)
assert_equal(OTHER, result.rows[0].sites[0].path)
for row in [result.rows[0], extend(copy(NODE), {path: OTHER}), extend(copy(NODE), {lnum: 5})]
  try
    g:JVideCallRaw(row)
    assert_report('accepted stale hierarchy row')
  catch
    assert_match('节点', v:exception)
  endtry
endfor
for event in [{}, {type: 'outgoingCalls', calls: []}, {type: 'incomingCalls', calls: 0}]
  try
    g:JVideCallTargets('incoming', NODE, event, ROOT)
    assert_report('accepted wrong response')
  catch
    assert_match('响应', v:exception)
  endtry
endfor
result = Prepare(mapnew(range(513), (_, n) => extend(copy(old), {line: n})))
assert_true(result.limited)
assert_equal(512, len(result.rows))
var ranges = mapnew(range(2049), (_, n) => extend(copy(A), {line: n, end_line: n}))
result = Edges('outgoing', [{item: SECOND, from_ranges: ranges}])
assert_true(result.limited)
assert_equal(2048, len(result.rows[0].sites))
var huge = Item(OTHER)
huge.raw.data = repeat('x', 1024 * 1024)
result = Prepare([FIRST, huge])
assert_true(result.limited)
assert_equal(1, len(result.rows))
delete(ROOT, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
