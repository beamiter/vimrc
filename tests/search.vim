vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
new
setline(1, ['xx 1 中42 😀003', 'ab/x ab/X', 'tag=3 tag=555', 'ab/x', ''])
&l:undolevels = &l:undolevels
cursor(3, 5)
@/ = '\d\+'
setreg('"', 'keep')
var tick = b:changedtick
var seq = undotree().seq_cur
var view = winsaveview()
var history = histnr('/')
SimpleMultiSearch
assert_equal(['1', '42', '003', '3', '555'], simplemulti#SelectionTexts())
assert_equal({primary: 4, count: 5, kind: 'ranges'}, simplemulti#Summary())
assert_equal(tick, b:changedtick)
assert_equal(seq, undotree().seq_cur)
assert_equal(view.lnum, line('.'))
assert_equal(view.col + 1, col('.'))
assert_equal('keep', getreg('"'))
assert_equal(history, histnr('/'))
assert_equal('\d\+', @/)
SimpleMultiReplace XX
assert_equal(['xx XX 中XX 😀XX', 'ab/x ab/X', 'tag=XX tag=XX', 'ab/x', ''], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal('xx 1 中42 😀003', getline(1))
assert_equal('tag=3 tag=555', getline(3))

# Explicit expressions keep the old search. Do not lose ^ or word boundaries
# when scanning from the start of the second match.
set ignorecase smartcase
:2,3SimpleMultiSearch ab/x
assert_equal(['ab/x', 'ab/X'], simplemulti#SelectionTexts())
SimpleMultiSearch ab/X
assert_equal(['ab/X'], simplemulti#SelectionTexts())
SimpleMultiSearch \cab/X
assert_equal(['ab/x', 'ab/X', 'ab/x'], simplemulti#SelectionTexts())
SimpleMultiSearch \Vab/x
assert_equal(['ab/x', 'ab/X', 'ab/x'], simplemulti#SelectionTexts())
SimpleMultiSearch ^ab
assert_equal(['ab', 'ab'], simplemulti#SelectionTexts())
SimpleMultiSearch tag=\zs\d\+
assert_equal(['3', '555'], simplemulti#SelectionTexts())
SimpleMultiSearch tag\ze=
assert_equal(['tag', 'tag'], simplemulti#SelectionTexts())
SimpleMultiSearch \%#=1ab/X
assert_equal(['ab/X'], simplemulti#SelectionTexts())
SimpleMultiSearch \%#=2ab/X
assert_equal(['ab/X'], simplemulti#SelectionTexts())
set nomagic
assert_false(simplemulti#Search(1, 4, 'ab.x'), 'literal dot with nomagic')
SimpleMultiSearch ab\.x
assert_equal(['ab/x', 'ab/X', 'ab/x'], simplemulti#SelectionTexts())
SimpleMultiSearch \%#=1ab\.X
assert_equal(['ab/X'], simplemulti#SelectionTexts())
SimpleMultiSearch \mab.x
assert_equal(['ab/x', 'ab/X', 'ab/x'], simplemulti#SelectionTexts())
set magic
assert_equal('\d\+', @/)
cursor(3, 1)
feedkeys("V\<Plug>(simplemulti-search)", 'xt')
assert_equal(['3', '555'], simplemulti#SelectionTexts())
var snapshot = simplemulti#SelectionSnapshot()
for pattern in ['does not exist', '\(', '^', 'x*', '\n', 'x\|$', 'xx\|\n',
    '\%3ltag\|xx', '\%Vtag\|xx', '\%#tag\|xx', 'tag\|\_s']
  assert_false(simplemulti#Search(1, line('$'), pattern), pattern)
  assert_equal(snapshot, simplemulti#SelectionSnapshot(), pattern)
endfor
g:simplemulti_max_selections = 2
assert_false(simplemulti#Search(1, 3))
assert_equal(snapshot, simplemulti#SelectionSnapshot())
assert_true(simplemulti#Search(3, 3))
SimpleMultiClear
setlocal readonly
assert_false(simplemulti#Search(3, 3))
setlocal noreadonly
@/ = ''
assert_false(simplemulti#Search(3, 3))
g:simplemulti_max_selections = 1000

# No :substitute state changes, including the last replacement expression.
:2s/ab/repeated/
@/ = 'tag'
feedkeys("\<Plug>(simplemulti-search)", 'xt')
assert_equal(['tag', 'tag'], simplemulti#SelectionTexts())
:4&
assert_equal('repeated/x', getline(4))
SimpleMultiClear
setline(1, repeat('x', 350000))
g:simplemulti_max_selections = 10
assert_false(simplemulti#Search(1, 1, 'x'))
assert_equal({}, simplemulti#Summary())

# A long CJK prefix precedes all 1,000 matches. Revalidating each endpoint
# from byte zero costs several seconds. The gap after the preceding range
# is enough, including when a later boundary cuts through a combining mark.
g:simplemulti_max_selections = 1000
var prefix = repeat('中', 50000)
setline(1, prefix .. repeat('你我', 1000))
var started = reltime()
assert_true(simplemulti#Search(1, 1, '你'))
var elapsed = reltimefloat(reltime(started))
assert_true(elapsed < 1.0, printf('CJK selection took %.3f seconds', elapsed))
assert_equal(1000, simplemulti#Summary().count)
SimpleMultiReplace 他
assert_equal(prefix .. repeat('他我', 1000), getline(1))

# A dense ASCII line uses bounded chunks. A match can cross a boundary,
# but a larger word touching either edge must never become a new match.
var dense = 'word' .. repeat(' ', 4090) .. 'word'
dense ..= repeat(' ', 4095) .. 'xword ' .. repeat(' ', 4090) .. 'wordx '
dense ..= repeat('word ', 16000)
g:simplemulti_max_selections = 3
setline(1, dense)
cursor(1, 1)
SimpleMultiAll
assert_equal([1, 4095, 12296],
  mapnew(simplemulti#SelectionSnapshot().items, (_, item) => item.col))
SimpleMultiClear
cursor(1, strlen(dense) - 2)
SimpleMultiNext
assert_equal([1, strlen(dense) - 4],
  mapnew(simplemulti#SelectionSnapshot().items, (_, item) => item.col))
SimpleMultiClear
g:simplemulti_max_selections = 1000

# The long-line fast path for a fixed needle must still use word
# boundaries, retain the first match, and respect smaller selection caps.
var longline = 'targetId ' .. prefix .. ' ' .. repeat('targetId ', 999)
setline(1, longline)
&l:undolevels = &l:undolevels
cursor(1, 1)
SimpleMultiAll
assert_equal(1000, simplemulti#Summary().count)
SimpleMultiReplace newTarget
assert_equal('newTarget ' .. prefix .. ' ' .. repeat('newTarget ', 999), getline(1))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(longline, getline(1))
g:simplemulti_max_selections = 3
setline(1, 'targetId ' .. prefix .. ' _targetId targetId2 ' .. repeat('targetId ', 5000))
SimpleMultiAll
assert_equal(3, simplemulti#Summary().count)
SimpleMultiReplace X
assert_equal('X ' .. prefix .. ' _targetId targetId2 X X ' .. repeat('targetId ', 4998), getline(1))
g:simplemulti_max_selections = 1000
setline(1, "前中e\u0301😀尾")
var anchors = [{lnum: 1, col: 1, length: 3}, {lnum: 1, col: 4, length: 3}]
for [start, length] in [[7, 1], [8, 2], [9, 1], [10, 3], [11, 3], [12, 2]]
  assert_false(simplemulti#SelectRanges(anchors + [{lnum: 1, col: start, length: length}]))
endfor
assert_true(simplemulti#SelectRanges(anchors + [{lnum: 1, col: 7, length: 3},
  {lnum: 1, col: 10, length: 4}]))
assert_equal(['前', '中', "e\u0301", '😀'], simplemulti#SelectionTexts())

# Cross native scan blocks, a single line larger than any block, and a
# final line without a terminator. Byte offsets must still refer to Vim's
# buffer lines when the on-disk encoding uses CRLF.
SimpleMultiClear
setlocal fileformat=dos noendofline
var sparse = repeat(['内容'], 4000)
var locations = [1, 25, 490, 512, 513, 1951, 1999, 2000, 2001, 3999, 4000]
for n in locations
  sparse[n - 1] = '中 token ' .. n
endfor
sparse[1999] = repeat('宽', 50000) .. ' token 2000'
setline(1, sparse)
cursor(1, 5)
SimpleMultiAll
assert_equal(locations, simplemulti#SelectionLines())
SimpleMultiSearch token \zs\d\+
assert_equal(mapnew(locations, (_, n) => string(n)), simplemulti#SelectionTexts())
assert_true(simplemulti#Search(512, 2001, 'token \zs\d\+'))
assert_equal(['512', '513', '1951', '1999', '2000', '2001'], simplemulti#SelectionTexts())
var kept = simplemulti#SelectionSnapshot()
g:simplemulti_max_selections = len(locations) - 1
assert_false(simplemulti#Search(1, line('$'), 'token'))
assert_equal(kept, simplemulti#SelectionSnapshot())
assert_false(simplemulti#Search(1, 2000, 'token\|$'))
assert_equal(kept, simplemulti#SelectionSnapshot())
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
