vim9script

# A zero-context line diff over the exact snapshots, independent of the
# user's 'diffopt'. Coordinates are zero-based, including insertion points.
const MAX_HUNKS = 2000
const MAX_LINES = 100000
const MAX_BYTES = 5 * 1024 * 1024
const MAX_DISTANCE = 256
const TOO_COMPLEX = '差异过于复杂，无法安全拆分，请使用完整预览'

# If all left-only and right-only lines at differing positions are disjoint,
# keeping every aligned match reaches the multiset upper bound on the LCS.
# This also keeps local replacements on their original lines in runs of
# identical text, e.g. two changed lines surrounded by blank lines.
def Aligned(a: list<string>, b: list<string>, first: number, last: number): list<dict<number>>
  var side: dict<number> = {}
  var blocks: list<dict<number>> = []
  var start = first
  for i in range(first, last - 1)
    if a[i] ==# b[i]
      # Trimming guarantees a final nonempty gap. Defer the count check
      # until then in case we still have to fall back to a general search.
      if start < i && len(blocks) < MAX_HUNKS
        Gap(blocks, start, start, i, i)
      endif
      start = i + 1
      continue
    endif
    if get(side, a[i], 0) == 2 || get(side, b[i], 0) == 1
      return []
    endif
    side[a[i]] = 1
    side[b[i]] = 2
  endfor
  Gap(blocks, start, start, last, last)
  return blocks
enddef

# Lines absent from the other side cannot belong to any common subsequence.
# Remove them from the search, retaining their original positions. Even a
# file-wide reformat can leave just a handful of edits in this projection.
def Project(a: list<string>, b: list<string>, first: number, lastA: number, lastB: number): dict<list<number>>
  var ids: dict<number> = {}
  var left: list<number> = []
  var right: list<number> = []
  var old: list<number> = []
  var new: list<number> = []
  for i in range(first, lastA - 1)
    ids[a[i]] = 0
  endfor
  for i in range(first, lastB - 1)
    var id = get(ids, b[i], -1)
    if id >= 0
      if id == 0
        id = i + 1
        ids[b[i]] = id
      endif
      add(right, id)
      add(new, i)
    endif
  endfor
  for i in range(first, lastA - 1)
    var id = ids[a[i]]
    if id > 0
      add(left, id)
      add(old, i)
    endif
  endfor
  return {left: left, right: right, old: old, new: new}
enddef

# Large insertions/deletions can contain lines repeated elsewhere, keeping
# them in the projection. If the shorter side is a subsequence, greedily
# retaining all of it is optimal and avoids a large edit-distance trace.
def Subsequence(p: dict<list<number>>)
  var trimLeft = len(p.left) > len(p.right)
  var longer = trimLeft ? p.left : p.right
  var shorter = trimLeft ? p.right : p.left
  var positions = trimLeft ? p.old : p.new
  var kept: list<number> = []
  for i in range(len(longer))
    if longer[i] == shorter[len(kept)]
      add(kept, positions[i])
      if len(kept) == len(shorter)
        p[trimLeft ? 'old' : 'new'] = kept
        return
      endif
    endif
  endfor
  throw TOO_COMPLEX
enddef

# Bounded Myers shortest edit search. Row d stores the furthest x reached
# on diagonals -d, -d+2, ..., d. The cap bounds the trace to 33k positions.
# A separate budget bounds rescans of long runs of repeated lines.
def Trace(a: list<number>, b: list<number>): list<list<number>>
  var rows: list<list<number>> = []
  var prev: list<number> = []
  var budget = 300000
  for d in range(MAX_DISTANCE + 1)
    var row: list<number> = []
    for i in range(d + 1)
      var x = d == 0 ? 0 : (i == 0 || (i < d && prev[i - 1] < prev[i])) ? prev[i] : prev[i - 1] + 1
      var y = x + d - 2 * i
      while x < len(a) && y < len(b) && a[x] == b[y]
        x += 1
        y += 1
        budget -= 1
        if budget < 0
          throw TOO_COMPLEX
        endif
      endwhile
      if x == len(a) && y == len(b)
        return rows
      endif
      add(row, x)
    endfor
    add(rows, row)
    prev = row
  endfor
  throw TOO_COMPLEX
enddef

def Gap(blocks: list<dict<number>>, a: number, b: number, lastA: number, lastB: number)
  if a < lastA || b < lastB
    if len(blocks) >= MAX_HUNKS
      throw '差异超过 2000 块，请使用完整预览'
    endif
    add(blocks, {old: a, removed: lastA - a, new: b, added: lastB - b})
  endif
enddef

def g:VimrcHunks(before: list<string>, after: list<string>): list<dict<number>>
  var first = 0
  var lastA = len(before)
  var lastB = len(after)
  if lastA >= MAX_LINES || lastB >= MAX_LINES
    throw '文件行数过多，无法拆分差异'
  endif
  while first < lastA && first < lastB && before[first] ==# after[first]
    first += 1
  endwhile
  while first < lastA && first < lastB && before[lastA - 1] ==# after[lastB - 1]
    lastA -= 1
    lastB -= 1
  endwhile
  var blocks: list<dict<number>> = []
  if first < lastA && first < lastB
    if lastA == lastB
      blocks = Aligned(before, after, first, lastA)
      if !empty(blocks)
        return blocks
      endif
    endif
    var p = Project(before, after, first, lastA, lastB)
    var rows: list<list<number>> = []
    if abs(len(p.left) - len(p.right)) > MAX_DISTANCE
      Subsequence(p)
    elseif p.left !=# p.right
      rows = Trace(p.left, p.right)
    endif
    var x = len(p.old)
    var y = len(p.new)
    # Backtrack each diagonal run. Every gap between consecutive matched
    # pairs in the original coordinates is one independently selectable edit.
    for d in range(len(rows), 0, -1)
      var px = 0
      var py = 0
      if d > 0
        var prev = rows[d - 1]
        var i = (x - y + d) / 2
        var down = i == 0 || (i < d && prev[i - 1] < prev[i])
        px = down ? prev[i] : prev[i - 1]
        py = px - (x - y) + (down ? -1 : 1)
      endif
      while x > px && y > py
        x -= 1
        y -= 1
        var a = p.old[x]
        var b = p.new[y]
        if a + 1 != lastA || b + 1 != lastB
          Gap(blocks, a + 1, b + 1, lastA, lastB)
        endif
        lastA = a
        lastB = b
      endwhile
      x = px
      y = py
    endfor
  endif
  Gap(blocks, first, first, lastA, lastB)
  return reverse(blocks)
enddef

def g:VimrcHunkText(before: list<string>, after: list<string>, hunks: list<dict<number>>,
    selected: list<bool>): list<string>
  if len(hunks) != len(selected) || len(hunks) > MAX_HUNKS
    throw '差异块选择已变化，请重新预览'
  endif
  var result: list<string> = []
  var a = 0
  var b = 0
  for [i, h] in items(hunks)
    var gap = h.old - a
    if gap < 0 || h.new - b != gap || h.removed < 0 || h.added < 0
        || (h.removed == 0 && h.added == 0)
        || h.old > len(before) - h.removed || h.new > len(after) - h.added
      throw '差异块范围无效，请重新预览'
    endif
    if gap > 0
      var unchanged = before[a : h.old - 1]
      if unchanged !=# after[b : h.new - 1]
        throw '原文与差异块不匹配，请重新预览'
      endif
      extend(result, unchanged)
    endif
    a = h.old + h.removed
    b = h.new + h.added
    if selected[i]
      if h.added > 0
        extend(result, after[h.new : b - 1])
      endif
    elseif h.removed > 0
      extend(result, before[h.old : a - 1])
    endif
  endfor
  var tail = before[a :]
  if tail !=# after[b :]
    throw '原文与差异块不匹配，请重新预览'
  endif
  extend(result, tail)
  if len(result) >= MAX_LINES || strlen(join(result, "\n")) + 1 >= MAX_BYTES
    throw '选中后的内容过大，请减少选中项'
  endif
  return empty(result) ? [''] : result
enddef
