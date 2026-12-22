vim9script

const PAIRS = {'(': ')', '[': ']', '{': '}', '"': '"', "'": "'", '`': '`'}
const REVERSE = {')': '(', ']': '[', '}': '{'}

# The key each default mapping goes on and the <Plug> target it goes through.
# It lives here, not in plugin/simplepairs.vim, so that the guard that installs
# these and the health check that reports on them read the same eleven rows: a
# health check carrying its own copy of the table can only ever agree with
# itself.
export const DEFAULT_MAPPINGS = [
  ['(', '<Plug>(simplepairs-open-paren)'],
  ['[', '<Plug>(simplepairs-open-bracket)'],
  ['{', '<Plug>(simplepairs-open-brace)'],
  ['"', '<Plug>(simplepairs-open-double-quote)'],
  ["'", '<Plug>(simplepairs-open-single-quote)'],
  ['`', '<Plug>(simplepairs-open-backtick)'],
  [')', '<Plug>(simplepairs-close-paren)'],
  [']', '<Plug>(simplepairs-close-bracket)'],
  ['}', '<Plug>(simplepairs-close-brace)'],
  ['<BS>', '<Plug>(simplepairs-backspace)'],
  ['<CR>', '<Plug>(simplepairs-enter)'],
]

const DISABLED_FILETYPE_FALLBACK = [
  'help', 'qf', 'terminal', 'simpletree', 'simpleminimap', 'simpleplug',
]

def Flagged(value: any, fallback: bool = false): bool
  if type(value) == v:t_bool
    return value
  endif
  if type(value) == v:t_number
    return value != 0
  endif
  return fallback
enddef

def FiletypeHits(item: string): bool
  if empty(item)
    return false
  endif
  if item ==? &l:filetype
    return true
  endif
  for part in split(&l:filetype, '\m\.')
    if part ==? item
      return true
    endif
  endfor
  return false
enddef

def FiletypeDisabled(value: any): bool
  if type(value) != v:t_list
    return FiletypeHitsList(DISABLED_FILETYPE_FALLBACK)
  endif
  var valid = 0
  for item in value
    if type(item) != v:t_string || empty(item)
      continue
    endif
    valid += 1
    if FiletypeHits(item)
      return true
    endif
  endfor
  if valid == 0 && !empty(value)
    return FiletypeHitsList(DISABLED_FILETYPE_FALLBACK)
  endif
  return false
enddef

def FiletypeHitsList(items: list<string>): bool
  for item in items
    if FiletypeHits(item)
      return true
    endif
  endfor
  return false
enddef

# Insert mappings also run in Replace and Virtual Replace mode.  Expanding a
# pair there overwrites an extra source character; paired backspace bypasses
# Vim's replace stack and can delete text instead of restoring it.
def Replacing(): bool
  return strpart(mode(1), 0, 1) ==# 'R'
enddef

def Disabled(): bool
  return Replacing() || Flagged(get(b:, 'simplepairs_disable', 0))
    || FiletypeDisabled(get(g:, 'simplepairs_disabled_filetypes', []))
    || !&l:modifiable || &l:readonly || &l:paste
enddef

def DisableReason(): string
  if Replacing()
    return 'replace mode'
  endif
  if Flagged(get(b:, 'simplepairs_disable', 0))
    return 'buffer toggle'
  endif
  if FiletypeDisabled(get(g:, 'simplepairs_disabled_filetypes', []))
    return 'filetype'
  endif
  if !&l:modifiable
    return 'nomodifiable'
  endif
  if &l:readonly
    return 'readonly'
  endif
  if &l:paste
    return 'paste'
  endif
  return ''
enddef

# These are explicit surrounds only. Angle brackets, for example, should
# never turn an ordinary comparison into a pair in Insert mode.
const SURROUNDS = extendnew(PAIRS, {'<': '>', '（': '）', '【': '】', '《': '》',
  '「': '」', '『': '』', '“': '”', '‘': '’'})

def ReadPair(argument: string): list<string>
  var key = argument
  if key ==# ''
    try
      echo '[SimplePairs] Surround with…'
      key = getcharstr()
    catch /^Vim:Interrupt$/
      return []
    finally
      echo ''
    endtry
  endif
  for [left, right] in items(SURROUNDS)
    if key ==# left || key ==# right || key ==# left .. right
      return [left, right]
    endif
  endfor
  if key !=# "\<Esc>" && key !=# "\<C-c>"
    echo '[SimplePairs] Choose a bracket or quote'
  endif
  return []
enddef

def WrapWord(pair: list<string>)
  var word = expand('<cword>')
  if word !~# '^\k\+$'
    return
  endif
  var text = getline('.')
  var hit = matchstrpos(text, '\C\V\<' .. escape(word, '\') .. '\>',
    max([0, col('.') - strlen(word)]), 1)
  # <cword> can refer to the next word when the cursor is on whitespace.
  if hit[1] >= 0 && hit[1] < col('.') && col('.') <= hit[2]
    setline('.', strpart(text, 0, hit[1]) .. pair[0] .. word .. pair[1] .. strpart(text, hit[2]))
    cursor(line('.'), hit[1] + strlen(pair[0]) + 1)
  endif
enddef

def WrapBlock(pair: list<string>, a: list<number>, bpos: list<number>)
  var a_cols = virtcol(a[1 : 2], true)
  var b_cols = virtcol(bpos[1 : 2], true)
  var left = min([a_cols[0], b_cols[0]])
  var right = max([a_cols[1], b_cols[1]])
  if &selection ==# 'exclusive' && a_cols[0] != b_cols[0]
    right = max([a_cols[0], b_cols[0]]) - 1
  endif
  # Work in display cells, then round the edges out to whole glyphs. Do not
  # pad a short line or replace a tab with spaces to manufacture a rectangle.
  var joined = false
  for lnum in range(a[1], bpos[1])
    if left >= virtcol([lnum, '$'])
      continue
    endif
    var text = getline(lnum)
    var start = virtcol2col(0, lnum, left) - 1
    var stop = virtcol2col(0, lnum, right) - 1
    if start < 0 || stop < start
      continue
    endif
    stop += strlen(matchstr(text, '\m.', stop))
    if joined
      undojoin
    endif
    setline(lnum, strpart(text, 0, start) .. pair[0]
      .. strpart(text, start, stop - start) .. pair[1] .. strpart(text, stop))
    joined = true
  endfor
enddef

def WrapRegion(pair: list<string>, first: number, last: number, live: bool)
  var a = getpos(live ? 'v' : "'<")
  var bpos = getpos(live ? '.' : "'>")
  var kind = live ? mode() : visualmode()
  if a[1] > bpos[1] || (a[1] == bpos[1] && a[2] > bpos[2])
    [a, bpos] = [bpos, a]
  endif
  if !live && (a[1] != first || bpos[1] != last || kind ==# '')
    a = [0, first, 1, 0]
    bpos = [0, last, 1, 0]
    kind = 'V'
  endif
  if a[1] < 1 || bpos[1] > line('$')
    return
  endif
  if live
    execute "normal! \<Esc>"
  endif
  if kind ==# "\<C-v>"
    WrapBlock(pair, a, bpos)
    return
  endif
  var head = getline(a[1])
  var tail = getline(bpos[1])
  var start = kind ==# 'V' ? strlen(matchstr(head, '\m^\s*')) : min([strlen(head), a[2] - 1])
  var stop = kind ==# 'V' ? strlen(tail) : min([strlen(tail), bpos[2] - 1])
  if stop < strlen(tail) && (&selection !=# 'exclusive' || a[1 : 2] == bpos[1 : 2])
    stop += strlen(matchstr(tail, '\m.', stop))
  endif
  if start < 0 || stop < 0
    return
  endif
  if a[1] == bpos[1]
    setline(a[1], strpart(head, 0, start) .. pair[0] .. strpart(head, start, stop - start)
      .. pair[1] .. strpart(head, stop))
  else
    setline(a[1], strpart(head, 0, start) .. pair[0] .. strpart(head, start))
    undojoin
    setline(bpos[1], strpart(tail, 0, stop) .. pair[1] .. strpart(tail, stop))
  endif
  cursor(a[1], start + strlen(pair[0]) + 1)
enddef

# Wrap each line's content independently. Keep tabs, trailing spaces and
# empty lines unchanged. Validate sparse provider rows before writing.
def WrapLines(pair: list<string>, rows: list<number>)
  var previous = 0
  for lnum in rows
    if lnum <= previous || lnum > line('$')
      return
    endif
    previous = lnum
  endfor
  var joined = false
  for lnum in rows
    var text = getline(lnum)
    var content = trim(text, " \t")
    if empty(content)
      continue
    endif
    var start = stridx(text, content)
    if joined
      undojoin
    endif
    setline(lnum, strpart(text, 0, start) .. pair[0] .. content
      .. pair[1] .. strpart(text, start + strlen(content)))
    joined = true
  endfor
enddef

def SelectionState(): dict<any>
  if !exists('*simplemulti#Surround') || empty(simplemulti#Summary())
    return {}
  endif
  # Older SimpleMulti releases only supplied a detached item list.
  return exists('*simplemulti#SelectionSnapshot') ? simplemulti#SelectionSnapshot()
    : {items: simplemulti#GetState().items}
enddef

export def Surround(argument: string = '', first: number = 0, last: number = 0,
    each: bool = false)
  if Disabled()
    return
  endif
  var live = index(['v', 'V', "\<C-v>"], mode()) >= 0
  var origin = [win_getid(), bufnr(), b:changedtick, line('.'), col('.')]
  # A cleared and recreated session can have identical ranges.
  var check_multi = !live && first == 0
  var before = check_multi ? SelectionState() : {}
  var multi = !empty(before)
  var pair = ReadPair(argument)
  if empty(pair) || origin != [win_getid(), bufnr(), b:changedtick, line('.'), col('.')]
      || Disabled()
    return
  endif
  if check_multi && before != SelectionState()
    return
  endif
  if each
    if multi
      if !exists('*simplemulti#SelectionLines')
        echo '[SimplePairs] Update SimpleMulti to wrap selected lines'
        return
      endif
      WrapLines(pair, simplemulti#SelectionLines())
      if exists('*simplemulti#Invalidate')
        simplemulti#Invalidate()
      endif
    elseif live
      var anchor = line('v')
      var current = line('.')
      execute "normal! \<Esc>"
      WrapLines(pair, range(min([anchor, current]), max([anchor, current])))
    else
      WrapLines(pair, first > 0 ? range(first, last) : [line('.')])
    endif
  elseif live || first > 0
    WrapRegion(pair, first, last, live)
  elseif multi
    simplemulti#Surround(pair[0], pair[1])
  else
    WrapWord(pair)
  endif
enddef

# Everything Open() decides about the text behind the cursor, it decides from
# the last few characters of it, so it works from a bounded tail and never from
# the whole prefix.  Four separate costs grew with the length of that prefix,
# and every mapping here is <expr>, so every one of them was paid before the
# typed character reached the screen.  `before =~# '\k$'` made the regex engine
# walk the entire prefix to reach a match that can only ever be at the end;
# Escaped() walked every backslash of a run; and passing the prefix to a :def
# copies it, because Vim9 copies string arguments.  The old Around() helper
# also materialized both halves of the line for every call.  On a 128 KB line --
# the shape a minifier or a code generator leaves behind -- that last copy was
# most of the remaining work even for Open('('), which needs neither half.
# Slice the result of getline() immediately. Passing a named copy of the
# entire line to PrecedingEscaped() or even to several strpart() calls can
# copy a long line repeatedly on older Vim 9 builds.
#
# 64 bytes is far more than either test can read.  The keyword test needs the
# last character with its composing characters, and Vim caps those at
# 'maxcombine', so the widest sequence that exists is well under half the tail.
# Escaped() needs only the parity of the backslash run; a run longer than the
# tail is detected from the preceding byte and fails closed rather than being
# scanned without bound.  Cutting the tail mid-character is
# harmless: both tests are anchored to the end of it, and a UTF-8 continuation
# byte is neither '\' nor a match for '\k'.  Cutting a single *byte* instead of
# a tail would not be harmless, which is why this is not `strpart(before,
# strlen(before) - 1, 1)`: for any multibyte character that byte is a
# continuation byte, so `naï'` would pair where `naive'` correctly does not.
const PREFIX_TAIL = 64
const LOOK_BEHIND = PREFIX_TAIL + 2

# Include the opener before the cursor for BS/CR, and one sentinel byte
# before its escape run. A 65th escape must still cause a literal insertion.
# String arguments leaving this helper are at most 130 bytes.
def Around(after: number): list<any>
  var byte = col('.') - 1
  var start = max([0, byte - LOOK_BEHIND])
  var offset = byte - start
  return [strpart(getline('.'), start, offset + after), offset]
enddef

def Escaped(tail: string, continues_before_tail: bool): bool
  var quoteescape = &l:quoteescape
  if empty(quoteescape)
    return false
  endif
  var slash_count = 0
  var index = strlen(tail) - 1
  while index >= 0 && stridx(quoteescape, strpart(tail, index, 1)) >= 0
    slash_count += 1
    index -= 1
  endwhile
  # A run longer than the bounded tail has unknowable parity without turning
  # a keystroke back into an O(line length) scan.  Fail closed: leaving the
  # typed quote alone is reversible; inventing a closing quote is not.
  return (slash_count == strlen(tail) && continues_before_tail)
    || slash_count % 2 == 1
enddef

# Whether the character at `byte` is escaped by a 'quoteescape' run immediately
# before it.  Open() uses this for the character about to be typed; Close(),
# Backspace() and Enter() use it for a character already in the line.
def PrecedingEscaped(text: string, byte: number): bool
  var quoteescape = &l:quoteescape
  if byte <= 0 || empty(quoteescape)
    return false
  endif
  var tail_start = max([0, byte - PREFIX_TAIL])
  var tail = strpart(text, tail_start, byte - tail_start)
  var run_continues = tail_start > 0
    && stridx(quoteescape, strpart(text, tail_start - 1, 1)) >= 0
    && !empty(tail) && stridx(quoteescape, strpart(tail, 0, 1)) >= 0
  return Escaped(tail, run_continues)
enddef

# A missing second argument must never turn a change into an unwrap.
export def Change(arguments: string)
  var keys = split(arguments)
  if len(keys) != 2
    echo '[SimplePairs] Expected an old and a new delimiter'
    return
  endif
  Rewrap(keys[0], keys[1])
enddef

# Match only the requested delimiter on this line. Pair identical quotes
# from the left, and use a stack for nested brackets. All offsets are bytes.
export def Rewrap(source: string, target: string = '')
  if Disabled() || empty(source)
    return
  endif
  var pair = ReadPair(source)
  var replacement = empty(target) ? ['', ''] : ReadPair(target)
  if empty(pair) || empty(replacement) || pair ==# replacement
    return
  endif
  var text = getline('.')
  var pos = col('.') - 1
  var stack: list<number> = []
  var offset = 0
  # Split only at requested delimiters. Pass a bounded prefix to the
  # escape check so Vim9 never copies the full line for each bracket.
  for chunk in split(text, '\V\ze\%(' .. pair[0] .. '\|' .. pair[1] .. '\)')
    var ch = matchstr(chunk, '\m^.')
    var size = min([offset, PREFIX_TAIL + 1])
    if (ch ==# pair[0] || ch ==# pair[1])
        && !PrecedingEscaped(strpart(text, offset - size, size), size)
      if ch ==# pair[1] && !empty(stack)
        var start = remove(stack, -1)
        if start <= pos && pos <= offset
          var inside = start + strlen(pair[0])
          var body = strpart(text, inside, offset - inside)
          var suffix = strpart(text, offset + strlen(pair[1]))
          setline('.', strpart(text, 0, start) .. replacement[0] .. body .. replacement[1] .. suffix)
          # Keep the cursor on the corresponding opener or body glyph.
          # Removing a closer should not jump into an unrelated suffix.
          var dest = pos == start ? start : start + strlen(replacement[0]) + pos - inside
          if empty(target) && pos == offset && !empty(body)
            dest = start + byteidx(body, strchars(body, true) - 1)
          endif
          cursor(line('.'), dest + 1)
          return
        endif
      elseif ch ==# pair[0]
        add(stack, offset)
      endif
    endif
    offset += strlen(chunk)
  endfor
enddef

export def Open(opening: string): string
  if Disabled() || !has_key(PAIRS, opening)
    return opening
  endif
  var [text, byte] = Around(PREFIX_TAIL)
  if PrecedingEscaped(text, byte)
    return opening
  endif
  var closing = PAIRS[opening]
  if closing ==# opening
    if strpart(text, byte, strlen(closing)) ==# closing
      return "\<Right>"
    endif
    # Apostrophes inside identifiers and prose are text, not string delimiters.
    # The forward slice is bounded too.  It is wider than one byte so the
    # leading character can be multibyte; the anchored test reads no further.
    var tail = strpart(text, max([0, byte - PREFIX_TAIL]), min([byte, PREFIX_TAIL]))
    if opening ==# "'"
      # Julia's adjoint is a postfix apostrophe. An identifier or closing
      # bracket/brace/parenthesis can end its operand, optionally followed
      # by earlier adjoints. Keep this local: no syntax scan of the line.
      # An existing closer and escaped input were handled above, so a
      # character literal can still be opened, filled and closed normally.
      # Julia permits bangs and U+2032–U+2037, U+2057 primes inside an
      # identifier. Require a keyword character before these suffixes;
      # a bare negation is not an operand even when ! is in 'iskeyword'.
      if &l:filetype ==# 'julia' && tail =~# "\\m\\%(\\%(!\\)\\@!\\k[!′-‷⁗]*\\|[])}]\\)'*$"
        return opening
      endif
      if tail =~# '\k$' && strpart(text, byte, PREFIX_TAIL) =~# '^\k'
        return opening
      endif
    endif
  endif
  return opening .. closing .. "\<Left>"
enddef

export def Close(closing: string): string
  if Disabled() || !has_key(REVERSE, closing)
    return closing
  endif
  var [text, byte] = Around(1)
  if strpart(text, byte, strlen(closing)) !=# closing || PrecedingEscaped(text, byte)
    return closing
  endif
  return "\<Right>"
enddef

export def Backspace(): string
  # With a restrictive 'backspace', Vim may reject the first <BS> at the
  # insertion boundary.  Appending <Del> would then erase only the closer.
  # An expression mapping cannot reliably inspect Vim's current insert-start
  # boundary, so delegate to plain <BS> unless crossing it is permitted.
  var bs = &backspace
  var crosses_start = bs ==# '2' || bs ==# '3'
    || index(split(bs, ','), 'start') >= 0
    || index(split(bs, ','), 'nostop') >= 0
  if Disabled() || !crosses_start
    return "\<BS>"
  endif
  var [text, byte] = Around(1)
  if byte <= 0 || byte >= strlen(text)
    return "\<BS>"
  endif
  var opening = strpart(text, byte - 1, 1)
  var closing = strpart(text, byte, 1)
  return get(PAIRS, opening, '') ==# closing && !PrecedingEscaped(text, byte - 1)
    ? "\<BS>\<Del>" : "\<BS>"
enddef

export def Enter(): string
  # A visible completion menu owns <CR>: Vim's popup accepts the selected match
  # on it, and expanding a pair instead would insert a newline into whatever
  # the menu left behind and then open a line above it.  This matters because
  # the mapping guard alone cannot decide the composition both ways round --
  # simplecc installs its completion-accept behind a maparg() guard, so in the
  # load order where simplepairs reaches <CR> first simplecc declines and this
  # is the only thing left between the popup and a mangled buffer.
  if Disabled() || pumvisible()
    return "\<CR>"
  endif
  var [text, byte] = Around(1)
  if byte <= 0 || byte >= strlen(text)
    return "\<CR>"
  endif
  var opening = strpart(text, byte - 1, 1)
  var closing = strpart(text, byte, 1)
  if get(PAIRS, opening, '') ==# closing && index(['(', '[', '{', '`'], opening) >= 0
      && !PrecedingEscaped(text, byte - 1)
    return "\<CR>\<Esc>O"
  endif
  return "\<CR>"
enddef

# Which of the eleven keys simplepairs actually holds right now.  The load-time
# guard leaves a key alone when something is already bound to it, which is the
# right thing to do and also invisible -- and 'default mappings: yes' answers a
# different question, whether installing was attempted.  A user whose <CR>
# belongs to a completion plugin, or whose ( belongs to their own vimrc, can
# read it off here instead of guessing from behaviour.
export def MappingReport(): list<string>
  var report: list<string> = []
  for [lhs, plug] in DEFAULT_MAPPINGS
    var rhs = maparg(lhs, 'i')
    if rhs ==# plug
      report->add($'{lhs} -> {plug}')
    elseif rhs ==# ''
      report->add($'{lhs} unmapped')
    else
      report->add($'{lhs} held by {rhs}')
    endif
  endfor
  return report
enddef

export def Health()
  echomsg 'SimplePairs health'
  var reason = DisableReason()
  echomsg '  buffer: ' .. (empty(reason) ? 'enabled' : 'disabled (' .. reason .. ')')
  var held = 0
  for [lhs, plug] in DEFAULT_MAPPINGS
    if maparg(lhs, 'i') ==# plug
      held += 1
    endif
  endfor
  echomsg $'  default mappings: {held > 0 ? "yes" : "no"}'
  echomsg $'  filetype: {empty(&l:filetype) ? "(none)" : &l:filetype}'
  echomsg '  insert-mode keys:'
  for line in MappingReport()
    echomsg $'    {line}'
  endfor
enddef
