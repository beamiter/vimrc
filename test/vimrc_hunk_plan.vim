vim9script

set nomore ignorecase diffopt+=iwhite
const OLD = ['first', 'old', 'a', 'gone', 'b', 'c', 'tail']
const NEW = ['first', 'new', 'a', 'b', 'insert 1', 'insert 2', 'c', 'tail']
const BLOCKS = [
  {old: 1, removed: 1, new: 1, added: 1},
  {old: 3, removed: 1, new: 3, added: 0},
  {old: 5, removed: 0, new: 4, added: 2},
]
assert_equal(BLOCKS, g:VimrcHunks(OLD, NEW))
assert_equal(['first', 'new', 'a', 'gone', 'b', 'insert 1', 'insert 2', 'c', 'tail'],
  g:VimrcHunkText(OLD, NEW, BLOCKS, [true, false, true]))
assert_equal(['first', 'old', 'a', 'b', 'c', 'tail'],
  g:VimrcHunkText(OLD, NEW, BLOCKS, [false, true, false]))

# End positions are gaps. A zero-width edit at zero must never select the
# entire list because a negative end index in Vim is relative to the end.
assert_equal([{old: 0, removed: 0, new: 0, added: 1}, {old: 1, removed: 0, new: 2, added: 1}],
  g:VimrcHunks(['m'], ['before', 'm', 'after']))
assert_equal([{old: 0, removed: 1, new: 0, added: 0}, {old: 2, removed: 1, new: 1, added: 0}],
  g:VimrcHunks(['before', 'm', 'after'], ['m']))
assert_equal([], g:VimrcHunks([''], ['']))
assert_equal([''], g:VimrcHunkText(['x'], [''], g:VimrcHunks(['x'], ['']), [true]))
assert_equal(['x', ''], g:VimrcHunkText([''], ['x', ''], g:VimrcHunks([''], ['x', '']), [true]))
assert_equal([''], g:VimrcHunkText(['a'], [], g:VimrcHunks(['a'], []), [true]))
assert_equal([{old: 0, removed: 1, new: 0, added: 1}, {old: 4, removed: 1, new: 4, added: 1}],
  g:VimrcHunks(repeat([''], 5), ['here', '', '', '', 'there']))
assert_equal([{old: 0, removed: 3, new: 0, added: 3}],
  g:VimrcHunks(['A', 'x ', 'é'], ['a', 'x', "e\u0301"]))

# An independent small dynamic-programming oracle verifies the true minimum
# deletion/insertion cost, including many duplicate lines and crossed matches.
def Distance(a: list<string>, b: list<string>): number
  var prev = range(len(b) + 1)
  for i in range(len(a))
    var row = [i + 1]
    for j in range(len(b))
      add(row, a[i] ==# b[j] ? prev[j] : min([prev[j + 1], row[-1]]) + 1)
    endfor
    prev = row
  endfor
  return prev[-1]
enddef

const WORDS = ['x', 'X', 'x', 'x', '', ' ', '', '😀', '汉字', "\u0301", '[]', 'a|b']
var seed = srand(391)
def Sample(): list<string>
  return mapnew(range(1 + rand(seed) % 18), (_, _) => WORDS[rand(seed) % len(WORDS)])
enddef

def Check(a: list<string>, b: list<string>)
  var blocks = g:VimrcHunks(a, b)
  var cost = 0
  var selected: list<bool> = []
  var old = 0
  var new = 0
  var mixed: list<string> = []
  for [i, h] in items(blocks)
    # Reconstruct the expected selection one line at a time, independently
    # of the composition routine's slices.
    assert_true(h.old >= old && h.new >= new && (i == 0 || h.old > old))
    assert_true(h.removed >= 0 && h.added >= 0 && h.removed + h.added > 0)
    assert_equal(h.old - old, h.new - new)
    for k in range(h.old - old)
      assert_equal(a[old + k], b[new + k])
      add(mixed, a[old + k])
    endfor
    var use = rand(seed) % 2 == 0
    add(selected, use)
    for k in range(use ? h.added : h.removed)
      add(mixed, use ? b[h.new + k] : a[h.old + k])
    endfor
    old = h.old + h.removed
    new = h.new + h.added
    cost += h.removed + h.added
  endfor
  assert_equal(a[old :], b[new :])
  extend(mixed, a[old :])
  assert_equal(Distance(a, b), cost)
  assert_equal(a, g:VimrcHunkText(a, b, blocks, repeat([false], len(blocks))))
  assert_equal(b, g:VimrcHunkText(a, b, blocks, repeat([true], len(blocks))))
  assert_equal(empty(mixed) ? [''] : mixed, g:VimrcHunkText(a, b, blocks, selected))
enddef

for _ in range(500)
  Check(Sample(), Sample())
endfor

def Reject(Operation: func, reason: string)
  try
    Operation()
    assert_report('should have rejected ' .. reason)
  catch
    assert_match(reason, v:exception, v:throwpoint)
  endtry
enddef

Reject(() => g:VimrcHunkText(OLD, NEW, BLOCKS, [true]), '选择')
Reject(() => g:VimrcHunkText(OLD, NEW, reverse(copy(BLOCKS)), [true, true, false]), '范围')
Reject(() => g:VimrcHunkText(OLD, NEW, [], []), '不匹配')
Reject(() => g:VimrcHunks(repeat(['a', 'b'], 2001), repeat(['a', 'c'], 2001)), '2000')
assert_equal(2000, len(g:VimrcHunks(repeat(['a', 'b'], 2000), repeat(['a', 'c'], 2000))))
Reject(() => g:VimrcHunks(repeat(['x', 'y', 'z'], 10000), repeat(['z', 'y', 'x'], 10000)), '复杂')

# Sparse edits, completely disjoint files and dense ambiguous reorderings
# must all fit in bounded work, without allocating a line-count squared table.
def Large()
  var a = mapnew(range(95000), (_, i) => 'line ' .. i)
  var b = copy(a)
  b[0] = 'first'
  insert(b, 'extra', 38000)
  b[-1] = 'last'
  var blocks = g:VimrcHunks(a, b)
  assert_equal(3, len(blocks))
  assert_equal({old: 38000, removed: 0, new: 38000, added: 1}, blocks[1])
  assert_equal(b, g:VimrcHunkText(a, b, blocks, [true, true, true]))
  assert_equal([{old: 0, removed: len(a), new: 0, added: 80000}],
    g:VimrcHunks(a, repeat(['other'], 80000)))
  Reject(() => g:VimrcHunks(a, reverse(copy(a))), '复杂')

  var many = ['first'] + repeat(['x'], 2400) + ['middle', 'x', 'last']
  var few = ['second', 'middle', 'x', 'tail']
  assert_equal([{old: 0, removed: 2401, new: 0, added: 1}, {old: 2403, removed: 1, new: 3, added: 1}],
    g:VimrcHunks(many, few))
  assert_equal([{old: 0, removed: 1, new: 0, added: 2401}, {old: 3, removed: 1, new: 2403, added: 1}],
    g:VimrcHunks(few, many))

  # Each side is legal on its own. Taking just the inserted half can
  # overflow the result's line count or byte budget.
  for lines in [repeat(['a'], 51000), repeat([repeat('a', 8192)], 340)]
    var left = lines + ['anchor']
    var right = ['anchor'] + repeat(['b' .. lines[0]], len(lines))
    var changes = g:VimrcHunks(left, right)
    assert_equal(2, len(changes))
    Reject(() => g:VimrcHunkText(left, right, changes, [false, true]), '过大')
  endfor
enddef
Large()

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
