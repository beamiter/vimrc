vim9script

# Use the keyword at the requested byte, never expand('<cword>') in the
# editor behind a preview. Keep the same query limit as typed searches.
export def Word(text: string, column: number): string
  if column < 1 || column > strlen(text)
    return ''
  endif
  var at = charidx(text, column - 1)
  var start = max([0, at - 80])
  var right = matchstr(strcharpart(text, at, 81, true), '^\k\+')
  if empty(right)
    return ''
  endif
  var word = matchstr(strcharpart(text, start, at - start, true), '\k\+$') .. right
  return strchars(word) <= 80 ? word : ''
enddef

# Index a bounded, immutable snapshot, never an editor buffer or the user's
# search register. One cumulative count per line keeps dense one-letter
# queries cheap even when almost every byte in a 1 MiB file matches.
export def Index(lines: list<string>, query: string, row: number, column: number,
    folded: list<string> = []): dict<any>
  var fold = query ==# tolower(query) && query !=# toupper(query)
  # The cache belongs to this immutable preview. Avoid converting the
  # entire file again on every keystroke as a search gets more specific.
  if fold && empty(folded)
    extend(folded, mapnew(lines, (_, text) => tolower(text)))
  endif
  var ends = [0]
  var total = 0
  if !empty(query)
    for text in (fold ? folded : lines)
      total += count(text, query)
      add(ends, total)
    endfor
  endif
  var find: dict<any> = {query: query, fold: fold, ends: ends, total: total, at: 0}
  if total > 0
    # Include a match containing the anchor. Refining the query always
    # starts from the same anchor, even if a prior prefix wrapped.
    var left = strpart(lines[row - 1], 0, column - 1)
    find.at = ends[row - 1] + count(fold ? tolower(left) : left, query)
  endif
  return find
enddef

# For a case fold that changes the UTF-8 byte width, translate via code
# points. The cursor and highlight must also include any composing marks.
def SourceByte(text: string, folded: string, byte: number): number
  return text ==# folded ? byte : byteidxcomp(text, charidx(folded, byte, true))
enddef

def Span(text: string, folded: string, start: number, stop: number): list<number>
  var first = byteidx(text, charidx(text, SourceByte(text, folded, start)))
  var last = byteidx(text, charidx(text, SourceByte(text, folded, stop - 1)) + 1)
  return [first, last]
enddef

# Return byte spans in a short source excerpt. Match before expanding
# tabs and control bytes, so their display cannot create false matches.
export def Spans(text: string, find: dict<any>): list<list<number>>
  if !find.total
    return []
  endif
  var folded = find.fold ? tolower(text) : text
  var start = stridx(folded, find.query)
  var spans: list<list<number>> = []
  while start >= 0
    var stop = start + strlen(find.query)
    add(spans, Span(text, folded, start, stop))
    start = stridx(folded, find.query, stop)
  endwhile
  return spans
enddef

export def Step(lines: list<string>, find: dict<any>, delta: number)
  if !find.total
    return
  endif
  var at = (find.at - 1 + delta + find.total) % find.total + 1
  var lo = 1
  var hi = len(lines)
  while lo < hi
    var mid = (lo + hi) / 2
    if find.ends[mid] < at
      lo = mid + 1
    else
      hi = mid
    endif
  endwhile
  var text = lines[lo - 1]
  var folded = find.fold ? tolower(text) : text
  var start = 0
  var stop = 0
  for _ in range(at - find.ends[lo - 1])
    start = stridx(folded, find.query, stop)
    stop = start + strlen(find.query)
  endfor
  var [first, last] = Span(text, folded, start, stop)
  find.row = lo
  find.column = first + 1
  find.match = strpart(text, first, last - first)
  find.at = at
enddef
