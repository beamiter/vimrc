vim9script

def ValidKeys(): list<string>
  var configured: any = get(g:, 'simplemotion_keys', '')
  if type(configured) != v:t_string
    configured = ''
  endif
  var seen: dict<bool> = {}
  var keys: list<string> = []
  for key in split(configured, '\zs')
    if key =~# '^[[:print:]]$' && !has_key(seen, key)
      seen[key] = true
      add(keys, key)
    endif
  endfor
  return len(keys) >= 2 ? keys : split('asdfghjkl', '\zs')
enddef

def MaxTargets(): number
  var configured: any = get(g:, 'simplemotion_max_targets', 500)
  return type(configured) == v:t_number ? max([0, configured]) : 500
enddef

export def LabelCodes(count: number): list<string>
  if count <= 0
    return []
  endif
  var keys = ValidKeys()
  var base = len(keys)
  if base < 2
    return []
  endif
  var width = 1
  var capacity = base
  while capacity < count
    width += 1
    capacity *= base
  endwhile
  var codes: list<string> = []
  for index in range(count)
    var value = index
    var code = ''
    for _ in range(width)
      code = keys[value % base] .. code
      value = value / base
    endfor
    add(codes, code)
  endfor
  return codes
enddef

def SearchPattern(text: string): string
  var configured: any = get(g:, 'simplemotion_smartcase', 1)
  var smartcase = type(configured) == v:t_bool
    ? configured
    : type(configured) == v:t_number ? configured != 0 : true
  # [A-Z] only sees ASCII.  Vim's case conversion follows the active
  # multibyte encoding, so comparing with the lower-cased needle also detects
  # uppercase characters such as Ä without making uncased scripts sensitive.
  var prefix = smartcase && text !=# tolower(text) ? '\C' : '\c'
  return prefix .. '\V' .. escape(text, '\')
enddef

# What a jump costs is the number of buffer lines the scanners walk and the
# number of popups raised for what they find, and both used to scale with the
# size of the file instead of the size of the viewport.  Timing assertions
# cannot police that -- a loaded machine makes them lie in both directions --
# so the two counts are exported and tests/vim_folds.vim budgets them directly,
# the way simplewhichkey budgets mapping-table sweeps. regex_bytes counts
# the subject bytes offered to the literal matcher once per visible line;
# it excludes Vim's own line copy and viewport-to-byte translation. Counters
# only grow; callers take a before/after reading and subtract.
var scanned = 0
var hinted = 0
var probed = 0
var regex_bytes = 0
var result_line_reads = 0

export def Counters(): dict<number>
  return {scanned: scanned, hinted: hinted, probed: probed,
    regex_bytes: regex_bytes, result_line_reads: result_line_reads}
enddef

# foldclosed() and foldclosedend() only ever answer for the window that happens
# to be current, so a window's visible lines have to be collected from inside it.
# Exported so the context win_execute() creates can name it, exactly as
# simpleminimap's window probes are; it is an implementation detail of target
# scanning, not public API.  The answer comes back through a script variable
# because win_execute() runs an Ex command, and a :def function's locals are not
# reachable from one.
var visible_lines: list<number> = []
var visible_skipcol = 0
var visible_leftcol = 0

export def VisibleLinesProbe(first: number, last: number)
  var view = winsaveview()
  visible_skipcol = get(view, 'skipcol', 0)
  # leftcol is a view property.  It was added to getwininfo() later than the
  # Vim versions this plugin supports, whereas winsaveview() has supplied it
  # throughout that range.
  visible_leftcol = get(view, 'leftcol', 0)
  # getwininfo()'s botline counts buffer lines, not screen rows, so one closed
  # fold hiding 19989 lines pushes it 19989 lines past the last row actually on
  # screen: a window displaying 11 rows reported topline=1 botline=19999, and
  # both scanners duly walked all 19999.  A closed fold also draws foldtext() on
  # its single row and never the buffer text beneath it, so nothing in
  # [lnum, foldend] can be matched by eye in the first place.  Stepping over the
  # fold is what keeps the walk proportional to the viewport rather than to the
  # file, and it is what stops hints being offered for invisible text.
  var visible_last = last
  if visible_last < line('$')
    probed += 1
    var next_screen = screenpos(win_getid(), visible_last + 1, 1)
    if get(next_screen, 'row', 0) > 0
      visible_last += 1
    endif
  endif
  var lnum = first
  while lnum <= visible_last
    scanned += 1
    var foldend = foldclosedend(lnum)
    if foldend > 0
      lnum = foldend + 1
      continue
    endif
    add(visible_lines, lnum)
    lnum += 1
  endwhile
enddef

def VisibleLines(winid: number, first: number, last: number): list<number>
  # Cleared here rather than inside the probe: when win_execute() is handed a
  # window that has gone away the probe never runs at all, and handing back the
  # lines left over from the previous window would scatter hints across a buffer
  # that is not on screen.
  visible_lines = []
  visible_skipcol = 0
  visible_leftcol = 0
  win_execute(winid, printf('call simplemotion#VisibleLinesProbe(%d, %d)', first, last))
  return visible_lines
enddef

def AddMatches(targets: list<dict<any>>, winid: number, bufnr: number,
    lines: list<number>, pattern: string, lookahead: number, maximum: number)
  var infos = getwininfo(winid)
  if empty(infos)
    return
  endif
  var info = infos[0]
  var nowrap = !getwinvar(winid, '&wrap')
  # Wrapped continuation rows can reclaim the number column when 'cpoptions'
  # contains `n`; use the whole window width as a conservative bound and let
  # screenpos() filter the few over-included cells.  Nowrap has one fixed text
  # area and can use the exact textoff subtraction.
  var text_width = nowrap
    ? max([1, info.width - info.textoff]) : max([1, info.width])
  for lnum in lines
    var text = getbufline(bufnr, lnum)[0]
    if empty(text)
      continue
    endif
    var viewport_vcol = nowrap
      ? visible_leftcol + 1
      : lnum == info.topline ? visible_skipcol + 1 : 1
    # With 'smoothscroll', skipcol is a layout offset rather than an exact
    # buffer virtual column. Include one conservative row before it.
    var first_vcol = nowrap ? viewport_vcol
      : max([1, viewport_vcol - info.width - info.textoff])
    var last_vcol = nowrap
      ? first_vcol + text_width - 1
      : viewport_vcol + (info.height + 2) * text_width
    var first_byte_col = virtcol2col(winid, lnum, first_vcol)
    var last_byte_col = virtcol2col(winid, lnum, last_vcol)
    if first_byte_col <= 0 || last_byte_col < first_byte_col
      continue
    endif

    # A match may start at the final visible character and end off-screen.
    # Include that character and enough complete following characters for the
    # literal needle, without assuming its encoded byte length matches a
    # case-insensitive occurrence. Never offer targets starting in the tail.
    var base = first_byte_col - 1
    var max_start = last_byte_col - first_byte_col
    var subject = strpart(text, base, max_start)
      .. strpart(text, last_byte_col - 1, lookahead, true)
    regex_bytes += strlen(subject)
    var start = 0
    while start <= max_start
      var byte = match(subject, pattern, start, 1)
      if byte < 0 || byte > max_start
        break
      endif
      var col = base + byte + 1
      # A displayed buffer line is not necessarily a displayed target.  With
      # 'nowrap' and a horizontal scroll, or on a wrapped line whose other
      # screen rows are outside the viewport, screenpos() returns zero for the
      # hidden columns.  Giving those matches codes produced selectable jumps
      # for which no popup was drawn, and enough hidden matches could consume
      # the cap before the first visible one was reached.
      probed += 1
      var screen = screenpos(winid, lnum, col)
      if get(screen, 'row', 0) > 0 && get(screen, 'col', 0) > 0
        add(targets, {winid: winid, bufnr: bufnr, lnum: lnum, col: col})
        if len(targets) >= maximum
          return
        endif
      endif
      start = byte + 1
    endwhile
  endfor
enddef

# A window worth putting hints in.  The empty 'buftype' is an ordinary file;
# 'acwrite' is one whose reads and writes are served by autocommands, which is
# how a plugin like SimpleRemote presents a file that lives on another host.
# Its text is a document the user is editing and jumping around it is exactly
# as meaningful as in a local file, so refusing it left the plugin dead in
# such a workspace.  Everything else — the quickfix list, help, terminals,
# scratch panels, and the hint overlay itself — stays excluded.
def JumpableBuffer(buf: number): bool
  var buftype = getbufvar(buf, '&buftype')
  return buftype ==# '' || buftype ==# 'acwrite'
enddef

export def FindTargets(text: string, all_windows: bool = true): list<dict<any>>
  var maximum = MaxTargets()
  if empty(text) || maximum == 0
    return []
  endif
  var targets: list<dict<any>> = []
  var pattern = SearchPattern(text)
  var lookahead = strchars(text)
  var windows = all_windows ? getwininfo() : [getwininfo(win_getid())[0]]
  for info in windows
    if info.tabnr != tabpagenr() || !JumpableBuffer(info.bufnr)
      continue
    endif
    AddMatches(targets, info.winid, info.bufnr,
      VisibleLines(info.winid, info.topline, info.botline), pattern, lookahead, maximum)
    if len(targets) >= maximum
      break
    endif
  endfor
  return targets
enddef

export def SelectionTargets(): list<dict<any>>
  return SnapshotTargets(false)
enddef

# Never run :cc or :ll while choosing a label. Those commands can open
# hidden files, change the list index and move focus to a different split.
export def ResultTargets(location: bool): list<dict<any>>
  var maximum = MaxTargets()
  if maximum == 0
    return []
  endif
  var owner = location ? win_getid() : 0
  var owner_buf = location ? bufnr() : 0
  var what = {id: 0, changedtick: 0, items: 0}
  var results = location ? getloclist(owner, what) : getqflist(what)
  if empty(get(results, 'items', []))
    return []
  endif
  var state = {id: results.id, changedtick: results.changedtick}
  var windows: dict<list<number>> = {}
  var visible: dict<dict<bool>> = {}
  for info in getwininfo()
    if info.tabnr != tabpagenr() || !JumpableBuffer(info.bufnr)
      continue
    endif
    if !has_key(windows, info.bufnr)
      windows[info.bufnr] = []
    endif
    add(windows[info.bufnr], info.winid)
    visible[info.winid] = {}
    for row in VisibleLines(info.winid, info.topline, info.botline)
      visible[info.winid][row] = true
    endfor
  endfor
  var seen: dict<bool> = {}
  var targets: list<dict<any>> = []
  # Diagnostics and grep hits commonly arrive grouped by line. Reuse one
  # copy even across splits, and skip adjacent duplicate virtual columns
  # before asking Vim to walk the line again. Keep the cache size constant.
  var last_buf = -1
  var last_line = -1
  var text = ''
  var previous: dict<any> = {}
  for item in results.items
    if !item.valid || item.lnum <= 0 || !has_key(windows, item.bufnr)
      continue
    endif
    if !empty(previous) && previous.bufnr == item.bufnr && previous.lnum == item.lnum
        && previous.col == item.col && previous.vcol == item.vcol
      continue
    endif
    previous = item
    for win in windows[item.bufnr]
      if !has_key(visible[win], item.lnum)
        continue
      endif
      if last_buf != item.bufnr || last_line != item.lnum
        last_buf = item.bufnr
        last_line = item.lnum
        text = getbufline(last_buf, last_line)[0]
        result_line_reads += 1
      endif
      var column = item.col == 0 ? max([1, match(text, '\S') + 1])
        : item.vcol ? virtcol2col(win, item.lnum, item.col) : item.col
      var key = $'{win}:{item.lnum}:{column}'
      # virtcol2col() clamps an obsolete virtual column to the last byte.
      if column <= 0 || has_key(seen, key) || column > max([1, strlen(text)])
          || (item.vcol && item.col > virtcol([item.lnum, column], true, win)[1])
          || (column > 1 && byteidx(text, charidx(text, column - 1)) != column - 1)
        continue
      endif
      seen[key] = true
      probed += 1
      var pos = screenpos(win, item.lnum, column)
      if pos.row <= 0 || pos.col <= 0
        continue
      endif
      add(targets, {winid: win, bufnr: item.bufnr, lnum: item.lnum, col: column,
        list_owner: owner, owner_buf: owner_buf, list_state: state,
        screen_row: pos.row, screen_col: pos.col})
      if len(targets) >= maximum
        return targets
      endif
    endfor
  endfor
  return targets
enddef

const SEVERITIES = ['all', 'error', 'warning', 'info', 'hint']

export def CompleteSeverity(lead: string, _line: string, _pos: number): list<string>
  return filter(copy(SEVERITIES), (_, name) => stridx(name, tolower(lead)) == 0)
enddef

export def DiagnosticTargets(severity: string = ''): list<dict<any>>
  var kind = severity ==# '' ? 'all' : tolower(severity)
  if index(SEVERITIES, kind) < 0
    echo '[SimpleMotion] Expected all, error, warning, info or hint'
    return []
  endif
  return SnapshotTargets(true, kind)
enddef

export def Diagnostics(as_list: bool, severity: string = '')
  if !as_list
    Jump('diagnostics', severity)
    return
  endif
  var kind = severity ==# '' ? 'all' : tolower(severity)
  if index(SEVERITIES, kind) < 0
    echo '[SimpleMotion] Expected all, error, warning, info or hint'
    return
  endif
  if !exists('*simplecc#DiagnosticEntries')
    echo '[SimpleMotion] Listing diagnostics requires SimpleCC with DiagnosticEntries()'
    return
  endif
  if !JumpableBuffer(bufnr())
    echo '[SimpleMotion] Run this command from a document window'
    return
  endif
  var source = win_getid()
  var items: list<dict<any>> = []
  # A diagnostic shown in two splits belongs in the list once. Retain
  # distinct messages at one position, even though they share a jump label.
  var owners: dict<number> = {}
  for info in getwininfo()
    if info.tabnr != tabpagenr() || !JumpableBuffer(info.bufnr)
      continue
    endif
    var lines = VisibleLines(info.winid, info.topline, info.botline)
    for item in simplecc#DiagnosticEntries(info.bufnr, lines, kind)
      var key = $'{item.bufnr}:{item.lnum}:{item.col}'
      if !has_key(owners, key)
        var pos = screenpos(info.winid, item.lnum, item.col)
        if get(pos, 'row', 0) <= 0 || get(pos, 'col', 0) <= 0
          continue
        endif
        owners[key] = info.winid
      endif
      if owners[key] == info.winid
        add(items, item)
      endif
    endfor
  endfor
  if empty(items)
    echo '[SimpleMotion] No matching visible diagnostics'
    return
  endif
  sort(items, (a, b) => a.bufnr != b.bufnr ? a.bufnr - b.bufnr
    : a.lnum != b.lnum ? a.lnum - b.lnum : a.col - b.col)
  if setloclist(source, [], ' ', {nr: '$', title: $'Visible diagnostics ({kind})', items: items}) != 0
    echo '[SimpleMotion] Could not create location list'
    return
  endif
  try
    silent doautocmd <nomodeline> User SimpleResultsChanged
  catch
    # An optional redraw hook cannot undo the list.
  endtry
  if source == win_getid()
    lopen
  endif
enddef

def Locations(buf: number, lines: list<number>, kind: string): list<dict<any>>
  if exists('*simplecc#DiagnosticLocations')
    return simplecc#DiagnosticLocations(buf, lines, kind)
  endif
  # Older SimpleCC versions expose only a bounded, detached snapshot.
  if exists('*simplecc#DiagnosticSnapshot')
    var items = simplecc#DiagnosticSnapshot(buf).items
    return kind ==# 'all' ? items : filter(copy(items), (_, item) => get(item, 'kind', '') ==# kind)
  endif
  return []
enddef

def SnapshotTargets(diagnostics: bool, kind: string = ''): list<dict<any>>
  var maximum = MaxTargets()
  if maximum == 0 || (diagnostics ? !exists('*simplecc#DiagnosticSnapshot') && !exists('*simplecc#DiagnosticLocations')
      : (!exists('*simplemulti#SelectionSnapshot') || !exists('*simplemulti#FocusAt')))
    return []
  endif
  var targets: list<dict<any>> = []
  var snapshots: dict<dict<any>> = {}
  for info in getwininfo()
    if info.tabnr != tabpagenr() || !JumpableBuffer(info.bufnr)
      continue
    endif
    if !diagnostics && !has_key(snapshots, info.bufnr)
      snapshots[info.bufnr] = simplemulti#SelectionSnapshot(info.bufnr)
    endif
    var snap = get(snapshots, info.bufnr, {})
    if !diagnostics && empty(snap)
      continue
    endif
    var visible: dict<bool> = {}
    var lines = VisibleLines(info.winid, info.topline, info.botline)
    for lnum in lines
      visible[lnum] = true
    endfor
    var seen: dict<bool> = {}
    var spans = diagnostics ? Locations(info.bufnr, lines, kind) : snap.items
    for span in spans
      var row = diagnostics ? span.line : span.lnum
      var column = diagnostics ? span.column : span.col
      var key = $'{row}:{column}'
      if !has_key(visible, row) || has_key(seen, key)
        continue
      endif
      seen[key] = true
      probed += 1
      var screen = screenpos(info.winid, row, column)
      if get(screen, 'row', 0) > 0 && get(screen, 'col', 0) > 0
        var target: dict<any> = {winid: info.winid, bufnr: info.bufnr, lnum: row, col: column}
        if diagnostics
          target.severity = kind
        else
          target.revision = snap.revision
        endif
        add(targets, target)
        if len(targets) >= maximum
          return targets
        endif
      endif
    endfor
  endfor
  return targets
enddef

export def LineTargets(direction: string): list<dict<any>>
  var info = getwininfo(win_getid())[0]
  var current = line('.')
  var down = direction ==# 'down'
  var first = down ? current + 1 : info.topline
  var bottom = info.botline
  if bottom < line('$')
    probed += 1
    var next_screen = screenpos(win_getid(), bottom + 1, 1)
    if get(next_screen, 'row', 0) > 0
      bottom += 1
    endif
  endif
  var last = down ? bottom : current - 1
  var targets: list<dict<any>> = []
  var maximum = MaxTargets()
  if first > last || maximum == 0
    return targets
  endif
  # The cap FindTargets has always applied, which this scanner never did.  On a
  # 20000-line buffer folded down to 11 displayed rows :SimpleMotionDown answered
  # with 19998 targets, 19988 of them on lines hidden inside the closed fold and
  # every one of those resolving to the single screen row the fold occupies; the
  # popups for them took 61 seconds to raise and tear down.  This runs in the
  # current window only, so foldclosed() answers for the right one directly and
  # no win_execute() probe is needed.
  var winid = win_getid()
  var buf = bufnr()
  var leftcol = get(winsaveview(), 'leftcol', 0)
  # Walk outward from the cursor -- 'down' ascending, 'up' descending -- so the
  # list already comes out nearest-first.  Collecting 'up' ascending and calling
  # reverse() at the end, as this used to, would have let the cap discard the
  # lines closest to the cursor and keep the far ones, which is exactly backwards
  # from what the user is aiming at.
  var lnum = down ? first : last
  while down ? lnum <= last : lnum >= first
    scanned += 1
    var foldstart = foldclosed(lnum)
    if foldstart > 0
      # A closed fold is one screen row no matter how many lines it hides, and
      # this is a line motion, so the fold earns exactly one target.  It is
      # anchored at column 1 because the row shows foldtext(), not the buffer
      # line, so the line's own first non-blank column means nothing there.  A
      # fold starting before `first` is already on or above the row the scan
      # began from and earns none.
      if foldstart >= first
        add(targets, {winid: winid, bufnr: buf, lnum: foldstart, col: 1})
      endif
      lnum = down ? foldclosedend(lnum) + 1 : foldstart - 1
    else
      var text = getline(lnum)
      if text !~# '\m^\s*$'
        var jump_col = match(text, '\S') + 1
        var hint_col = jump_col
        probed += 1
        var screen = screenpos(winid, lnum, hint_col)
        if (get(screen, 'row', 0) <= 0 || get(screen, 'col', 0) <= 0)
            && !&l:wrap
          hint_col = virtcol2col(winid, lnum, leftcol + 1)
          var last_hint_col = virtcol2col(winid, lnum,
            leftcol + max([1, info.width - info.textoff]))
          if hint_col <= 0 || last_hint_col <= 0
            lnum = down ? lnum + 1 : lnum - 1
            continue
          endif
          # leftcol may fall in a Tab that began off-screen. virtcol2col()
          # returns that Tab's byte, whose screenpos is zero, while the next
          # character is visible. Walk at most the visible text slice to find
          # a real anchor; the jump column remains the first nonblank byte.
          while hint_col <= last_hint_col
            probed += 1
            screen = screenpos(winid, lnum, hint_col)
            if get(screen, 'row', 0) > 0 && get(screen, 'col', 0) > 0
              break
            endif
            var char = strcharpart(strpart(text, hint_col - 1), 0, 1, true)
            hint_col += max([1, strlen(char)])
          endwhile
        endif
        if get(screen, 'row', 0) <= 0 || get(screen, 'col', 0) <= 0
          lnum = down ? lnum + 1 : lnum - 1
          continue
        endif
        add(targets, {
          winid: winid,
          bufnr: buf,
          lnum: lnum,
          col: jump_col,
          hint_col: hint_col,
        })
      endif
      lnum = down ? lnum + 1 : lnum - 1
    endif
    if len(targets) >= maximum
      break
    endif
  endwhile
  return targets
enddef

def ReadChar(): string
  var key = getcharstr()
  return key ==# "\<Esc>" || key ==# "\<C-c>" ? '' : key
enddef

def ReadNeedle(): string
  var origin_window = win_getid()
  var origin_buffer = bufnr()
  var origin_tick = b:changedtick
  echo 'SimpleMotion: type two characters'
  var first = ReadChar()
  if empty(first) || win_getid() != origin_window
      || bufnr() != origin_buffer || b:changedtick != origin_tick
    echo ''
    return ''
  endif
  var second = ReadChar()
  echo ''
  # The search itself is stale if context changes before targets are collected.
  # TargetValid() only protects the later label-selection phase.
  if win_getid() != origin_window || bufnr() != origin_buffer
      || b:changedtick != origin_tick
    return ''
  endif
  return empty(second) ? '' : first .. second
enddef

def ShowHints(targets: list<dict<any>>, codes: list<string>): list<number>
  var popups: list<number> = []
  # It is the popup count, not the target count, that decides whether a jump
  # feels instant.  Raising them is roughly linear -- 9 ms for 500 -- but tearing
  # them down is not: measured 0.4 ms to close 100, 8 ms for 500, 197 ms for 2000
  # and 1594 ms for 5000, with the redraw in between going 0.2 ms to 792 ms over
  # the same range.  Both scanners now cap what they hand over, so this second
  # stop should never fire; it is here because this is the loop that pays, and a
  # target past it is no worse off than one screenpos() rejects below -- it keeps
  # its code and stays selectable, it just gets no label drawn for it.
  var maximum = MaxTargets()
  for index in range(len(targets))
    if len(popups) >= maximum
      break
    endif
    var target = targets[index]
    probed += 1
    var screen = screenpos(target.winid, target.lnum,
      get(target, 'hint_col', target.col))
    if get(screen, 'row', 0) <= 0 || get(screen, 'col', 0) <= 0
      continue
    endif
    var popup = popup_create(codes[index], {
      line: screen.row,
      col: screen.col,
      minwidth: strdisplaywidth(codes[index]),
      maxwidth: strdisplaywidth(codes[index]),
      minheight: 1,
      maxheight: 1,
      padding: [0, 0, 0, 0],
      mapping: false,
      wrap: false,
      zindex: 300,
      highlight: 'SimpleMotionLabel',
    })
    hinted += 1
    add(popups, popup)
  endfor
  redraw
  return popups
enddef

def PickCode(codes: list<string>): number
  var prefix = ''
  while true
    var key = ReadChar()
    if empty(key)
      return -1
    endif
    prefix ..= key
    var exact = index(codes, prefix)
    if exact >= 0
      return exact
    endif
    if empty(filter(copy(codes), (_, value) => stridx(value, prefix) == 0))
      return -1
    endif
  endwhile
  return -1
enddef

# Waiting for a label runs timers and channel callbacks. The hint is only a
# snapshot: its window can close, show another buffer, or have its text edited.
# Never apply the old position to that new state (including WinEnter callbacks).
def TargetValid(target: dict<any>): bool
  var info = getwininfo(target.winid)
  if empty(info) || info[0].tabnr != tabpagenr() || info[0].bufnr != target.bufnr
      || getbufvar(target.bufnr, 'changedtick', -1) != target.tick
    return false
  endif
  if has_key(target, 'severity')
    # Diagnostics can be republished without touching changedtick.
    for item in Locations(target.bufnr, [target.lnum], target.severity)
      if item.line == target.lnum && item.column == target.col
        return true
      endif
    endfor
    return false
  endif
  if has_key(target, 'list_owner')
    if target.list_owner != 0 && winbufnr(target.list_owner) != target.owner_buf
      return false
    endif
    # Folding or scrolling can replace the text under a label without
    # touching either changedtick. A fold header may have the same screen
    # coordinates, so check its actual buffer line as well.
    # In silent Ex mode getcharstr() can leave the window without a screen
    # (botline=0) until the next cursor motion.
    var pos = screenpos(target.winid, target.lnum, target.col)
    if (info[0].botline > 0 && (pos.row != target.screen_row || pos.col != target.screen_col))
        || index(VisibleLines(target.winid, target.lnum, target.lnum), target.lnum) < 0
      return false
    endif
    var what = {id: 0, changedtick: 0}
    return target.list_state == (target.list_owner == 0
      ? getqflist(what) : getloclist(target.list_owner, what))
  endif
  return !has_key(target, 'revision')
    || target.revision == getbufvar(target.bufnr, 'simplemulti_revision', 0)
enddef

def GoToTarget(target: dict<any>)
  if !TargetValid(target) || !win_gotoid(target.winid)
    return
  endif
  if win_getid() == target.winid && TargetValid(target)
    if has_key(target, 'revision')
      simplemulti#FocusAt(target.lnum, target.col, target.revision)
    else
      cursor(target.lnum, target.col)
    endif
  endif
enddef

export def Jump(kind: string, severity: string = '')
  var targets: list<dict<any>>
  if kind ==# 'f2'
    var needle = ReadNeedle()
    if empty(needle)
      return
    endif
    targets = FindTargets(needle, true)
  elseif kind ==# 'down' || kind ==# 'up'
    targets = LineTargets(kind)
  elseif kind ==# 'diagnostics'
    targets = DiagnosticTargets(severity)
  elseif kind ==# 'quickfix' || kind ==# 'locations'
    targets = ResultTargets(kind ==# 'locations')
  elseif kind ==# 'selections'
    targets = SelectionTargets()
  else
    return
  endif
  if empty(targets)
    echohl WarningMsg
    echomsg '[SimpleMotion] no visible target'
    echohl None
    return
  endif
  for target in targets
    target.tick = getbufvar(target.bufnr, 'changedtick', -1)
  endfor
  if len(targets) == 1
    GoToTarget(targets[0])
    return
  endif
  var codes = LabelCodes(len(targets))
  var popups = ShowHints(targets, codes)
  var selected = -1
  try
    selected = PickCode(codes)
  finally
    for popup in popups
      popup_close(popup)
    endfor
    redraw
  endtry
  if selected >= 0 && selected < len(targets)
    GoToTarget(targets[selected])
  endif
enddef

export def Health()
  var keys = ValidKeys()
  echomsg 'SimpleMotion health'
  echomsg $'  popupwin: {has("popupwin") ? "yes" : "no"}'
  echomsg $'  labels: {len(keys)} unique keys'
  echomsg $'  target cap: {MaxTargets()}'
enddef
