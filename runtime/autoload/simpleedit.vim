vim9script

var s_unicode: dict<string> = {}
var s_unicode_keys: list<string> = []

# Longest token in the bundled Julia table, measured in bytes (including the
# leading backslash). The Unicode regression checks all generated keys so a
# table refresh cannot silently leave a longer key unrecognized. A constant
# keeps plain Tab from loading the table just to discover its key length.
const UNICODE_TAB_MAX_BYTES = 43

export def Setup()
  if empty(prop_type_get('SimpleEditYank'))
    prop_type_add('SimpleEditYank', {highlight: 'SimpleEditYank', combine: true})
  endif
enddef

def RemoveYank(buf: number)
  # A timer may outlive an unloaded (but still existing) buffer.  Text
  # properties cannot be inspected in that state, and unloading has already
  # discarded the visible highlight anyway.
  if !bufloaded(buf)
    return
  endif
  var info = getbufinfo(buf)
  if empty(info)
    return
  endif
  prop_remove({type: 'SimpleEditYank', bufnr: buf, all: true}, 1, info[0].linecount)
enddef

export def ClearYank(buf: number)
  if !bufexists(buf)
    return
  endif
  # Stop the owner before clearing its id.  HighlightYank() calls this before
  # every new yank; clearing the id first used to orphan the previous timer,
  # which then fired during the new highlight and removed it early.
  var timer = getbufvar(buf, 'simpleedit_yank_timer', -1)
  if type(timer) == v:t_number && timer >= 0
    # Text properties are undoable, buffer variables are not.  Fence the undo
    # sequence whose highlight is being retired so the TextChanged hook below
    # can distinguish a real undo from ordinary typing without sweeping the
    # whole buffer on every change.
    var retired_seq = buf == bufnr()
      ? get(undotree(), 'seq_cur', 0)
      : getbufvar(buf, 'simpleedit_yank_owner_seq', -1)
    if type(retired_seq) == v:t_number && retired_seq >= 0
      setbufvar(buf, 'simpleedit_yank_retired_seq', retired_seq)
    endif
  endif
  setbufvar(buf, 'simpleedit_yank_timer', -1)
  setbufvar(buf, 'simpleedit_yank_owner_seq', -1)
  if type(timer) == v:t_number && timer >= 0
    timer_stop(timer)
  endif
  RemoveYank(buf)
enddef

# Text properties participate in Vim's undo history, while the timer id in a
# buffer variable does not.  A highlight that has already expired can
# therefore come back when the text edit made while it was visible is undone.
# TextChanged runs for that undo; if no timer still owns the highlight, remove
# any property the undo state restored.  Live highlights keep their original
# duration and are allowed to follow ordinary edits until the timer fires.
export def PruneExpiredYank(buf: number)
  if !bufexists(buf) || buf != bufnr()
    return
  endif
  var timer = getbufvar(buf, 'simpleedit_yank_timer', -1)
  if type(timer) == v:t_number && timer >= 0
    # Remember edits made while the live property is present.  The timer may
    # later fire while another buffer is current, where undotree() cannot
    # inspect this buffer directly.
    setbufvar(buf, 'simpleedit_yank_owner_seq',
      get(undotree(), 'seq_cur', 0))
    return
  endif
  var retired_seq = getbufvar(buf, 'simpleedit_yank_retired_seq', -1)
  if type(retired_seq) == v:t_number && retired_seq >= 0
      && get(undotree(), 'seq_cur', retired_seq) < retired_seq
    RemoveYank(buf)
  endif
enddef

def OnYankTimeout(buf: number, timer: number)
  # A stopped timer should not run, but the id check also makes a late callback
  # harmless if Vim had already queued it when a newer yank replaced it.
  if !bufexists(buf) || getbufvar(buf, 'simpleedit_yank_timer', -1) != timer
    return
  endif
  var retired_seq = buf == bufnr()
    ? get(undotree(), 'seq_cur', 0)
    : getbufvar(buf, 'simpleedit_yank_owner_seq', -1)
  if type(retired_seq) == v:t_number && retired_seq >= 0
    setbufvar(buf, 'simpleedit_yank_retired_seq', retired_seq)
  endif
  setbufvar(buf, 'simpleedit_yank_timer', -1)
  setbufvar(buf, 'simpleedit_yank_owner_seq', -1)
  RemoveYank(buf)
enddef

# One prop_add() per line, deliberately, rather than the batched
# prop_add_list(): a linewise yank leaves '] in column v:maxcol, prop_add()
# clamps a `length` that large to the end of the line, and prop_add_list()
# rejects the equivalent end-col of v:maxcol + 1 with E474 -- another throw out
# of TextYankPost, the failure the clamp in HighlightYank() below exists to
# prevent.  Batching was measured before it was rejected: 0.7 ms off the 17.5 ms
# a 20000-line linewise yank spends here, 4%, which does not buy that.
def AddYankLine(buf: number, lnum: number, col: number, length: number)
  if length <= 0
    return
  endif
  prop_add(lnum, max([1, col]), {
    type: 'SimpleEditYank',
    length: length,
    bufnr: buf,
  })
enddef

# Highlight the bytes whose displayed cells intersect one row of a blockwise
# yank.  A block is measured in virtual columns, not byte columns: the two end
# marks can sit on different lines with different tabs or multibyte characters,
# so subtracting their byte columns made the width of one endpoint leak onto
# every row.  A text property cannot colour half a tab or wide character; it
# colours that whole character, which is the closest faithful representation.
def AddYankBlockLine(buf: number, lnum: number, left: number, right: number)
  var text = getbufline(buf, lnum)[0]
  if empty(text) || left >= virtcol([lnum, '$'])
    return
  endif
  var start_col = virtcol2col(0, lnum, left)
  var end_col = virtcol2col(0, lnum, right)
  if start_col <= 0 || end_col < start_col
    return
  endif
  # Include combining marks / variation selectors attached to the final base
  # character.  They occupy the same cell and were part of the block yank, but
  # byte-counting only the base left most of the grapheme unhighlighted.
  var end_char = strcharpart(strpart(text, end_col - 1), 0, 1, true)
  AddYankLine(buf, lnum, start_col,
    end_col - start_col + max([1, strlen(end_char)]))
enddef

# Outside TextYankPost a characterwise mark can point at the first byte of
# the final character. Properties use byte lengths, so extend
# that endpoint through the character and any attached composing marks.
# Keep stale endpoints past EOL clamped to the surviving text.
def YankEndColumn(text: string, col: number): number
  if col <= 0
    return 0
  endif
  if col > strlen(text)
    return strlen(text)
  endif
  var tail = strcharpart(strpart(text, col - 1), 0, 1, true)
  return min([strlen(text), col - 1 + strlen(tail)])
enddef

def YankEnabled(): bool
  var configured: any = get(g:, 'simpleedit_yank_highlight', 1)
  if type(configured) == v:t_bool
    return configured
  endif
  return type(configured) == v:t_number ? configured != 0 : true
enddef

def YankDuration(): number
  var configured: any = get(g:, 'simpleedit_yank_duration', 220)
  return type(configured) == v:t_number && configured > 0 ? configured : 220
enddef

def UnicodeFiletypes(): list<string>
  var configured: any = get(g:, 'simpleedit_unicode_filetypes', ['julia'])
  if type(configured) != v:t_list
    return ['julia']
  endif
  var filetypes: list<string> = []
  for value in configured
    if type(value) == v:t_string
      add(filetypes, tolower(value))
    endif
  endfor
  return filetypes
enddef

export def HighlightYank()
  if !YankEnabled()
    return
  endif
  # 'clipboard' autoselect copies the Visual area into "* every time the
  # selection changes and fires TextYankPost for it, but that copy never moves
  # '[ and '].  Highlighting their stale range flashed whatever the previous
  # operator had touched -- the whole buffer right after a file is read, where
  # they span the first line to the last -- on every mouse double/triple click
  # and every v/V selection.  An operator has left Visual mode by the time its
  # TextYankPost fires, so an event that arrives inside it is never one whose
  # marks describe the text.
  if mode() =~# "^[vVsS\<C-v>\<C-s>]"
    return
  endif
  Setup()
  var buf = bufnr()
  ClearYank(buf)
  var first = getpos("'[")
  var last = getpos("']")
  if first[1] <= 0 || last[1] < first[1]
    return
  endif
  # The '[ and '] marks outlive the lines they point at.  A yank whose range is
  # shortened before this autocmd runs -- another TextYankPost handler deleting
  # lines, an undo, a yank in a buffer a plugin is rewriting -- leaves '] past
  # line('$'), getbufline() returns an empty list for those lines, and indexing
  # it threw E684 from inside TextYankPost.  That abort also skipped the timer
  # below, so the properties added before the throw were never cleared and the
  # highlight stayed on screen until the next yank.  Clamp to the lines that
  # still exist, and give up when even '[ is gone: range() tolerates a start
  # exactly one past its end -- range(2, 1) is [] -- but raises E727 once the
  # start is further out than that, so clamping last_lnum on its own would have
  # swapped E684 for E727 whenever '[ landed two or more lines past the end.
  var last_lnum = min([last[1], line('$')])
  if first[1] > last_lnum
    return
  endif
  var regtype = get(v:event, 'regtype', '')
  # For an exclusive motion like yl, '] can mark the next character. For
  # inclusive motions it can point inside a multibyte character. The event
  # carries the exact copied bytes for either convention.
  var contents = get(v:event, 'regcontents', [])
  var end_bytes = regtype ==# 'v' && len(contents) == last[1] - first[1] + 1
    ? strlen(contents[-1]) : -1
  var texts = getbufline(buf, first[1], last_lnum)
  for index in range(len(texts))
    var lnum = first[1] + index
    var text = texts[index]
    if regtype =~# '\m^V'
      var linelen = strlen(text)
      AddYankLine(buf, lnum, 1, linelen > 0 ? linelen : 0)
    elseif strpart(regtype, 0, 1) ==# "\<C-V>"
      # A blockwise yank is a rectangle.  Treating it as a multi-line
      # characterwise yank highlighted from the opening corner to end-of-line
      # on every line except the last often coloured most of the screen rather
      # than what was copied.  Convert its screen-cell width on each row; byte
      # columns from the two endpoint lines are not interchangeable.
      var width = str2nr(strpart(regtype, 1))
      var left = min([virtcol("'["), virtcol("']")])
      if width <= 0
        width = abs(virtcol("']") - virtcol("'[")) + 1
      endif
      AddYankBlockLine(buf, lnum, left, left + width - 1)
    elseif first[1] == last[1]
      var last_col = end_bytes >= 0 ? min([strlen(text), first[2] - 1 + end_bytes])
        : YankEndColumn(text, last[2])
      AddYankLine(buf, lnum, first[2], max([0, last_col - first[2] + 1]))
    elseif lnum == first[1]
      AddYankLine(buf, lnum, first[2], max([0, strlen(text) - first[2] + 1]))
    elseif lnum == last[1]
      var last_col = end_bytes >= 0 ? min([strlen(text), end_bytes]) : YankEndColumn(text, last[2])
      AddYankLine(buf, lnum, 1, last_col)
    else
      AddYankLine(buf, lnum, 1, max([1, strlen(text)]))
    endif
  endfor
  var timer = timer_start(YankDuration(), (expired) => OnYankTimeout(buf, expired))
  setbufvar(buf, 'simpleedit_yank_timer', timer)
  if timer < 0
    setbufvar(buf, 'simpleedit_yank_owner_seq', -1)
    RemoveYank(buf)
    return
  endif
  setbufvar(buf, 'simpleedit_yank_owner_seq',
    get(undotree(), 'seq_cur', 0))
enddef

def UnicodeTable(): dict<string>
  if empty(s_unicode)
    var loaded = simpleedit#julia_symbols#Get()
    if type(loaded) == v:t_dict
      s_unicode = loaded
    endif
  endif
  return s_unicode
enddef

export def UnicodeTab(): string
  # Replace-mode <BS> restores overwritten source text, unlike Insert-mode
  # deletion. Erasing the token this way then inserting a symbol would restore
  # unrelated old characters and overwrite only the first one. Let the caller
  # use its ordinary fallback instead, without changing the text ourselves.
  if strpart(mode(1), 0, 1) ==# 'R'
    return ''
  endif
  # Expansion erases the token through <BS> before inserting its replacement.
  # If Vim refuses those keys at the insert-start boundary, returning the
  # symbol would append it to the unchanged (or partially erased) token.
  # Expression mappings cannot reliably inspect that boundary. Decline the
  # expansion unless the user's backspace policy permits crossing it.
  var bs = &backspace
  if bs !=# '2' && bs !=# '3'
      && index(split(bs, ','), 'start') < 0
      && index(split(bs, ','), 'nostop') < 0
    return ''
  endif
  if index(UnicodeFiletypes(), tolower(&l:filetype)) < 0
    return ''
  endif
  var byte_col = col('.') - 1
  var start = max([0, byte_col - UNICODE_TAB_MAX_BYTES])
  # The complete lookup key must start with an ASCII backslash inside this
  # slice. A cut before it (even inside a preceding UTF-8 character) cannot
  # change the candidate; a run too long for the table cannot be converted.
  var tail = strpart(getline('.'), start, byte_col - start)
  var token = matchstr(tail, '\m\\\%(:[^[:space:]\\]*:\|[^[:space:]\\]*\)$')
  if empty(token)
    return ''
  endif
  var replacement = get(UnicodeTable(), token, '')
  if empty(replacement)
    return ''
  endif
  return repeat("\<BS>", strlen(token)) .. replacement
enddef

# The table's keys in byte order, sorted once.  sort() without {how} compares
# with strcmp() and ignores 'ignorecase', so every key sharing a prefix lands in
# one contiguous run -- which is what lets UnicodeComplete() stop early instead
# of reading all 3755 entries.
def UnicodeKeys(): list<string>
  if empty(s_unicode_keys)
    s_unicode_keys = sort(keys(UnicodeTable()))
  endif
  return s_unicode_keys
enddef

# The active selections can change while a picker is open, even when
# neither the source cursor nor b:changedtick moves.
def SelectionRevision(): number
  if !exists('*simplemulti#SelectionSnapshot') || !exists('*simplemulti#Edit')
    return -1
  endif
  return get(simplemulti#SelectionSnapshot(), 'revision', -1)
enddef

# Accept a whole sequence atomically, including combining marks and joined
# emoji. Control characters cannot safely become part of a Vim buffer line.
def Codepoints(query: string): string
  var chars: list<string> = []
  for token in split(query)
    if token !~? '\m^U+\x\{4,6}$'
      return ''
    endif
    var point = str2nr(strpart(token, 2), 16)
    if point < 0x20 || (point >= 0x7f && point <= 0x9f)
        || (point >= 0xd800 && point <= 0xdfff) || point > 0x10ffff
      return ''
    endif
    add(chars, nr2char(point, true))
  endfor
  return join(chars, '')
enddef

# Show exactly the character and composing marks that Vim sees at the
# cursor. The code point sequence can go straight back into the command.
export def UnicodeInfo(): string
  var symbol = matchstr(getline('.'), '\m.', col('.') - 1)
  if empty(symbol)
    return '[SimpleEdit] No character under the cursor'
  endif
  var points = mapnew(str2list(symbol, true), (_, point) => printf('U+%04X', point))
  var table = UnicodeTable()
  var names = filter(copy(UnicodeKeys()), (_, key) => table[key] ==# symbol)
  return strtrans(symbol) .. '  ' .. join(points, ' ')
    .. (empty(names) ? '' : '  ' .. join(names, ' '))
enddef

def InsertSymbol(origin: list<number>, revision: number, symbol: string)
  if !&l:modifiable || &l:readonly
      || origin != [win_getid(), bufnr(), b:changedtick, line('.'), col('.')]
      || (revision >= 0 && SelectionRevision() != revision)
    echo '[SimpleEdit] Unicode insertion cancelled, editing context changed'
    return
  endif
  if !empty(symbol)
    if revision >= 0
      simplemulti#Edit('replace', symbol)
      return
    endif
    var text = getline('.')
    var at = col('.') - 1
    setline('.', strpart(text, 0, at) .. symbol .. strpart(text, at))
    cursor(line('.'), at + 1)
  endif
enddef

export def Unicode(query: string = '', multi: bool = false)
  var revision = multi ? SelectionRevision() : -1
  if multi && revision < 0
    echo '[SimpleEdit] Start a SimpleMulti selection first'
    return
  endif
  var origin = [win_getid(), bufnr(), b:changedtick, line('.'), col('.')]
  if strpart(query, 0, 2) ==? 'U+'
    var symbol = Codepoints(query)
    if empty(symbol)
      echo '[SimpleEdit] Use U+ followed by 4 to 6 hexadecimal digits per non-control code point'
      return
    endif
    InsertSymbol(origin, revision, symbol)
    return
  endif
  var token = strpart(query, 0, 1) ==# '\' ? query : '\' .. query
  var table = UnicodeTable()
  if has_key(table, token)
    InsertSymbol(origin, revision, table[token])
  elseif exists(':SimpleFinderFiles') == 2 || exists('*simplefinder#Pick')
    var rows: list<dict<any>> = []
    for key in UnicodeKeys()
      add(rows, {display: key .. '  ' .. table[key], token: key, aliases: [key, strpart(key, 1)]})
    endfor
    var title = multi ? 'Unicode for selections' : 'Unicode'
    simplefinder#Pick({title: title, items: rows, query: query, exact_key: 'aliases',
      Accept: (row, _mode) => InsertSymbol(origin, revision, get(table, row.token, ''))})
  else
    echo '[SimpleEdit] Supply an exact Unicode name or install SimpleFinder'
  endif
enddef

# Command-line completion and completefunc share the same case-sensitive
# binary search. Cap broad prefixes without copying the entire table.
def MatchingKeys(base: string): list<string>
  var sorted_keys = UnicodeKeys()
  var lo = 0
  var hi = len(sorted_keys)
  while lo < hi
    var mid = (lo + hi) / 2
    if sorted_keys[mid] <# base
      lo = mid + 1
    else
      hi = mid
    endif
  endwhile
  var matches: list<string> = []
  while lo < len(sorted_keys) && len(matches) < 100
    var key = sorted_keys[lo]
    if stridx(key, base) != 0
      break
    endif
    add(matches, key)
    lo += 1
  endwhile
  return matches
enddef

# Preserve the spelling the user started with. The Ex command needs just
# the token, while completefunc callers expect the annotated symbol too.
export def CompleteUnicodeName(lead: string, _line: string, _pos: number): list<string>
  if strpart(lead, 0, 1) ==# '\'
    return MatchingKeys(lead)
  endif
  return map(MatchingKeys('\' .. lead), (_, key) => strpart(key, 1))
enddef

export def UnicodeComplete(findstart: number, base: string): any
  if findstart
    var before = strpart(getline('.'), 0, col('.') - 1)
    return max([0, match(before, '\m\\[^[:space:]\\]*$')])
  endif
  var table = UnicodeTable()
  return map(MatchingKeys(base), (_, key) => key .. ' ' .. table[key])
enddef

export def Health()
  Setup()
  echomsg 'SimpleEdit health'
  echomsg $'  yank highlight: {YankEnabled() ? "enabled" : "disabled"}'
  echomsg $'  text properties: {has("textprop") ? "yes" : "no"}'
  echomsg $'  Unicode symbols: {len(UnicodeTable())}'
enddef
