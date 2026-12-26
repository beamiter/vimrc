vim9script

import '../config/buffers/preview_search.vim' as Search

set nomore noignorecase
@/ = 'original search'
const HISTORY = histnr('search')
assert_equal('idx_01', Search.Word('x.idx_01()', 6))
assert_equal('', Search.Word('x.idx_01()', 2))
assert_equal('', Search.Word('test', 0))
assert_equal('', Search.Word('test', 5))
assert_equal('', Search.Word('', 1))
assert_equal('中文', Search.Word('  中文!', 6))
assert_equal('中文', Search.Word('  中文!', 4))
assert_equal('élan', Search.Word('élan.', 1))
assert_equal(repeat('a', 80), Search.Word(repeat('a', 80), 40))
assert_equal('', Search.Word(repeat('a', 81), 1))
assert_equal('', Search.Word(repeat('a', 16384), 16384))
const TEXT = ['[a+b]', 'Item[0] item[0] ITEM[0]', '笔记', 'Item[0]']
var find = Search.Index(TEXT, 'item[0]', 2, 12)
assert_equal(4, find.total)
for [step, expected] in [[1, [2, 2, 9]], [1, [3, 2, 17]], [1, [4, 4, 1]], [1, [1, 2, 1]], [-1, [4, 4, 1]]]
  Search.Step(TEXT, find, step)
  assert_equal(expected, [find.at, find.row, find.column])
endfor
assert_equal(1, Search.Index(TEXT, '[a+b]', 1, 1).total)
assert_equal(0, Search.Index(TEXT, '.*', 1, 1).total)
assert_equal(0, Search.Index(TEXT, '', 1, 1).total)
set ignorecase
assert_equal(2, Search.Index(TEXT, 'Item[0]', 1, 1).total)
assert_equal([[0, 7], [8, 15], [16, 23]], Search.Spans(TEXT[1], find))
# A shorter first character and longer last characters can exactly
# cancel one another's change in byte length when lowercasing.
for [text, query, glyph, col] in [['KABCȺȺ', 'abc', 'ABC', 4], ["\t中文é末", 'e', 'é', 8],
    ['例子中', '中', '中', 7], ['A.*/\B', '.*/\', '.*/\', 2]]
  var index = Search.Index([text], query, 1, 1)
  Search.Step([text], index, 1)
  assert_equal([glyph, col], [index.match, index.column])
  assert_equal([[col - 1, col - 1 + strlen(glyph)]], Search.Spans(text, index))
endfor

# The largest permitted line count, with one million matches. Navigating
# the last hit and wrapping must not allocate a dictionary per occurrence.
var dense = repeat([repeat('a', 50)], 20000)
find = Search.Index(dense, 'a', 20000, 50)
Search.Step(dense, find, 1)
assert_equal([1000000, 20000, 50], [find.total, find.row, find.column])
assert_equal(20001, len(find.ends))
Search.Step(dense, find, 1)
assert_equal([1, 1], [find.row, find.column])
assert_equal(['original search', HISTORY], [@/, histnr('search')])
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
