vim9script

import './fixtures/format-provider.vim' as format

set nomore
const TMP = tempname()
const FILE = TMP .. '/one two.py'
const ORIGINAL = ['alpha = 3', '', "e\u0301中😀"]
const EDIT = {line: 0, character: 0, end_line: 0, end_character: 1, new_text: 'A'}
mkdir(TMP .. '/autoload/simplecc', 'p')
writefile(ORIGINAL, FILE)
execute 'edit ' .. fnameescape(FILE)
setlocal filetype=python tabstop=3 noexpandtab
format.Create(TMP)

def Request(kind: string, first: number = 1, last: number = 3)
  g:VimrcFormatRequest(kind, first, last, (result) => add(g:received, result))
enddef

def Reply(event: any, i: number = -1)
  call(remove(g:requests, i).cb, [event])
enddef

def Error(message: string = '.')
  assert_match(message, get(remove(g:received, 0), 'error', ''))
  assert_equal([], g:received)
enddef

assert_false(g:VimrcCanFormatPreview('range'))
Request('format')
Error('SimpleCC')
assert_false(exists('*simplecc#WorkbenchSupports'))
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc/core.vim')
assert_false(g:VimrcCanFormatPreview('format'))
g:ready = true
for kind in ['imports', 'format', 'range']
  assert_true(g:VimrcCanFormatPreview(kind))
endfor
assert_false(g:VimrcCanFormatPreview('executeAction'))
setlocal readonly
assert_false(g:VimrcCanFormatPreview('range'))
setlocal noreadonly nomodifiable
assert_false(g:VimrcCanFormatPreview('format'))
setlocal modifiable
b:vimrc_large_file = 1
assert_false(g:VimrcCanFormatPreview('imports'))
b:vimrc_large_file = 0
g:simpleremote_workspace = {kind: 'ssh'}
assert_false(g:VimrcCanFormatPreview('range'))
unlet g:simpleremote_workspace
assert_equal(0, g:polls)
Request('format')
Error('SimpleCC')
assert_equal(1, g:polls)
g:running = true
for pair in [[0, 3], [3, 2], [1, 4]]
  Request('range', pair[0], pair[1])
  Error('范围')
endfor
Request('executeAction')
Error()
assert_equal([], g:requests)
assert_equal([], g:sync)

Request('format')
Request('imports')
Request('range', 2, 3)
assert_equal(['formatting', 'organizeImports', 'range'], mapnew(g:requests, (_, item) => item.kind))
var req = g:requests[-1].req
assert_true(req.id > 0x200000000)
assert_equal('textDocument/rangeFormatting', req.type)
assert_equal('file://' .. TMP .. '/one%20two.py', req.uri)
assert_equal('python', req.languageId)
assert_equal([1, 0, 2, 5], [req.line, req.character, req.end_line, req.end_character])
assert_equal([3, false], [req.tab_size, req.insert_spaces])
assert_equal([], g:sync)
var Late = g:requests[-1].cb
Reply({type: 'formatting', edits: [EDIT]})
Reply({type: 'formatting', edits: []}, 0)
Reply({type: 'organizeImports', edits: [EDIT]})
Late({type: 'formatting', edits: []})
assert_equal([{edits: [EDIT]}, {edits: []}, {edits: [EDIT]}], g:received)
g:received = []
assert_equal(ORIGINAL, getline(1, '$'))
assert_false(&modified)

for event in [v:null, {}, {type: 'formatting'}, {type: 'formatting', edits: {}},
    {type: 'rename', edits: [EDIT]}, {type: 'organizeImports', edits: [EDIT]},
    {type: 'formatting', edits: [EDIT, {}]}, {type: 'formatting', edits: [v:null]},
    {type: 'formatting', edits: [extend(copy(EDIT), {new_text: v:null})]},
    {type: 'formatting', edits: [extend(copy(EDIT), {line: -2})]},
    {type: 'formatting', edits: [extend(copy(EDIT), {uri: 'file:///other'})]},
    {type: 'formatting', edits: [EDIT], command: 'untouched'},
    {type: 'formatting', edits: [EDIT], _failed: true}, {type: 'error', message: 9}]
  Request('format')
  Reply(event)
  Error()
endfor
Request('imports')
Reply({type: 'error', message: "unsupported\nimports"})
Error('unsupported.*imports')
Request('format')
Reply({type: 'error', message: '-32601 Unhandled method'})
Error('不支持')
Request('range')
Reply({type: 'error', message: '-32801'})
Error('同步')

# A synchronous failure must not leak callbacks or report twice.
g:fail = true
for i in range(10)
  Request('range')
  Error('stopped')
  Request('format')
  Error('unavailable')
endfor
g:fail = false
Request('imports')
setline(1, '# local edits')
Reply({type: 'organizeImports', edits: [EDIT]})
Error('源文件')
Request('range', 2, 2)
assert_equal(['open', 'changed', 'flush'], g:sync)
assert_equal(0, g:requests[-1].req.end_character)
setlocal expandtab
Reply({type: 'formatting', edits: [EDIT]})
Error('缩进')
assert_true(&modified)

# Re-sourcing must not recycle a request or deliver to a retired UI.
for i in range(8)
  Request(i % 2 == 0 ? 'range' : 'imports')
endfor
Request('format')
Error('过多')
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
Request('format')
Error('过多')
for i in range(8)
  Reply({type: 'formatting', edits: [EDIT]})
endfor
assert_equal([], g:received)
Request('range')
assert_true(g:requests[-1].req.id > req.id)
Reply({type: 'formatting', edits: []})
assert_equal([{edits: []}], g:received)
assert_equal([], g:requests)
assert_equal('# local edits', getline(1))
assert_equal(ORIGINAL, readfile(FILE))

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
