vim9script

var s_applying = false
var s_paste_id = 0

# One cached Occurrences() answer, keyed on the buffer, the word, the text and
# 'iskeyword'.  The last one matters even when the word under the cursor does
# not change: adding `-` can turn `font` in `font-size` from an occurrence into
# a word fragment without moving b:changedtick.
# SelectNext() used to rescan the whole buffer on every press -- 11.7 ms per
# <C-n> on a 20000-line buffer holding three occurrences of the word, paid in
# full again on the press that finds nothing left to select.  Now the first
# press pays it and the rest cost 0.05 ms.  The answer only moves
# when one of those three key parts moves, and painting the selections does not
# move any of them: prop_add() and prop_remove() leave b:changedtick alone
# (measured), so the entry survives the Refresh() that every press triggers.
# One entry is enough because a multi-cursor session works on one word at a
# time, and keying on bufnr() means switching buffers cannot serve a stale list.
var s_cache: dict<any> = {}

# Selection changes have no text undo entries. Keep a bounded stack per
# buffer, and never carry byte positions across a change of the text.
var s_history: dict<list<dict<any>>> = {}
const HISTORY_LIMIT = 32

# `keys` is the Key() set of `items`, carried alongside so that AddItem() can
# reject a duplicate with a hash lookup.  It used to rebuild the whole key list
# with index(mapnew(...)) on every add, which made a run of selections
# quadratic: 400 <C-Down> presses cost 163 ms, and cost 70 ms once the set
# replaced the rebuild.  `painted` is the [first, last] line range the previous
# Refresh() actually put properties on, so the next one can sweep that range
# instead of the whole buffer, and `painted_tick` is the b:changedtick that
# range was recorded at -- the narrowing is only sound while the text has not
# moved underneath it.  It starts at -1, which no b:changedtick can equal, so
# the first Refresh() of every state sweeps the whole buffer once.
def EmptyState(): dict<any>
  return {items: [], keys: {}, painted: [0, 0], painted_tick: -1,
    kind: 'word', word: '', primary: -1, changedtick: b:changedtick}
enddef

def State(): dict<any>
  # A b:simplemulti_state left behind by an older copy of this file -- the
  # buffer-local survives re-sourcing the plugin mid-session -- has no `keys`,
  # no `painted` and no `painted_tick`, and every access to them would throw
  # E716.  Treat a dict of the wrong shape the same as no dict at all.
  if !exists('b:simplemulti_state') || type(b:simplemulti_state) != v:t_dict
      || type(get(b:simplemulti_state, 'items', 0)) != v:t_list
      || type(get(b:simplemulti_state, 'keys', 0)) != v:t_dict
      || type(get(b:simplemulti_state, 'painted', 0)) != v:t_list
      || len(get(b:simplemulti_state, 'painted', [])) != 2
      || type(b:simplemulti_state.painted[0]) != v:t_number
      || type(b:simplemulti_state.painted[1]) != v:t_number
      || type(get(b:simplemulti_state, 'painted_tick', '')) != v:t_number
      || type(get(b:simplemulti_state, 'changedtick', '')) != v:t_number
      || type(get(b:simplemulti_state, 'primary', '')) != v:t_number
      || type(get(b:simplemulti_state, 'kind', 0)) != v:t_string
      || type(get(b:simplemulti_state, 'word', 0)) != v:t_string
    b:simplemulti_state = EmptyState()
  endif
  return b:simplemulti_state
enddef

# TextChanged normally clears a live selection through Invalidate(), but public
# functions can be called from another autocmd or Vim9 function before that
# event is delivered.  Never apply byte ranges recorded against older text.
def ActionState(): dict<any>
  var state = State()
  if !s_applying && !empty(state.items) && state.changedtick != b:changedtick
    Clear()
    return State()
  endif
  return state
enddef

export def SetupHighlights()
  highlight default SimpleMultiSelection cterm=reverse gui=reverse
  highlight default SimpleMultiPrimary cterm=bold,reverse gui=bold,reverse
enddef

export def Setup()
  SetupHighlights()
  # A native frame chooses the highest-priority text property at each
  # glyph. Selections must win over syntax and semantic tokens.
  if empty(prop_type_get('SimpleMultiSelection'))
    prop_type_add('SimpleMultiSelection', {highlight: 'SimpleMultiSelection', combine: true, priority: 120, override: true})
  endif
  if empty(prop_type_get('SimpleMultiPrimary'))
    prop_type_add('SimpleMultiPrimary', {highlight: 'SimpleMultiPrimary', combine: true, priority: 120, override: true})
  endif
enddef

def Key(item: dict<any>): string
  return $'{item.lnum}:{item.col}'
enddef

# Cheap read-only views for statuslines and minimaps. Do not initialize a
# session on a redraw, copy the range list for a count, or expose stale bytes.
def LiveState(buf: number): dict<any>
  var state: any = getbufvar(buf, 'simplemulti_state', {})
  if type(state) != v:t_dict || type(get(state, 'items', 0)) != v:t_list
      || type(get(state, 'kind', 0)) != v:t_string
      || type(get(state, 'primary', '')) != v:t_number
      || state.primary < 0 || state.primary >= len(state.items)
      || empty(state.items) || get(state, 'changedtick', -1) != getbufvar(buf, 'changedtick', -2)
    return {}
  endif
  return state
enddef

export def Summary(buf: number = 0): dict<any>
  var state = LiveState(buf == 0 ? bufnr() : buf)
  return empty(state) ? {} : {count: len(state.items), primary: state.primary + 1,
    kind: state.kind}
enddef

export def SelectionLines(buf: number = 0): list<number>
  var state = LiveState(buf == 0 ? bufnr() : buf)
  return empty(state) ? [] : uniq(sort(mapnew(state.items, (_, item) => item.lnum), 'n'))
enddef

# Synchronous row-only operations (move/copy) can keep every byte span
# and insertion cursor, provided the destination lines are unchanged.
# Check the complete mapping before repainting any part of the session.
export def EditLines(ShiftRows: func(list<number>): list<number>): bool
  var origin = bufnr()
  var window = win_getid()
  var state = LiveState(origin)
  if empty(state) || !&l:modifiable || &l:readonly || len(state.items) > MaximumSelections()
    return false
  endif
  var revision = get(b:, 'simplemulti_revision', 0)
  var rows = SelectionLines()
  var before = mapnew(rows, (_, row) => getline(row))
  try
    var moved = ShiftRows(copy(rows))
    if bufnr() != origin || win_getid() != window || b:changedtick == state.changedtick
        || revision != get(b:, 'simplemulti_revision', 0) || len(moved) != len(rows)
      return false
    endif
    var positions: dict<number> = {}
    var last = 0
    for i in range(len(rows))
      if moved[i] <= last || moved[i] > line('$') || getline(moved[i]) !=# before[i]
        return false
      endif
      positions[rows[i]] = moved[i]
      last = moved[i]
    endfor
    var items = mapnew(state.items, (_, item) => extendnew(item, {lnum: positions[item.lnum]}))
    var updated = EmptyState()
    updated.kind = state.kind ==# 'vertical' ? 'vertical' : 'ranges'
    if updated.kind ==# 'ranges'
      # Freeze the new selection so :SimpleMultiAll won't add originals
      # back after duplicating only a subset of the matches.
      updated.ranges = FileOrder(items)
    endif
    ForgetHistory(origin)
    b:simplemulti_state = updated
    var primary = items[state.primary]
    cursor(primary.lnum, primary.col)
    ReplaceSelections(updated, items, state.primary)
  finally
    if bufnr() == origin && b:changedtick != state.changedtick && State() is state
      Invalidate()
    endif
  endtry
  return true
enddef

# Position-based navigation needs the actual spans, but must never edit our
# live objects. A selection can change without b:changedtick moving at all.
export def SelectionSnapshot(buf: number = 0): dict<any>
  var source = buf == 0 ? bufnr() : buf
  var state = LiveState(source)
  return empty(state) ? {} : {revision: getbufvar(source, 'simplemulti_revision', 0),
    items: deepcopy(FileOrder(state.items))}
enddef

def Changed()
  s_paste_id += 1
  b:simplemulti_revision = get(b:, 'simplemulti_revision', 0) + 1
  if exists('#User#SimpleMultiChanged')
    try
      doautocmd <nomodeline> User SimpleMultiChanged
    catch
      # Observers must not interrupt an edit or keep stale selections alive.
    endtry
  endif
  redrawstatus
enddef

def Refresh()
  Setup()
  var state = State()
  # The two sweeps used to run over 1 to line('$') on every press.  That is
  # cheap while the buffer is small and stops being cheap when it is not: with
  # 1000 selections live the pair costs 0.037 ms at 2000 lines, 0.237 ms at
  # 20000, and 1.595 ms at 100000 -- by then three quarters of everything
  # Refresh() does.  Properties of ours can only exist where the previous
  # Refresh() put them, so sweeping that range (widened to cover the lines this
  # call is about to paint, in case a caller reordered items into it) removes
  # exactly the same properties for 0.001 ms.  Clear() keeps the whole-buffer
  # sweep as the backstop for anything that escapes this bookkeeping.
  var sweep_first: number = state.painted[0]
  var sweep_last: number = state.painted[1]
  if state.painted_tick != b:changedtick
    # ...but "properties of ours can only exist where the previous Refresh()
    # put them" stops being true the moment the text moves, because Vim keeps
    # text properties in the undo state.  Invalidate() normally removes an
    # undo-restored property as soon as TextChanged is delivered, but this is
    # the backstop for a suppressed event and for re-sourcing mid-session: the
    # fresh state has no memory of what the previous one painted.  The first
    # Refresh() after any text change therefore sweeps everything; later
    # presses, which cannot change text, narrow again.
    sweep_first = 1
    sweep_last = line('$')
  endif
  for item in state.items
    if sweep_first == 0 || item.lnum < sweep_first
      sweep_first = item.lnum
    endif
    if item.lnum > sweep_last
      sweep_last = item.lnum
    endif
  endfor
  if sweep_first > 0
    sweep_last = min([sweep_last, line('$')])
    if sweep_first <= sweep_last
      prop_remove({type: 'SimpleMultiSelection', all: true}, sweep_first, sweep_last)
      prop_remove({type: 'SimpleMultiPrimary', all: true}, sweep_first, sweep_last)
    endif
  endif
  var painted_first = 0
  var painted_last = 0
  for index in range(len(state.items))
    var item = state.items[index]
    var length = item.length
    if length <= 0
      # A Vertical() cursor carries no length; give it one column to show, and
      # nothing at all when it sits past the end of its line.  getline() is
      # only needed for those, so it stays out of the common path where every
      # item already knows how wide it is.
      length = strlen(matchstr(getline(item.lnum), '.', item.col - 1))
    endif
    if length <= 0
      continue
    endif
    prop_add(item.lnum, item.col, {
      type: index == state.primary ? 'SimpleMultiPrimary' : 'SimpleMultiSelection',
      length: length,
    })
    if painted_first == 0 || item.lnum < painted_first
      painted_first = item.lnum
    endif
    if item.lnum > painted_last
      painted_last = item.lnum
    endif
  endfor
  state.painted = [painted_first, painted_last]
  state.painted_tick = b:changedtick
  Changed()
  redraw
enddef

# The one pattern both WordAtCursor() and Occurrences() search with, so that
# the word the cursor is on is by construction a word the scan can find.
def WordPattern(word: string): string
  return '\C\V\<' .. escape(word, '\') .. '\>'
enddef

def MaximumSelections(): number
  # This value sits in a loop boundary and in the cache key.  A typo in a vimrc
  # must not turn `0` into the surprising cap of one (the first hit made
  # len(out) >= 0), or make a comparison throw halfway through a keypress.
  var configured: any = get(g:, 'simplemulti_max_selections', 1000)
  return type(configured) == v:t_number && configured > 0 ? configured : 1000
enddef

def ForgetHistory(buf: number)
  if has_key(s_history, buf)
    remove(s_history, buf)
  endif
enddef

def Remember()
  var buf = bufnr()
  var history = get(s_history, buf, [])
  if empty(history) || history[-1].changedtick != b:changedtick
    history = []
    s_history[buf] = history
  endif
  var state = LiveState(buf)
  # Item dictionaries and provider ranges are immutable. Only the list
  # of active items changes in place. Rebuild the key set on restore.
  var entry = empty(state) ? EmptyState() : copy(state)
  entry.items = copy(entry.items)
  entry.keys = {}
  entry.cursor = getpos('.')
  add(history, entry)
  if len(history) > HISTORY_LIMIT
    remove(history, 0)
  endif
enddef

export def CanUndoSelection(buf: number = 0): bool
  var source = buf == 0 ? bufnr() : buf
  var history = get(s_history, source, [])
  return !empty(history) && history[-1].changedtick == getbufvar(source, 'changedtick', -1)
    && len(history[-1].items) <= MaximumSelections()
enddef

export def UndoSelection(): bool
  if !CanUndoSelection()
    return false
  endif
  var entry = remove(s_history[bufnr()], -1)
  setpos('.', remove(entry, 'cursor'))
  # Sweep the current paint, including items that we are about to drop.
  var state = State()
  entry.painted = state.painted
  entry.painted_tick = state.painted_tick
  for item in entry.items
    entry.keys[Key(item)] = true
  endfor
  b:simplemulti_state = entry
  Refresh()
  return true
enddef

# This used to walk the line run by run from column 1 -- match(text, '\k\+',
# start), matchstr() the run back out, advance, repeat -- which rescans the
# string from each offset and is quadratic in line length.  One <C-n> with the
# cursor near the end of a minified .js/.css/.json line cost 34 ms at 43 KB,
# 287 ms at 175 KB and 1087 ms at 351 KB: a full second of frozen Vim for a
# keypress.  expand('<cword>') answers the same question in 0.0001 ms no matter
# how long the line is, and one matchstrpos() anchored near the cursor recovers
# the start column in 0.012 ms, flat -- 35 ms for the whole press at 351 KB,
# the rest of which is Occurrences() walking that one enormous line.
#
# Taking the word from <cword> rather than from \k\+ also settles a
# disagreement that mattered on multibyte text.  \k\+ treats a run of keyword
# characters as one word whatever scripts they mix; <cword> and the \< \> atoms
# both split it where mb_get_class() changes.  So with the cursor on `name`
# inside `変数name` the old scan called the word `変数name`, and Occurrences()
# then hunted for \<変数name\> -- never the \<name\> the user was pointing at,
# and never the standalone `name` elsewhere in the buffer.  Now both ends agree,
# because the anchor below searches with the very pattern Occurrences() uses.
def WordAtCursor(): dict<any>
  var word = expand('<cword>')
  # <cword> falls forward to the next word on the line when the cursor sits on
  # whitespace, and hands back a run of punctuation when it sits on
  # punctuation.  The second is not a word at all; the first is a word, but not
  # this one, and the span check below is what rejects it.
  if empty(word) || word !~# '^\k\+$'
    return {}
  endif
  var cursor_col = col('.')
  # An occurrence covering the cursor cannot begin earlier than
  # cursor_col - strlen(word), and two occurrences of the same word cannot
  # overlap, so the first match at or after that probe is the one under the
  # cursor.  The probe deliberately starts short of the word and so can land
  # inside whatever precedes it, which is why the fourth argument is here:
  # given a {start} but no {count}, match() searches a copy of the string
  # truncated at {start}, and \< then fires on the truncated head --
  # match('abcdef', '\<def\>', 3) claims a word boundary in the middle of
  # `abcdef` where match('abcdef', '\<def\>', 3, 1) correctly finds none.  The
  # two agree at every probe this actually produces (5021 cursor positions over
  # a mixed-script corpus, no disagreement), so the {count} is not covering for
  # a live bug -- it is what makes the anchor correct on its own terms instead
  # of by an accident of the arithmetic above it.
  var hit = matchstrpos(getline('.'), WordPattern(word),
    max([0, cursor_col - strlen(word)]), 1)
  if hit[1] < 0 || cursor_col < hit[1] + 1 || cursor_col > hit[2]
    return {}
  endif
  return {word: word, lnum: line('.'), col: hit[1] + 1, length: strlen(word)}
enddef

# matchbufline() runs the scan in Vim, but materializes every match. Limit
# it to whole lines with a known byte budget. Long lines and the two partial
# lines on either side of a wrapped search keep the bounded per-hit walk.
# An empty needle means a user pattern. Collect one extra hit to distinguish a
# complete selection from a capped page, and refuse empty matches.
def ScanOccurrences(pattern: string, needle: string, maximum: number,
    first: list<number>, last: list<number>): list<dict<any>>
  var out: list<dict<any>> = []
  var width = strlen(needle)
  var lnum = first[0]
  var full_end = last[0] - (last[1] >= 0 ? 1 : 0)
  var hit_limit = width == 0 && maximum < v:numbermax ? maximum + 1 : maximum
  var byte_limit = min([65536, max([4096, width * min([maximum, 1000])])])
  var end_byte = full_end >= lnum && exists('*matchbufline') && has('byte_offset')
    ? line2byte(full_end + 1) : -1
  while lnum <= last[0]
    var start = lnum == first[0] ? first[1] : 0
    if start == 0 && end_byte > 0 && lnum <= full_end
      var offset = line2byte(lnum)
      var finish = offset + byte_limit >= end_byte ? full_end : byte2line(offset + byte_limit) - 1
      # For a long line, an exact string count bounds the number of literal
      # or whole-word hits without allocating a list of them. A sparse line
      # can then be matched in one pass instead of copied per occurrence.
      if finish < lnum && width > 0 && count(getline(lnum), needle) <= min([maximum, 1000])
        finish = lnum
      endif
      if offset > 0 && finish >= lnum
        for hit in matchbufline(bufnr(), pattern, lnum, finish)
          var length = width > 0 ? width : strlen(hit.text)
          if length <= 0
            throw 'SimpleMulti: empty or overlapping match'
          endif
          add(out, {lnum: hit.lnum, col: hit.byteidx + 1, length: length})
          if len(out) >= hit_limit
            return out
          endif
        endfor
        lnum = finish + 1
        continue
      endif
    endif
    var text = getline(lnum)
    var stop = lnum == last[0] && last[1] >= 0 ? last[1] : strlen(text)
    # match() copies a Vim9 string argument on each hit. Bound those
    # copies on dense, minified ASCII lines. One byte of context on each
    # side is sufficient for ASCII word boundaries, even at a wrap point.
    # Keep the full context for Unicode, long needles and general patterns.
    var chunked = width > 0 && width <= 4096 && stop - start > 65536
      && strlen(text) == strchars(text)
    var chunk = ''
    var base = 0
    var limit = 0
    while start < stop || (width == 0 && start == stop)
      # Keep the context before a nonzero start so a word boundary isn't
      # manufactured by truncating the line at the cursor.
      var found: number
      var length = width
      if chunked
        if start >= limit
          base = max([0, start - 1])
          limit = min([stop, start + 4096])
          chunk = strpart(text, base, limit - base + width)
        endif
        found = match(chunk, pattern, start - base, 1)
        if found < 0 || base + found >= limit
          start = limit
          continue
        endif
        found += base
      elseif width > 0
        found = match(text, pattern, start, 1)
      else
        var hit = matchstrpos(text, pattern, start, 1)
        found = hit[1]
        length = hit[2] - hit[1]
      endif
      if found < 0 || found + length > stop
        break
      endif
      if length <= 0 || found < start
        throw 'SimpleMulti: empty or overlapping match'
      endif
      add(out, {lnum: lnum, col: found + 1, length: length})
      if len(out) >= hit_limit
        return out
      endif
      start = found + length
    endwhile
    lnum += 1
  endwhile
  return out
enddef

def Occurrences(word: string, maximum: number, first: list<number>, literal: bool): list<dict<any>>
  if empty(word)
    return []
  endif
  var pattern = literal ? '\C\V' .. escape(word, '\') : WordPattern(word)
  var tail = ScanOccurrences(pattern, word, maximum, first, [line('$'), -1])
  if len(tail) == maximum || first == [1, 0]
    return tail
  endif
  # The wrapped prefix is exclusive of the seed, even within the same line.
  # Keep the result in buffer order so SelectNext's walk after the primary
  # works independently of which side of the wrap it is on.
  var head = ScanOccurrences(pattern, word, maximum - len(tail), [1, 0], first)
  return extend(head, tail)
enddef

def CachedOccurrences(word: string, first: list<number> = [1, 0],
    literal: bool = false): list<dict<any>>
  # The cap and scan origin belong in the key as much as the buffer, word and
  # text do. SelectAll scans from line one; a running SelectNext session
  # starts where its first accepted occurrence was, then wraps only at EOF.
  var maximum = MaximumSelections()
  if get(s_cache, 'bufnr', -1) == bufnr()
      && get(s_cache, 'word', '') ==# word
      && get(s_cache, 'literal', false) == literal
      && get(s_cache, 'changedtick', -1) == b:changedtick
      && get(s_cache, 'iskeyword', '') ==# &l:iskeyword
      && get(s_cache, 'maximum', -1) == maximum
      && get(s_cache, 'first', []) == first
    return s_cache.items
  endif
  var items = Occurrences(word, maximum, first, literal)
  s_cache = {bufnr: bufnr(), word: word, changedtick: b:changedtick,
    iskeyword: &l:iskeyword, maximum: maximum, first: first, literal: literal, items: items}
  return items
enddef

def AddItem(state: dict<any>, item: dict<any>): bool
  var key = Key(item)
  if has_key(state.keys, key) || len(state.items) >= MaximumSelections()
    return false
  endif
  add(state.items, item)
  if item.length == 0 && state.kind !=# 'vertical'
    state.mixed = true
  endif
  state.keys[key] = true
  state.primary = len(state.items) - 1
  state.changedtick = b:changedtick
  cursor(item.lnum, item.col)
  return true
enddef

# Cached matches are in file order. Start at the primary using a binary
# search, so a counted gesture need not rescan every earlier hit for each
# addition. Comparing dicts with index() here was particularly expensive.
def LowerBound(items: list<dict<any>>, primary: dict<any>): number
  var lo = 0
  var hi = len(items)
  while lo < hi
    var mid = (lo + hi) / 2
    if ComparePosition(items[mid], primary) < 0
      lo = mid + 1
    else
      hi = mid
    endif
  endwhile
  return lo
enddef

def NextCandidate(state: dict<any>, occurrences: list<dict<any>>, start: number): dict<any>
  var i = start
  var remaining = len(occurrences)
  while remaining > 0
    if i == len(occurrences)
      i = 0
    endif
    var item = occurrences[i]
    i += 1
    remaining -= 1
    if has_key(state.keys, Key(item))
      continue
    endif
    # A vertically added insertion point can sit inside a word that the
    # next wrapped scan would otherwise select. Keep the edit plan disjoint.
    if get(state, 'mixed', false) && indexof(state.items, (_, point) =>
        point.length == 0 && point.lnum == item.lnum && point.col > item.col
        && point.col < item.col + item.length) >= 0
      continue
    endif
    return item
  endwhile
  return {}
enddef

def Candidates(state: dict<any>): list<dict<any>>
  if state.kind ==# 'ranges'
    return state.ranges
  endif
  var seed = state.items[0]
  return CachedOccurrences(state.word, get(state, 'anchor', [seed.lnum, seed.col - 1]),
    state.kind ==# 'literal')
enddef

def Following(state: dict<any>): dict<any>
  var source = Candidates(state)
  var primary = state.items[state.primary]
  var at = LowerBound(source, primary)
  var candidate = NextCandidate(state, source, at)
  # A word scan starts at the first selected item. If that item is
  # primary, an earlier candidate already proves this page reached EOF.
  if state.kind ==# 'ranges' || len(source) < MaximumSelections()
      || (state.kind ==# 'word' && state.primary == 0 && !empty(candidate))
      || (!empty(candidate) && ComparePosition(candidate, primary) > 0
      && at < len(source) && ComparePosition(source[at], primary) == 0)
    return candidate
  endif
  # A full page can hide hits beyond the primary. Rotate the page instead
  # of jumping to an earlier skipped match or treating the cap as EOF.
  var first = [primary.lnum, primary.col - 1 + primary.length]
  var page = CachedOccurrences(state.word, first, state.kind ==# 'literal')
  var next = NextCandidate(state, page, LowerBound(page, primary))
  if state.kind ==# 'literal' && !empty(next)
    # A rotated scan of repeated text (e.g. "aa" in "aaaaa") can intersect
    # the original anchor after wrapping. Keep only disjoint ranges.
    for selected in state.items
      if next.lnum == selected.lnum && next.col < selected.col + selected.length
          && selected.col < next.col + next.length
        return {}
      endif
    endfor
  endif
  return next
enddef

# One keystroke (including its count) produces one history entry, one
# repaint and one notification. AddItem() never publishes a partial set.
def ExtendMatches(state: dict<any>, amount: number, seeded: bool)
  var changed = seeded
  var remaining = amount
  var cap = MaximumSelections()
  if remaining > 1 && len(state.items) < cap && !get(state, 'mixed', false)
    # A new scan starts at its seed and may include a wrapped prefix.
    # For a full page of a running session let Following() handle the
    # wrap. Literal matches on rotated pages need its overlap checks.
    var items = Candidates(state)
    var primary = state.items[state.primary]
    var at = LowerBound(items, primary)
    var complete = seeded || state.kind ==# 'ranges' || len(items) < cap
    if at < len(items) && ComparePosition(items[at], primary) == 0
        && (state.kind !=# 'literal' || complete)
      var limit = complete ? len(items) - 1 : len(items) - at - 1
      for step in range(1, limit)
        var item = items[(at + step) % len(items)]
        if !changed
          if has_key(state.keys, Key(item))
            continue
          endif
          Remember()
        endif
        if !AddItem(state, item)
          continue
        endif
        changed = true
        remaining -= 1
        if remaining == 0 || len(state.items) == cap
          break
        endif
      endfor
    endif
  endif
  while remaining > 0 && len(state.items) < cap
    var candidate = Following(state)
    if empty(candidate)
      break
    endif
    if !changed
      Remember()
    endif
    if !AddItem(state, candidate)
      break
    endif
    changed = true
    remaining -= 1
  endwhile
  if changed
    Refresh()
  endif
enddef

export def SelectNext(amount: number = 1)
  if !&l:modifiable || &l:readonly || amount < 1
    return
  endif
  var state = ActionState()
  var seeded = empty(state.items)
  if seeded
    var first = WordAtCursor()
    if empty(first)
      return
    endif
    Remember()
    state.kind = 'word'
    state.word = first.word
    AddItem(state, {lnum: first.lnum, col: first.col, length: first.length})
  elseif state.kind ==# 'vertical'
    return
  endif
  ExtendMatches(state, amount, seeded)
enddef

def Focus(state: dict<any>)
  var item = state.items[state.primary]
  cursor(item.lnum, item.col)
  normal! zv
  Refresh()
enddef

export def FocusAt(lnum: number, col: number, revision: number): bool
  var state = LiveState(bufnr())
  if empty(state) || revision != get(b:, 'simplemulti_revision', 0)
    return false
  endif
  var index = indexof(state.items, (_, item) => item.lnum == lnum && item.col == col)
  if index < 0
    return false
  endif
  state.primary = index
  Focus(state)
  return true
enddef

export def Cycle(delta: number)
  var state = ActionState()
  var size = len(state.items)
  if size > 0
    state.primary = (state.primary + delta % size + size) % size
    Focus(state)
  endif
enddef

# Like "move last selection to next match". Never drop the last match if
# there is no replacement. A full word scan page may still have more hits
# past its cap, so ask for the next page from the primary when needed.
export def Skip()
  var state = ActionState()
  if empty(state.items) || state.kind ==# 'vertical'
    return
  endif
  var previous = state.items[state.primary]
  var candidate = Following(state)
  if !empty(candidate)
    Remember()
    remove(state.keys, Key(previous))
    state.items[state.primary] = candidate
    state.keys[Key(candidate)] = true
    Focus(state)
  endif
enddef

def ReplaceSelections(state: dict<any>, items: list<dict<any>>, primary: number = 0)
  state.mixed = false
  state.items = copy(items)
  state.keys = {}
  for item in state.items
    state.keys[Key(item)] = true
  endfor
  state.primary = empty(state.items) ? -1 : primary
  state.changedtick = b:changedtick
  Refresh()
enddef

export def SelectAll()
  var state = ActionState()
  if !empty(state.items) && state.kind !=# 'word'
    if state.kind !=# 'vertical'
      var source = Candidates(state)
      var items = source[: MaximumSelections() - 1]
      if items !=# state.items
        Remember()
        ReplaceSelections(state, items)
      endif
    endif
    return
  endif
  # No selections means no live session, even if a previous zero-result scan
  # left its word behind (for example after 'iskeyword' changed).  Re-read the
  # cursor so one vanished word cannot lock every later SelectAll onto itself.
  if empty(state.items)
    var first = WordAtCursor()
    if empty(first)
      state.word = ''
      state.keys = {}
      state.primary = -1
      Refresh()
      return
    endif
    state.kind = 'word'
    state.word = first.word
  endif
  # copy(): CachedOccurrences() hands back the list it is holding onto, and
  # AddItem() and RemoveCurrent() mutate state.items in place.  Without the
  # copy a later <C-n> or <C-x> would edit the cache from under the next press.
  var items = CachedOccurrences(state.word)
  if items !=# state.items
    Remember()
    ReplaceSelections(state, items)
  endif
enddef

# A column inside a multi-byte character (or between its base and a
# combining mark) must never be passed to strpart() as an edit boundary.
def Boundary(text: string, offset: number): bool
  if offset < 0 || offset > strlen(text)
    return false
  endif
  return offset == strlen(text) || char2nr(strpart(text, offset, 1)) < 128
    || byteidx(text, charidx(text, offset)) == offset
enddef

def ComparePosition(left: dict<any>, right: dict<any>): number
  return left.lnum == right.lnum ? left.col - right.col : left.lnum - right.lnum
enddef

# Most whole-file scans already produce file order. Only sort a private
# copy when wrapping, skipping or adding upward cursors disturbed it.
def FileOrder(items: list<dict<any>>): list<dict<any>>
  var lnum = 0
  var col = 0
  for item in items
    if item.lnum < lnum || (item.lnum == lnum && item.col < col)
      return sort(copy(items), ComparePosition)
    endif
    lnum = item.lnum
    col = item.col
  endfor
  return items
enddef

def SingleLinePattern(pattern: string): bool
  # A branch that needs buffer context could silently disappear from a
  # disjunction in a line-by-line search. Refuse common buffer-only atoms.
  var atoms = substitute(pattern, '\\\\', '', 'g')
  if atoms =~# '\m\\[n_]' || atoms =~# '\m\\%\%([V''^$]\|#\%(=\)\@!\|[<>]\=\d\+l\)'
    echo '[SimpleMulti] Use a single-line pattern without buffer-position atoms'
    return false
  endif
  return true
enddef

def SearchFlags(query: string): string
  var pattern = query
  # matchstrpos() always starts in magic mode and leaves 'smartcase' to us.
  # Keep a user-specified engine selector at byte zero (E1281).
  var flags = &magic ? '' : '\M'
  # An escaped directive such as \V or \Z is not an uppercase search term.
  if &ignorecase && &smartcase
    var plain = substitute(pattern, '\\.', '', 'g')
    if plain !=# tolower(plain)
      flags ..= '\C'
    endif
  endif
  if flags !=# ''
    var engine = matchstr(pattern, '^\\%#=[012]')
    pattern = engine .. flags .. strpart(pattern, strlen(engine))
  endif
  return pattern
enddef

# Rebuild the provider set too, so SelectAll cannot resurrect rejected items.
export def Filter(query: string, invert: bool = false): bool
  var state = LiveState(bufnr())
  if empty(state) || empty(query) || !SingleLinePattern(query)
    return false
  endif
  var pattern = SearchFlags(query)
  var ordered = FileOrder(state.items)
  var texts = SelectedText(ordered)
  if empty(texts)
    echo '[SimpleMulti] Filtering requires text selections'
    return false
  endif
  var kept: list<dict<any>> = []
  try
    for i in range(len(ordered))
      if (match(texts[i], pattern) >= 0) != invert
        add(kept, ordered[i])
      endif
    endfor
  catch /^Vim/
    echo '[SimpleMulti] ' .. v:exception
    return false
  endtry
  return Refine(state, kept)
enddef

# An earlier RemoveCurrent can leave candidates outside the live set.
# Freeze even an all-matching subset before a later SelectAll or Skip.
def Refine(state: dict<any>, ranges: list<dict<any>>): bool
  if empty(ranges)
    echo '[SimpleMulti] No selections would remain'
    return false
  endif
  if !&l:modifiable || &l:readonly || len(ranges) > MaximumSelections()
    return false
  endif
  if state.kind ==# 'ranges' && ranges == get(state, 'ranges', [])
    return true
  endif
  return SelectRanges(ranges)
enddef

# Keep one span per selected row. A vertical cursor also identifies a row.
# As with the public range API, zero-length spans cannot enter this set.
export def Lines(whole: bool = false): bool
  var state = LiveState(bufnr())
  if empty(state)
    return false
  endif
  var ranges: list<dict<any>> = []
  for lnum in SelectionLines()
    var text = getline(lnum)
    var content = whole ? text : trim(text, " \t")
    if !empty(content)
      add(ranges, {lnum: lnum, col: whole ? 1 : stridx(text, content) + 1,
        length: strlen(content)})
    endif
  endfor
  return Refine(state, ranges)
enddef

# Stable, file-ordered distinct values. Keep the original spelling and
# position of the first match even when the search wrapped from the end.
export def Unique(foldcase: bool = false): bool
  var state = LiveState(bufnr())
  if empty(state)
    return false
  endif
  var ordered = FileOrder(state.items)
  var texts = SelectedText(ordered)
  if empty(texts)
    echo '[SimpleMulti] Deduplication requires text selections'
    return false
  endif
  var seen: dict<bool> = {}
  var kept: list<dict<any>> = []
  for i in range(len(ordered))
    var key = foldcase ? tolower(texts[i]) : texts[i]
    if !has_key(seen, key)
      seen[key] = true
      add(kept, ordered[i])
    endif
  endfor
  return Refine(state, kept)
enddef

# Collect variable-width matches from live source lines. A count-only
# :substitute would replace the user's repeat-substitute expression even
# with :keeppatterns. Use the same bounded scan as literal selections.
export def Search(first: number, last: number, query: string = ''): bool
  var pattern = query ==# '' ? @/ : query
  if empty(pattern)
    echo '[SimpleMulti] Search with / first or supply a pattern'
    return false
  endif
  if !&l:modifiable || &l:readonly || first < 1 || last < first || last > line('$')
    return false
  endif
  if !SingleLinePattern(pattern)
    return false
  endif
  pattern = SearchFlags(pattern)
  var cap = MaximumSelections()
  var ranges: list<dict<any>> = []
  try
    ranges = ScanOccurrences(pattern, '', cap, [first, 0], [last, -1])
  catch /^SimpleMulti:/
    echo '[SimpleMulti] Pattern contains an empty or overlapping match'
    return false
  catch /^Vim/
    echo '[SimpleMulti] ' .. v:exception
    return false
  endtry
  if len(ranges) > cap
    echo $'[SimpleMulti] More than {cap} matches. Narrow the pattern or line range'
    return false
  elseif empty(ranges)
    echo '[SimpleMulti] No single-line matches'
    return false
  endif
  if !SelectRanges(ranges)
    echo '[SimpleMulti] Invalid match boundaries'
    return false
  endif
  return true
enddef

export def SearchVisual()
  var a = line('v')
  var z = line('.')
  execute "normal! \<Esc>"
  Search(min([a, z]), max([a, z]))
enddef

# Public hand-off for semantic providers. Validate the complete snapshot
# before replacing any existing selections. Do not retain caller-owned data
# or fall back to a buffer-wide text scan on a later SelectAll().
export def SelectRanges(ranges: list<any>, preferred: dict<any> = {}): bool
  if !empty(preferred) && (type(get(preferred, 'lnum', '')) != v:t_number
      || type(get(preferred, 'col', '')) != v:t_number || preferred.lnum < 1 || preferred.col < 1)
    return false
  endif
  return InstallRanges(ranges, preferred)
enddef

def InstallRanges(ranges: list<any>, preferred: dict<any>): bool
  if !&l:modifiable || &l:readonly || empty(ranges) || len(ranges) > MaximumSelections()
    return false
  endif
  var source: list<dict<any>> = []
  for item in ranges
    if type(item) != v:t_dict || type(get(item, 'lnum', '')) != v:t_number
        || type(get(item, 'col', '')) != v:t_number
        || type(get(item, 'length', '')) != v:t_number
        || item.lnum < 1 || item.lnum > line('$') || item.col < 1 || item.length < 1
      return false
    endif
    add(source, {lnum: item.lnum, col: item.col, length: item.length})
  endfor
  source = FileOrder(source)
  var focus_row = get(preferred, 'lnum', line('.'))
  var focus_col = get(preferred, 'col', col('.'))
  var primary = 0
  var row = 0
  var text = ''
  var size = 0
  var stop = 0
  for i in range(len(source))
    var item = source[i]
    if item.lnum != row
      row = item.lnum
      text = getline(row)
      size = strlen(text)
      stop = 0
    endif
    var start = item.col - 1
    # stop is a validated character boundary. Pass only the gap or match
    # plus the next codepoint to Boundary(). Copying and walking from byte
    # zero for every endpoint rescanned a long CJK prefix up to 2,000 times.
    var gap = start - stop
    if gap < 0 || item.length > size - start
        || (gap > 0 && !Boundary(strpart(text, stop, gap + 6), gap))
        || !Boundary(strpart(text, start, item.length + 6), item.length)
      return false
    endif
    stop = start + item.length
    if row == focus_row && focus_col > start && focus_col <= stop
      primary = i
    endif
  endfor
  Remember()
  var state = EmptyState()
  state.kind = 'ranges'
  state.ranges = source
  b:simplemulti_state = state
  ReplaceSelections(state, source, primary)
  return true
enddef

# <ScriptCmd> runs before Vim updates '< and '>. Read the live anchor, then
# leave Visual mode without yanking, changing a register or moving a mark.
export def SelectVisual(all: bool)
  if !&l:modifiable || &l:readonly
    return
  endif
  var live = index(['v', 'V', "\<C-v>"], mode()) >= 0
  var kind = live ? mode() : visualmode()
  var a = getpos(live ? 'v' : "'<")
  var bpos = getpos(live ? '.' : "'>")
  if a[1] < 1 || a[1] != bpos[1] || index(['v', 'V'], kind) < 0
    echo '[SimpleMulti] Select text on one line'
    return
  endif
  var text = getline(a[1])
  var start = kind ==# 'V' ? 0 : min([a[2], bpos[2]]) - 1
  var stop = kind ==# 'V' ? strlen(text) : min([strlen(text), max([a[2], bpos[2]]) - 1])
  if stop < strlen(text) && (&selection !=# 'exclusive' || start == stop)
    stop += strlen(matchstr(text, '.', stop))
  endif
  if start >= stop || !Boundary(text, start) || !Boundary(text, stop)
    return
  endif
  if live
    execute "normal! \<Esc>"
  endif
  Remember()
  var state = EmptyState()
  state.kind = 'literal'
  state.word = strpart(text, start, stop - start)
  state.anchor = [a[1], start]
  b:simplemulti_state = state
  var seed = {lnum: a[1], col: start + 1, length: stop - start}
  if all
    var source = CachedOccurrences(state.word, state.anchor, true)
    cursor(seed.lnum, seed.col)
    ReplaceSelections(state, source, max([0, index(source, seed)]))
  else
    AddItem(state, seed)
    ExtendMatches(state, 1, true)
  endif
enddef

export def Vertical(delta: number, amount: number = 1)
  if (delta != 1 && delta != -1) || amount < 1 || !&l:modifiable || &l:readonly
    return
  endif
  var state = ActionState()
  var target_vcol: number
  var changed: bool = empty(state.items)
  if changed
    Remember()
    state.kind = 'vertical'
    target_vcol = virtcol('.', true)[0]
    AddItem(state, {lnum: line('.'), col: min([col('.'), strlen(getline('.')) + 1]),
      length: 0, vcol: target_vcol})
  elseif state.kind ==# 'ranges'
    return
  endif
  var primary = state.items[state.primary]
  target_vcol = get(primary, 'vcol', virtcol([primary.lnum, primary.col], true)[0])
  var target_line = primary.lnum + delta
  # Keep the screen column as the session walks across tabs and short lines.
  # Clamping a short row's byte column into the next primary used to collapse
  # every later cursor to that row's end, and a tab's one byte was mistaken for
  # one screen cell.  Edits still clamp to the actual end of a short row; vcol
  # only remembers where a later, longer row should land.
  var remaining = amount
  while remaining > 0 && len(state.items) < MaximumSelections()
      && target_line >= 1 && target_line <= line('$')
    var target_col = target_vcol >= virtcol([target_line, '$'])
      ? strlen(getline(target_line)) + 1 : virtcol2col(0, target_line, target_vcol)
    var item = {lnum: target_line, col: max([1, target_col]), length: 0, vcol: target_vcol}
    if !has_key(state.keys, Key(item)) && (state.kind ==# 'vertical'
        || indexof(state.items, (_, other) => other.lnum == target_line
          && target_col >= other.col && target_col < other.col + other.length) < 0)
      if !changed
        Remember()
      endif
      AddItem(state, item)
      remaining -= 1
      changed = true
    endif
    target_line += delta
  endwhile
  if changed
    Refresh()
  endif
enddef

export def RemoveCurrent()
  var state = ActionState()
  if state.primary < 0 || state.primary >= len(state.items)
    return
  endif
  if len(state.items) == 1
    Clear()
  else
    Remember()
    remove(state.keys, Key(state.items[state.primary]))
    remove(state.items, state.primary)
    state.primary = min([state.primary, len(state.items) - 1])
    Focus(state)
  endif
enddef

# Assemble each affected line once in buffer order. This also fixes the
# order for register distribution when selection wrapped past the last line.
def Plan(items: list<dict<any>>, kind: string, values: list<string>): list<dict<any>>
  var rows: list<dict<any>> = []
  var i = 0
  while i < len(items)
    var lnum = items[i].lnum
    var before = getline(lnum)
    var size = strlen(before)
    var text = before
    var base = 0
    var parts: list<string> = []
    var offset = 0
    var first = items[i].col
    while i < len(items) && items[i].lnum == lnum
      var item = items[i]
      var start = item.col - 1
      if start < offset || item.length > size - start
        return []
      endif
      if start > offset
        add(parts, strpart(text, offset - base, start - offset))
      endif
      # Passing a string to strpart() can copy it in compiled Vim9. Drop
      # a large consumed prefix once it accounts for half the remaining line.
      if start - base > 8192 && start - base >= size - start
        text = strpart(text, start - base)
        base = start
      endif
      if kind ==# 'append'
        add(parts, strpart(text, start - base, item.length))
      endif
      if kind ==# 'surround'
        add(parts, values[0])
        add(parts, strpart(text, start - base, item.length))
        add(parts, values[1])
      elseif kind !=# 'delete'
        add(parts, values[len(values) == 1 ? 0 : i])
      endif
      if kind ==# 'insert'
        add(parts, strpart(text, start - base, item.length))
      endif
      offset = start + item.length
      i += 1
    endwhile
    add(parts, strpart(text, offset - base))
    var after = join(parts, '')
    if after !=# before
      add(rows, {lnum: lnum, before: before, after: after, col: first})
    endif
  endwhile
  return rows
enddef

def Apply(state: dict<any>, kind: string, values: list<string>)
  ApplyRows(Plan(FileOrder(state.items), kind, values))
enddef

def ApplyRows(rows: list<dict<any>>)
  s_applying = true
  try
    var first = true
    for row in rows
      if !first
        undojoin
      endif
      setline(row.lnum, row.after)
      first = false
    endfor
  finally
    s_applying = false
  endtry
  Clear()
enddef

# Return [value] or [] so the entire signed range remains available.
def Decimal(field: string): list<number>
  if field !~# '\m^[+-]\=\d\+$'
    return []
  endif
  # str2nr() clamps out-of-range values, including the magnitude of
  # v:numbermin. Round-trip normalized decimal text before using it.
  var digits = trim(field, '+-0', 1)
  var decimal = empty(digits) ? '0' : (field[0] ==# '-' ? '-' : '') .. digits
  var value = decimal ==# string(v:numbermin) ? v:numbermin : str2nr(decimal, 10)
  return string(value) ==# decimal ? [value] : []
enddef

def NumberArgs(args: string): list<number>
  var fields = split(args, '\m[ \t]\+')
  if len(fields) > 3
    return []
  endif
  var values = [1, 1, 0]
  for [i, field] in items(fields)
    var parsed = Decimal(field)
    if empty(parsed)
      return []
    endif
    values[i] = parsed[0]
  endfor
  return values[2] >= 0 && values[2] <= 64 ? values : []
enddef

def AdditionOverflows(value: number, step: number): bool
  return (step > 0 && value > v:numbermax - step)
    || (step < 0 && value < v:numbermin - step)
enddef

def NumberState(): dict<any>
  var state = LiveState(bufnr())
  return empty(state) || !&l:modifiable || &l:readonly || &undolevels < 0
    || len(state.items) > MaximumSelections() ? {} : state
enddef

export def Number(args: string = ''): bool
  var state = NumberState()
  if empty(state)
    return false
  endif
  var fields = NumberArgs(args)
  if empty(fields)
    echo '[SimpleMulti] Expected decimal start, step and digit width (0 to 64)'
    return false
  endif
  var [current, step, width] = fields
  var values: list<string> = []
  for i in range(len(state.items))
    if i > 0
      # Check before adding. Multiplying step by i can overflow even
      # when each term of a sequence crossing zero is representable.
      if AdditionOverflows(current, step)
        echo '[SimpleMulti] Number sequence exceeds the Vim integer range'
        return false
      endif
      current += step
    endif
    add(values, printf('%0*d', width + (current < 0 ? 1 : 0), current))
  endfor
  var rows = Plan(FileOrder(state.items), 'replace', values)
  if empty(rows)
    return false
  endif
  ApplyRows(rows)
  return true
enddef

def AdjustedText(text: string, value: number): string
  # Pad only fields that already have leading zeros. Decrementing 10
  # gives 9, but 010 gives 009. Avoid abs(v:numbermin), which overflows.
  var original = trim(text, '+-', 1)
  var width = original[0] ==# '0' ? strlen(original) : 0
  var sign = value < 0 ? '-' : (text[0] ==# '+' ? '+' : '')
  var digits = trim(string(value), '-', 1)
  return sign .. repeat('0', max([0, width - strlen(digits)])) .. digits
enddef

export def Adjust(delta: string = ''): bool
  var state = NumberState()
  if empty(state)
    return false
  endif
  var amount = Decimal(empty(delta) ? '1' : delta)
  if empty(amount)
    echo '[SimpleMulti] Expected a signed decimal increment'
    return false
  endif
  var step = amount[0]
  if step == 0
    return false
  endif
  var ordered = FileOrder(state.items)
  var values = SelectedText(ordered)
  if empty(values)
    echo '[SimpleMulti] Select whole decimal integers'
    return false
  endif
  # Build all replacements before editing. Invalid or overflowing input
  # anywhere leaves the original selection, registers and undo tree alone.
  for [i, text] in items(values)
    var parsed = Decimal(text)
    if empty(parsed) || AdditionOverflows(parsed[0], step)
      echo $'[SimpleMulti] Selection {i + 1} needs a decimal integer and a result in range'
      return false
    endif
    values[i] = AdjustedText(text, parsed[0] + step)
  endfor
  var rows = Plan(ordered, 'replace', values)
  if empty(rows)
    return false
  endif
  ApplyRows(rows)
  return true
enddef

def Register(name: string): string
  if name ==# ''
    return '"'
  endif
  if name !~# '^[a-zA-Z0-9"*+]$' || (!has('clipboard') && name =~# '[*+]')
    echo '[SimpleMulti] Use a text register'
    return ''
  endif
  return name
enddef

# A detached snapshot for explicit clipboard actions, never a partial copy.
export def SelectionTexts(): list<string>
  var state = LiveState(bufnr())
  return empty(state) ? [] : SelectedText(FileOrder(state.items))
enddef

# A line can carry hundreds of matches. Copy it once for the whole run.
def SelectedText(ordered: list<dict<any>>): list<string>
  var rows: list<string> = []
  var lnum = 0
  var text = ''
  for item in ordered
    if item.length == 0
      return []
    endif
    if lnum != item.lnum
      lnum = item.lnum
      text = getline(lnum)
    endif
    add(rows, strpart(text, item.col - 1, item.length))
  endfor
  return rows
enddef

# Filtered lists can replace the title, context and order. Keep an
# independent source identity on each entry, including its original span.
def LocationContext(): dict<any>
  return {simplemulti: true, winid: win_getid(), bufnr: bufnr(), changedtick: b:changedtick}
enddef

def LocationData(context: dict<any>, revision: number, item: dict<any>): dict<any>
  return extendnew(context, {revision: revision, lnum: item.lnum,
    col: item.col, length: item.length})
enddef

export def Loclist(): bool
  var state = LiveState(bufnr())
  var revision = get(b:, 'simplemulti_revision', 0)
  if empty(state) || type(revision) != v:t_number || revision < 1
    echo '[SimpleMulti] No active selections'
    return false
  endif
  var ordered = FileOrder(state.items)
  var texts = SelectedText(ordered)
  if empty(texts)
    echo '[SimpleMulti] Location lists require text selections'
    return false
  endif
  var context = LocationContext()
  var rows: list<dict<any>> = []
  var selected = 1
  for i in range(len(ordered))
    var item = ordered[i]
    if item is state.items[state.primary]
      selected = i + 1
    endif
    # Like :vimgrep, end_col is the first byte after the match.
    add(rows, {bufnr: context.bufnr, lnum: item.lnum, end_lnum: item.lnum,
      col: item.col, end_col: item.col + item.length, text: texts[i],
      user_data: LocationData(context, revision, item)})
  endfor
  if setloclist(context.winid, [], ' ', {nr: '$', title: 'SimpleMulti selections',
      items: rows, idx: selected, context: context}) != 0
    echo '[SimpleMulti] Could not create a location list'
    return false
  endif
  if exists('#User#SimpleResultsChanged')
    try
      silent doautocmd <nomodeline> User SimpleResultsChanged
    catch
      # A redraw hook cannot invalidate a successfully published list.
    endtry
  endif
  return true
enddef

# The selection may have been cleared since export. Require a common
# exported revision and check the current buffer's text tick.
export def FromLoclist(): bool
  var size = get(getloclist(0, {size: 0}), 'size', 0)
  if &l:readonly || !&l:modifiable
    echo '[SimpleMulti] Return to the editable source buffer'
    return false
  endif
  if size == 0 || size > MaximumSelections()
    echo '[SimpleMulti] Empty location list or selection limit exceeded'
    return false
  endif
  var info = getloclist(0, {items: 0, idx: 0})
  var context = LocationContext()
  var revision = -1
  var ranges: list<dict<any>> = []
  for row in info.items
    var data = get(row, 'user_data', 0)
    if empty(ranges) && type(data) == v:t_dict && type(get(data, 'revision', '')) == v:t_number
      revision = data.revision
    endif
    var item = {lnum: row.lnum, col: row.col, length: row.end_col - row.col}
    if revision < 1 || type(data) != v:t_dict || row.bufnr != context.bufnr
        || !row.valid || row.vcol || !empty(row.pattern) || row.end_lnum != row.lnum
        || item.lnum < 1 || item.lnum > line('$') || item.col < 1 || item.length < 1
        || data !=# LocationData(context, revision, item)
      echo '[SimpleMulti] Expected unchanged SimpleMulti entries in their original window and buffer'
      return false
    endif
    add(ranges, item)
  endfor
  if info.idx < 1 || info.idx > len(ranges)
      || SelectedText(ranges) !=# mapnew(info.items, (_, row) => row.text)
      || !InstallRanges(ranges, ranges[info.idx - 1])
    echo '[SimpleMulti] Invalid or overlapping location list entries'
    return false
  endif
  return true
enddef

# :vimgrep stores one range per entry and the complete source line as
# text. Vimrc grep stores every submatch on a line together. Diagnostic
# text is a message, so require both the source line and its buffer tick.
def ResultSpans(row: dict<any>, text: string): list<any>
  if !row.valid || row.vcol || !empty(row.pattern) || row.end_lnum != row.lnum
      || row.col < 1 || row.end_col <= row.col || row.end_col > strlen(text) + 1
    return []
  endif
  if !has_key(row, 'user_data')
    return row.text ==# text ? [[row.col - 1, row.end_col - 1]] : []
  endif
  # Never fall back to a single native range for malformed or truncated
  # metadata. In particular, SimpleMulti exports require FromLoclist().
  var data = row.user_data
  if type(data) != v:t_dict || has_key(data, 'simplemulti')
      || type(get(data, 'truncated', false)) != v:t_bool || get(data, 'truncated', false)
      || type(get(data, 'line', 0)) != v:t_string || data.line !=# text
      || type(get(data, 'matches', 0)) != v:t_list || empty(data.matches)
    return []
  endif
  if has_key(data, 'vimrc_diagnostic')
    if type(data.vimrc_diagnostic) != v:t_bool || !data.vimrc_diagnostic
        || has_key(data, 'vimrc_grep') || type(get(data, 'tick', '')) != v:t_number
        || data.tick != b:changedtick || len(data.matches) != 1
      return []
    endif
  elseif type(get(data, 'vimrc_grep', 0)) != v:t_bool || !data.vimrc_grep
      || empty(row.text) || stridx(text, row.text) != 0
    return []
  endif
  return data.matches
enddef

# Explicitly import only rows for the current buffer. Filtering may have
# changed the title, ordering and context, so validate each retained row.
export def FromQuickfix(location: bool = false): bool
  if &l:readonly || !&l:modifiable || &l:buftype ==# 'quickfix'
    echo '[SimpleMulti] Run this command in the editable source buffer'
    return false
  endif
  var fields = {items: 0, idx: 0}
  var info = location ? getloclist(0, fields) : getqflist(fields)
  var buf = bufnr()
  var cap = MaximumSelections()
  var ranges: list<dict<any>> = []
  var preferred: dict<any> = {}
  var lnum = 0
  var text = ''
  var index = 0
  for row in info.items
    index += 1
    if row.bufnr != buf
      continue
    endif
    if row.lnum < 1 || row.lnum > line('$')
      echo $'[SimpleMulti] Invalid line number in result {index}'
      return false
    endif
    if row.lnum != lnum
      lnum = row.lnum
      text = getline(lnum)
    endif
    var spans = ResultSpans(row, text)
    if empty(spans)
      echo $'[SimpleMulti] Result {index} is stale, truncated or lacks an exact single-line range'
      return false
    endif
    if len(spans) > cap - len(ranges)
      echo '[SimpleMulti] Too many matches in this buffer. Narrow the result list'
      return false
    endif
    var first = true
    for span in spans
      if type(span) != v:t_list || len(span) != 2
          || type(span[0]) != v:t_number || type(span[1]) != v:t_number
          || span[0] < 0 || span[1] <= span[0] || span[1] > strlen(text)
          || (first && (row.col != span[0] + 1 || row.end_col != span[1] + 1))
        echo $'[SimpleMulti] Invalid byte range in result {index}'
        return false
      endif
      var item = {lnum: lnum, col: span[0] + 1, length: span[1] - span[0]}
      if first && index == info.idx
        preferred = item
      endif
      add(ranges, item)
      first = false
    endfor
  endfor
  if empty(ranges)
    echo '[SimpleMulti] No results for this buffer'
    return false
  endif
  if !InstallRanges(ranges, preferred)
    echo '[SimpleMulti] Results overlap or split a character'
    return false
  endif
  return true
enddef

const NAME_STYLES = ['snake', 'camel', 'pascal', 'kebab', 'constant']
const TRANSFORMS = ['upper', 'lower', 'swapcase', 'sort', 'reverse'] + NAME_STYLES

export def CompleteTransform(lead: string, _line: string, _pos: number): list<string>
  return filter(copy(TRANSFORMS), (_, name) => stridx(name, lead) == 0)
enddef

def SwapCase(match: list<string>): string
  var upper = toupper(match[0])
  return match[0] ==# upper ? tolower(match[0]) : upper
enddef

# Keep digits on the preceding word. An upper-case run splits before its
# last capital only when a lower-case letter follows (HTTPServer).
def StartsWord(previous: string, current: string, following: string): bool
  if current ==# 'digit'
    return false
  elseif previous ==# 'script' || current ==# 'script'
    return previous !=# current
  endif
  return current ==# 'upper'
    && (previous !=# 'upper' || following !=# toupper(following))
enddef

def NameWords(text: string): list<string>
  # Avoid allocating a Vim list of every character for ASCII identifiers.
  # Match the same two boundaries as StartsWord(): HTTP|Server, api2|URL.
  if text !~# '\m[^A-Za-z0-9_ \t-]'
    var marked = substitute(text, '\C\m\u\zs\u\ze\l', '_\0', 'g')
    marked = substitute(marked, '\C\m[a-z0-9]\zs\u', '_\0', 'g')
    return split(marked, '\m[_ \t-]\+')
  endif
  var words: list<string> = []
  var chars = split(text, '\zs')
  var first = 0
  var previous = ''
  for i in range(len(chars))
    var c = chars[i]
    if stridx("_- \t", c) >= 0
      if i > first
        add(words, join(chars[first : i - 1], ''))
      endif
      first = i + 1
      previous = ''
      continue
    endif
    var current: string
    if c !=# tolower(c)
      current = 'upper'
    elseif c !=# toupper(c)
      current = 'lower'
    elseif c =~# '\d'
      current = 'digit'
    elseif char2nr(c) >= 128 && charclass(c) > 3
      # Keep Chinese and similar runs together, separate from Latin words.
      current = 'script'
    elseif char2nr(c) >= 128 && charclass(c) == 2
      # A word character can lack a one-to-one upper-case mapping, e.g. ß.
      current = 'lower'
    else
      return []
    endif

    if i > first && StartsWord(previous, current, get(chars, i + 1, ''))
      add(words, join(chars[first : i - 1], ''))
      first = i
    endif
    previous = current
  endfor
  if first < len(chars)
    add(words, join(chars[first :], ''))
  endif
  return words
enddef

def ConvertName(text: string, kind: string): string
  # Leading underscores can be semantically significant, e.g. __init__.
  var core = trim(text, "_- \t")
  var words = NameWords(core)
  if empty(words)
    return ''
  endif
  var start = stridx(text, core)
  var converted: string
  if kind ==# 'constant'
    converted = toupper(join(words, '_'))
  elseif kind ==# 'snake' || kind ==# 'kebab'
    converted = tolower(join(words, kind ==# 'snake' ? '_' : '-'))
  else
    map(words, (i, word) => i == 0 && kind ==# 'camel' ? tolower(word)
      : toupper(strcharpart(word, 0, 1)) .. tolower(strcharpart(word, 1)))
    converted = join(words, '')
  endif
  return strpart(text, 0, start) .. converted .. strpart(text, start + strlen(core))
enddef

export def Transform(kind: string): bool
  var state = LiveState(bufnr())
  if empty(state) || !&l:modifiable || &l:readonly
    return false
  endif
  var values = SelectedText(FileOrder(state.items))
  if empty(values)
    echo '[SimpleMulti] Transform requires text selections'
    return false
  endif
  # Apply consumes values in file order. Reorder only the text so that
  # delimiters, indentation and gaps stay in place even as widths change.
  var result: list<string>
  if kind ==# 'sort'
    result = sort(copy(values))
  elseif kind ==# 'reverse'
    result = reverse(copy(values))
  elseif kind ==# 'upper'
    result = mapnew(values, (_, text) => toupper(text))
  elseif kind ==# 'lower'
    result = mapnew(values, (_, text) => tolower(text))
  elseif kind ==# 'swapcase'
    result = mapnew(values, (_, text) => substitute(text, '\m.', SwapCase, 'g'))
  elseif index(NAME_STYLES, kind) >= 0
    # A symbol search often selects the same identifier hundreds of times.
    # Validate all distinct names before the first buffer change.
    var converted: dict<string> = {}
    for text in values
      if !has_key(converted, text)
        var name = ConvertName(text, kind)
        if empty(name)
          echo '[SimpleMulti] Select names with words separated by spaces, tabs, underscores or hyphens'
          return false
        endif
        converted[text] = name
      endif
      add(result, converted[text])
    endfor
  else
    echo '[SimpleMulti] Choose ' .. join(TRANSFORMS, ', ')
    return false
  endif
  if result ==# values
    return false
  endif
  Apply(state, 'replace', result)
  return true
enddef

export def Yank(name: string = '')
  if name ==# '+' && !has('clipboard_working') && exists('*simpleclipboard#CopySelections')
    simpleclipboard#CopySelections()
    return
  endif
  var reg = Register(name)
  if reg ==# '' || empty(ActionState().items)
    return
  endif
  var rows = SelectionTexts()
  if empty(rows)
    echo '[SimpleMulti] A cursor has no text to yank'
    return
  endif
  setreg(reg, rows, 'V')
enddef

def PasteRows(state: dict<any>, rows: list<string>)
  if empty(rows) || rows == [''] || (len(rows) != 1 && len(rows) != len(state.items))
      || match(rows, '\n') >= 0
    echo $'[SimpleMulti] Expected one line or {len(state.items)} lines'
    return
  endif
  Apply(state, 'replace', rows)
enddef

def ClipboardReady(request: dict<any>, ok: bool, text: string)
  if request.id != s_paste_id || win_getid() != request.win || bufnr() != request.buf
      || b:changedtick != request.tick || getcurpos()[1 : 2] != request.pos
      || !&l:modifiable || &l:readonly || getcmdtype() !=# ''
      || index(['n', 'c', 'ce', 'cv'], mode(1)) < 0
      || get(b:, 'simplemulti_state', {}) isnot request.state
    return
  endif
  s_paste_id += 1
  if !ok
    echo '[SimpleMulti] Clipboard read failed. Check :SimpleCopyStatus'
    return
  endif
  # A trailing line terminator is not another selection. Preserve internal
  # empty lines, spaces and UTF-8 bytes when distributing a multi-line paste.
  var rows = split(text, '\r\?\n\|\r', true)
  if !empty(rows) && rows[-1] ==# ''
    remove(rows, -1)
  endif
  PasteRows(request.state, rows)
enddef

export def Paste(name: string = '')
  s_paste_id += 1
  var state = ActionState()
  if empty(state.items) || !&l:modifiable || &l:readonly
    return
  endif
  if (name ==# '+' || name ==# '*') && !has('clipboard_working') && exists('*simpleclipboard#PasteText')
    var request = {id: s_paste_id, win: win_getid(), buf: bufnr(), tick: b:changedtick,
      pos: getcurpos()[1 : 2], state: state}
    simpleclipboard#PasteText((ok, text) => ClipboardReady(request, ok, text),
      name ==# '+' ? 'clipboard' : 'primary')
    return
  endif
  var reg = Register(name)
  if reg !=# ''
    PasteRows(state, getreg(reg, true, true))
  endif
enddef

# Preserve the actual text of each selection, including heterogeneous
# provider ranges and empty vertical cursors. Both sides share one edit.
export def Surround(left: string, right: string): bool
  var state = ActionState()
  if empty(state.items) || !&l:modifiable || &l:readonly
      || left ==# '' || right ==# '' || left =~# '[\r\n]' || right =~# '[\r\n]'
    return false
  endif
  var tick = b:changedtick
  Apply(state, 'surround', [left, right])
  return b:changedtick != tick
enddef

export def Edit(kind: string, argument: string)
  var state = ActionState()
  if !&l:modifiable || &l:readonly || empty(state.items)
      || index(['replace', 'insert', 'append', 'delete'], kind) < 0
    return
  endif
  var value = argument
  if empty(value) && kind !=# 'delete'
    # input() runs timers while waiting. A reload, buffer switch or selection
    # reset during the prompt must not apply the old byte ranges to new text.
    var origin = bufnr()
    var tick = b:changedtick
    var selected = deepcopy(state.items)
    value = simplemulti#preview#Prompt(kind, state, selected, Plan)
    # input() returns an empty string for Escape as well as an empty answer.
    # Neither is permission to replace every selection with nothing. Keep the
    # session intact so the user can retry; Delete is the explicit erase path.
    if empty(value)
      return
    endif
    if bufnr() != origin
      return
    endif
    var current = ActionState()
    if current isnot state || b:changedtick != tick
        || current.items != selected || !&l:modifiable || &l:readonly
      return
    endif
  endif
  if stridx(value, "\n") >= 0
    echo '[SimpleMulti] Use single-line text'
    return
  endif
  Apply(state, kind, [value])
enddef

export def Clear()
  var retired_properties = false
  if exists('b:simplemulti_state')
    var previous = State()
    if previous.changedtick != b:changedtick
      ForgetHistory(bufnr())
    elseif !empty(previous.items)
      Remember()
    endif
    retired_properties = !empty(previous.items) || previous.painted[0] > 0
    b:simplemulti_state = EmptyState()
  endif
  # Buffer variables are not part of the undo tree, but text properties are.
  # Remember the undo sequence whose properties we are retiring so that an
  # undo to an older state can remove them again without paying a whole-buffer
  # property sweep after every unrelated edit for the rest of the session.
  if retired_properties
    b:simplemulti_retired_seq = get(undotree(), 'seq_cur', 0)
  endif
  # Dropping the cached scan here is not what keeps it correct -- the bufnr,
  # word and changedtick in its key do that -- it just stops a finished session
  # from holding its thousand-item list until the next word is picked.
  s_cache = {}
  # The one sweep that stays whole-buffer.  Refresh() only clears the range it
  # painted, so this is where a property that outlived its bookkeeping goes.
  prop_remove({type: 'SimpleMultiSelection', all: true}, 1, line('$'))
  prop_remove({type: 'SimpleMultiPrimary', all: true}, 1, line('$'))
  if retired_properties
    Changed()
  endif
  redraw
enddef

export def Invalidate()
  if s_applying || !exists('b:simplemulti_state')
    return
  endif
  var state = State()
  if state.changedtick == b:changedtick
    return
  endif
  ForgetHistory(bufnr())
  if !empty(state.items)
    Clear()
    return
  endif

  # Clear() deliberately forgets the selection state.  Undo may nevertheless
  # restore the corresponding text properties from an older undo entry.  The
  # sequence fence identifies precisely those older states; ordinary edits on
  # top of the cleared state take the cheap path and only advance changedtick.
  state.changedtick = b:changedtick
  var retired_seq = get(b:, 'simplemulti_retired_seq', -1)
  if type(retired_seq) == v:t_number
      && retired_seq >= 0
      && get(undotree(), 'seq_cur', retired_seq) < retired_seq
    prop_remove({type: 'SimpleMultiSelection', all: true}, 1, line('$'))
    prop_remove({type: 'SimpleMultiPrimary', all: true}, 1, line('$'))
    state.painted = [0, 0]
    state.painted_tick = b:changedtick
    redraw
  endif
enddef

export def GetState(): dict<any>
  return deepcopy(State())
enddef

export def OnWipe(buf: number)
  ForgetHistory(buf)
  if get(s_cache, 'bufnr', -1) == buf
    s_cache = {}
  endif
enddef

export def Health()
  var state = State()
  echomsg 'SimpleMulti health'
  echomsg $'  textprop: {has("textprop") ? "yes" : "no"}'
  echomsg $'  selections: {len(state.items)}'
  echomsg $'  cap: {MaximumSelections()}'
enddef
