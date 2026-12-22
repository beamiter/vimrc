vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
assert_equal(['snake', 'sort', 'swapcase'], sort(getcompletion('SimpleMultiTransform s', 'cmdline')))
assert_equal(['camel', 'constant'], sort(getcompletion('SimpleMultiTransform c', 'cmdline')))
assert_equal(['kebab'], simplemulti#CompleteTransform('ke', '', 0))
assert_equal(['pascal'], simplemulti#CompleteTransform('p', '', 0))
assert_equal(['reverse'], getcompletion('SimpleMultiTransform rev', 'cmdline'))
assert_equal(['sort'], simplemulti#CompleteTransform('sort', '', 0))

setreg('"', 'keep')
@/ = 'original'
var lines = ['αaB 中 ǆlj', 'Äbc', "e\u0301Z 😀"]
setline(1, lines)
&l:undolevels = &l:undolevels
for [choice, wanted] in [
    ['upper', ['ΑAB 中 ǄLJ', 'ÄBC', "E\u0301Z 😀"]],
    ['lower', ['αab 中 ǆlj', 'äbc', "e\u0301z 😀"]],
    ['swapcase', ['ΑAb 中 ǄLJ', 'äBC', "E\u0301z 😀"]]]
  SimpleMultiSearch \S\+
  execute 'SimpleMultiTransform ' .. choice
  assert_equal(wanted, getline(1, '$'), choice)
  assert_equal({}, simplemulti#Summary())
  assert_equal('keep', getreg('"'))
  assert_equal('original', @/)
  silent undo
  doautocmd <nomodeline> TextChanged
  assert_equal(lines, getline(1, '$'))
endfor

# Slots retain their separators and indentation. Sorting is case-sensitive
# even under 'ignorecase'. Reversing moves whole values across line breaks.
var slots = ['猫, z; ABC', '    a, z']
setline(1, slots)
&l:undolevels = &l:undolevels
for [choice, wanted] in [
    ['sort', ['ABC, a; z', '    z, 猫']],
    ['reverse', ['z, a; ABC', '    z, 猫']]]
  cursor(2, 5)
  :1,2SimpleMultiSearch \m[^ ,;]\+
  execute 'SimpleMultiTransform ' .. choice
  assert_equal(wanted, getline(1, 2), choice)
  assert_equal({}, simplemulti#Summary())
  assert_equal('keep', getreg('"'))
  assert_equal('original', @/)
  if choice ==# 'sort'
    :1,2SimpleMultiSearch \m[^ ,;]\+
    var sorted = simplemulti#SelectionSnapshot()
    var before = b:changedtick
    assert_false(simplemulti#Transform('sort'))
    assert_equal(before, b:changedtick)
    assert_equal(sorted, simplemulti#SelectionSnapshot())
    SimpleMultiClear
  endif
  silent undo
  doautocmd <nomodeline> TextChanged
  assert_equal(slots, getline(1, 2))
endfor

# Byte width can change while several ranges on the same line are replaced.
setline(1, 'ſſ ſ abc ſ')
:1SimpleMultiSearch \Cſ
SimpleMultiTransform upper
assert_equal('SS S abc S', getline(1))

:1SimpleMultiSearch \Cabc
var unchanged = simplemulti#SelectionSnapshot()
var tick = b:changedtick
assert_false(simplemulti#Transform('lower'))
assert_false(simplemulti#Transform('bogus'))
setlocal readonly
assert_false(simplemulti#Transform('upper'))
setlocal noreadonly
assert_equal(tick, b:changedtick)
assert_equal(unchanged, simplemulti#SelectionSnapshot())
SimpleMultiClear
cursor(1, 1)
SimpleMultiBelow
assert_false(simplemulti#Transform('upper'))
assert_equal(tick, b:changedtick)
setline(1, 'changed')
assert_false(simplemulti#Transform('upper'))
assert_equal('changed', getline(1))

# Adjacent fields may grow or shrink. Preserve unselected punctuation, edge
# separators and word boundaries in acronyms, mixed scripts and numbers.
enew!
var names = ['__getHTTPServer2ID__,  foo--BAR_api;', "读取XMLParser2状态, api\tURL "]
setline(1, names)
&l:undolevels = &l:undolevels
for [choice, wanted] in [
    ['snake', ['__get_http_server2_id__,  foo_bar_api;', '读取_xml_parser2_状态, api_url ']],
    ['camel', ['__getHttpServer2Id__,  fooBarApi;', '读取XmlParser2状态, apiUrl ']],
    ['pascal', ['__GetHttpServer2Id__,  FooBarApi;', '读取XmlParser2状态, ApiUrl ']],
    ['kebab', ['__get-http-server2-id__,  foo-bar-api;', '读取-xml-parser2-状态, api-url ']],
    ['constant', ['__GET_HTTP_SERVER2_ID__,  FOO_BAR_API;', '读取_XML_PARSER2_状态, API_URL ']]]
  cursor(2, 1)
  SimpleMultiSearch \m[^,;]\+
  assert_true(simplemulti#CanUndoSelection())
  execute 'SimpleMultiTransform ' .. choice
  assert_equal(wanted, getline(1, '$'), choice)
  assert_equal({}, simplemulti#Summary())
  assert_false(simplemulti#CanUndoSelection())
  assert_equal('keep', getreg('"'))
  assert_equal('original', @/)
  silent undo
  doautocmd <nomodeline> TextChanged
  assert_equal(names, getline(1, '$'))
endfor

enew!
setline(1, "e\u0301MailID StraßeAPI getURL geturl getURL HTTP2Server")
SimpleMultiSearch \S\+
SimpleMultiTransform snake
assert_equal("e\u0301_mail_id straße_api get_url geturl get_url http2_server", getline(1))

# A no-op or an unsafe phrase keeps the whole reviewed set, including its
# selection history. Treat punctuation as syntax even if added to 'iskeyword'.
SimpleMultiSearch \S\+
unchanged = simplemulti#SelectionSnapshot()
tick = b:changedtick
assert_false(simplemulti#Transform('snake'))
assert_equal(tick, b:changedtick)
assert_equal(unchanged, simplemulti#SelectionSnapshot())
assert_true(simplemulti#CanUndoSelection())
setlocal iskeyword+=.
for bad in ['obj.id', 'path/to/file', 'who?', '中文。名称', '😀', '___']
  setline(1, 'changeMe ' .. bad)
  SimpleMultiSearch \S\+
  unchanged = simplemulti#SelectionSnapshot()
  tick = b:changedtick
  assert_false(simplemulti#Transform('snake'), bad)
  assert_equal(tick, b:changedtick)
  assert_equal(unchanged, simplemulti#SelectionSnapshot())
  assert_true(simplemulti#CanUndoSelection())
  assert_equal('changeMe ' .. bad, getline(1))
endfor

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
