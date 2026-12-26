vim9script

import '../core/terminal_location.vim' as Location
import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card
import './preview_search.vim' as Search
import './preview_jumps.vim' as Jumps
import './preview_title.vim' as Header
import './preview_colors.vim' as Colors
import './git_hunk.vim' as GitHunk

# Highlight the other hits in visible source only. Never search a gutter,
# clipped suffix or the spaces used to paint the rest of the active row.
def Highlight(row: dict<any>, prefix: string, text: string, room: number, find: dict<any>, at: number)
  var excerpt = strcharpart(text, 0, room + 1, true)
  var shown = strpart(row.text, strlen(prefix))
  var source = Card.Display(excerpt)
  var clipped = Card.Clip(source, room)
  if stridx(shown, clipped) != 0
    return
  endif
  var visible = strlen(clipped) - (source ==# clipped ? 0 : strlen('…'))
  for [first, last] in Search.Spans(excerpt, find)
    if first + 1 != at
      var start = strlen(Card.Display(strpart(excerpt, 0, first)))
      var stop = strlen(Card.Display(strpart(excerpt, 0, last)))
      if stop <= visible
        View.Mark(row, 'Search', strlen(prefix) + start + 1, stop - start)
      endif
    endif
  endfor
enddef

def Endpoints(menu: dict<any>): list<list<number>>
  var fixed = [menu.anchor, menu.anchor_column]
  var active = [menu.lnum, menu.column]
  return menu.anchor <= menu.lnum ? [fixed, active] : [active, fixed]
enddef

# Scrolling moves only the viewport. Keep the destination and the
# original position separate so browsing never commits a jump.
def Render(id: number, menu: dict<any>, current: number = 1)
  menu.pressed = ''
  if View.ShowGuide(menu, id, current)
    return
  endif
  # A committed move starts a new range. Swapping ends, scrolling and
  # cancelling a live search or address leave the same two endpoints.
  if !empty(menu.growth) && !has_key(menu, 'saved') && Endpoints(menu) != menu.growth.ends
    menu.growth = {}
  endif
  View.MenuColors(id, [])
  menu.width = View.Width(104)
  var count = len(menu.lines)
  menu.height = View.MenuFrame(id, menu.width, max([1, min([17, &lines - 5])]), count, false, true)
  var first = menu.first == 0 ? menu.lnum - menu.height / 2 : menu.first
  menu.first = max([1, min([first, count - menu.height + 1])])
  Jumps.Record(menu)
  var last = min([count, menu.first + menu.height - 1])
  var digits = strlen(string(count))
  var gutter = 0
  var rows: list<dict<any>> = []
  var swatches: list<dict<any>> = []
  var colors = Colors.Enabled(menu)
  var buf = menu.buf > 0 && getbufvar(menu.buf, 'changedtick', -1) == menu.tick ? menu.buf : 0
  var start = min([menu.anchor, menu.lnum])
  var stop = max([menu.anchor, menu.lnum])
  for n in range(menu.first, last)
    var target = n == menu.lnum
    var selected = menu.anchor > 0 && n >= start && n <= stop
    var marker = target ? '>' : selected ? '+' : ' '
    var prefix = printf('%s %*d │ ', marker, digits, n)
    # Leave room for a wide glyph and clipped text on both sides, even
    # with five-digit line numbers in a narrow vertical split.
    if menu.width - strwidth(prefix) < 4
      prefix = marker .. (menu.width >= digits + 6 ? printf('%*d ', digits, n) : '')
    endif
    gutter = strwidth(prefix)
    var room = menu.width - gutter
    var text = menu.lines[n - 1]
    if colors
      add(swatches, {source: text, prefix: prefix})
    endif
    if target && room >= 4
      var focus = Card.Focus(text, menu.column, room)
      if colors
        swatches[-1].column = menu.column
        swatches[-1].offset = focus.offset
      endif
      var row = View.Line(View.Pad(prefix .. focus.text, menu.width), 'CursorLine')
      View.Mark(row, 'Title', 1, strlen(prefix))
      var length = focus.length
      if menu.find.total > 0
        var match = Card.Display(menu.find.match)
        var visible = strpart(focus.text, focus.offset)
        length = stridx(visible, match) == 0 ? strlen(match) : max([length, strlen(visible) - strlen('…')])
      endif
      if menu.line ? !empty(menu.address) : menu.find.total > 0 || empty(get(menu.find, 'query', ''))
        View.Mark(row, 'IncSearch', strlen(prefix) + focus.offset + 1, length)
      endif
      add(rows, row)
    else
      add(rows, View.SourceLine(n, prefix, text, room, buf))
    endif
    if selected
      rows[-1].text = View.Pad(rows[-1].text, menu.width)
      View.Mark(rows[-1], 'Visual')
    endif
    if menu.find.total > 0 && menu.find.ends[n] > menu.find.ends[n - 1]
      Highlight(rows[-1], prefix, text, room, menu.find, target ? menu.column : 0)
    endif
  endfor
  View.MenuRows(id, rows, 1, menu.height)
  menu.has_colors = colors && g:JVidePreviewSwatches(id, swatches, 'preview', menu.buf)
  menu.chip = colors ? Colors.Current(menu) : {}
  menu.hit = {first: menu.first, top: 1, count: len(rows), at: menu.lnum, step: 0, columns: true,
    gutter: gutter}
  popup_setoptions(id, {title: Header.Title(menu, last)})
  setwinvar(id, 'vimrc_preview_first', menu.first)
enddef

def CancelRange(menu: dict<any>)
  menu.anchor = 0
  menu.anchor_column = 0
  remove(menu, 'Cancel')
  Render(menu.id, menu)
enddef

def Anchor(menu: dict<any>, row: number, column: number)
  menu.anchor = row
  menu.anchor_column = column
  menu.Cancel = CancelRange
enddef

def RestoreCancel(menu: dict<any>)
  if menu.anchor > 0
    menu.Cancel = CancelRange
  else
    remove(menu, 'Cancel')
  endif
enddef

# Both prompts temporarily own the marker, but have separate recall lists.
def FinishInput(menu: dict<any>)
  remove(menu, 'saved')
  RestoreCancel(menu)
  menu.line = false
  menu.query_history = menu.search_history
enddef

def Select(menu: dict<any>, row: number, column: number)
  if has_key(menu, 'saved')
    FinishInput(menu)
  endif
  menu.find = {total: 0}
  menu.selected = true
  menu.lnum = row
  menu.column = column
  menu.first = View.First(row - 1, len(menu.lines), menu.height, menu.first - 1) + 1
  Render(menu.id, menu)
enddef

def FirstColumn(menu: dict<any>, row: number): number
  return max([1, match(menu.lines[row - 1], '\S') + 1])
enddef

# Recompute from the original ends so a clipped side stays put on '-'
# and an exact byte column survives a round trip, even after 'o'.
def ResizeRange(menu: dict<any>, expand: bool)
  if menu.anchor == 0
    return
  endif
  var base = empty(menu.growth) ? Endpoints(menu) : menu.growth.base
  var depth = get(menu.growth, 'depth', 0) + (expand ? 1 : -1)
  if depth > max([base[0][0] - 1, len(menu.lines) - base[1][0]])
    return
  endif
  var first = max([1, base[0][0] - depth])
  var last = min([len(menu.lines), base[1][0] + depth])
  if first > last
    # There is no single center line in a two-line range. Keep the
    # active end, including its column. A single line is already minimal.
    if menu.anchor != menu.lnum
      Anchor(menu, menu.lnum, menu.column)
      Render(menu.id, menu)
    endif
    return
  endif
  var low = first == base[0][0] ? base[0] : [first, FirstColumn(menu, first)]
  var high = last == base[1][0] ? base[1] : [last, FirstColumn(menu, last)]
  menu.growth = depth > 0 ? {base: base, depth: depth, ends: [low, high]} : {}
  var reversed = menu.anchor > menu.lnum
  var fixed = reversed ? high : low
  var active = reversed ? low : high
  Anchor(menu, fixed[0], fixed[1])
  Select(menu, active[0], active[1])
enddef

def HunkError(menu: dict<any>, first: number, count: number): string
  if count > 0
    var current = GitHunk.Read(menu.path)
    if !empty(current.error)
      return current.error
    elseif current.lines !=# menu.lines
      return '预览已变化'
    endif
  endif
  return GitHunk.Check(menu.lines, first, count, get(menu.browse, 'hunk_digest', ''))
enddef

def DismissHunkError(menu: dict<any>)
  menu.hunk_error = ''
  RestoreCancel(menu)
  Render(menu.id, menu)
enddef

def SelectHunk(menu: dict<any>)
  if !menu.local_terminal || empty(get(menu.browse, 'hunk', []))
    return
  endif
  var [first, count] = menu.browse.hunk
  menu.hunk_error = HunkError(menu, first, count)
  if !empty(menu.hunk_error)
    menu.Cancel = DismissHunkError
    Render(menu.id, menu)
    return
  endif
  var last = first + count - 1
  menu.growth = {}
  Anchor(menu, first, FirstColumn(menu, first))
  Select(menu, last, FirstColumn(menu, last))
enddef

def Pick(menu: dict<any>, row: number, _: number, cell: number)
  # A double-click on padding or an ellipsis must not accept the old mark.
  menu.hit.picked = false
  if cell < 0 || cell >= menu.width
    return
  endif
  var text = menu.lines[row - 1]
  var gutter = menu.hit.gutter
  var column = cell < gutter || (empty(text) && cell == gutter) ? FirstColumn(menu, row)
    : Card.Focus(text, row == menu.lnum ? menu.column : 1, menu.width - gutter, cell - gutter).column
  if column > 0
    Select(menu, row, column)
    menu.hit.picked = true
  endif
enddef

def Reset(menu: dict<any>)
  menu.chip = {}
  menu.find = {total: 0}
  menu.lnum = menu.original[0]
  menu.column = menu.original[1]
  menu.first = 0
  menu.selected = false
  Render(menu.id, menu)
enddef

def CancelInput(menu: dict<any>)
  extend(menu, menu.saved)
  FinishInput(menu)
  Render(menu.id, menu)
enddef

def StartInput(menu: dict<any>, address: bool)
  menu.saved = {lnum: menu.lnum, column: menu.column, first: menu.first,
    selected: menu.selected, find: menu.find, chip: menu.chip}
  menu.Cancel = CancelInput
  menu.line = address
  menu.address = []
  menu.query_history = address ? menu.address_history : menu.search_history
  menu.find = {total: 0}
  menu.query = ''
  menu.caret = 0
  menu.history_index = 0
  Render(menu.id, menu)
enddef

# Match cursor() for byte offsets inside a glyph or past the end of a line.
def SourceColumn(text: string, column: number): number
  return empty(text) ? 1 : byteidx(text, charidx(text, max([0, min([strlen(text), column]) - 1]))) + 1
enddef

def ShowAddress(menu: dict<any>)
  var target = View.Address(menu.query, menu.saved.lnum, len(menu.lines))
  menu.address = target
  if empty(target)
    extend(menu, menu.saved)
    menu.find = {total: 0}
  else
    menu.lnum = target[0]
    menu.column = SourceColumn(menu.lines[menu.lnum - 1], target[1])
    menu.first = 0
    menu.selected = true
  endif
  Render(menu.id, menu)
enddef

const VERTICAL = ["\<Down>", "\<C-N>", "\<Up>", "\<C-P>", "\<PageDown>", "\<PageUp>", "\<Home>", "\<End>"]

def MovedRow(menu: dict<any>, key: string): number
  var last = len(menu.lines)
  if key ==# "\<Home>" || key ==# "\<End>"
    return key ==# "\<Home>" ? 1 : last
  endif
  var step = key ==# "\<PageDown>" || key ==# "\<PageUp>" ? max([1, menu.height - 1]) : 1
  var down = index(['j', 'J', "\<Down>", "\<C-N>", "\<PageDown>"], key) >= 0
  return max([1, min([last, menu.lnum + (down ? step : -step)])])
enddef

def MoveAddress(menu: dict<any>, key: string)
  var row = MovedRow(menu, key)
  # Keep the desired column across shorter lines.
  var column = get(menu.address, 1, menu.column)
  menu.query = string(row) .. (column > 1 ? ':' .. column : '')
  menu.caret = strlen(menu.query)
  menu.history_index = 0
  ShowAddress(menu)
enddef

def Step(menu: dict<any>, direction: number)
  if menu.find.total > 0
    Search.Step(menu.lines, menu.find, direction)
    menu.lnum = menu.find.row
    menu.column = menu.find.column
    menu.selected = true
    menu.first = 0
    Render(menu.id, menu)
  endif
enddef

def FindWord(menu: dict<any>, direction: number)
  var word = Search.Word(menu.lines[menu.lnum - 1], menu.column)
  if empty(word)
    g:VimrcInfo('请先选中长度不超过 80 的词')
    return
  endif
  menu.query = word
  menu.find = Search.Index(menu.lines, word, menu.lnum, menu.column, menu.folded)
  # The initial step selects the word under the mark. The second step
  # visits the adjacent occurrence in the requested direction.
  Search.Step(menu.lines, menu.find, 1)
  View.RememberQuery(menu)
  Step(menu, direction)
enddef

# Only a live handoff between two previews can carry search state.
# Remember addresses and a digest, never source text, buffer references
# or callbacks from earlier windows. Limit the trail for large projects.
def Browse(menu: dict<any>, direction: number)
  if !has_key(menu.browse, 'Move')
    return
  endif
  var query = get(menu.find, 'query', '')
  # One file can be listed more than once with different reading positions.
  var key = get(menu.browse, 'key', menu.path)
  filter(menu.views, (_, view) => view.key !=# key)
  insert(menu.views, {key: key, path: menu.path, digest: sha256(join(menu.lines, "\n")),
    query: query, jumps: menu.jumps})
  if len(menu.views) > 32
    remove(menu.views, -1)
  endif
  setwinvar(menu.id, 'vimrc_preview_trail', {views: menu.views, history: menu.search_history,
    addresses: menu.address_history, query: query})
  try
    menu.browse.Move(menu.id, direction)
  finally
    if !empty(popup_getpos(menu.id))
      setwinvar(menu.id, 'vimrc_preview_trail', {})
    endif
  endtry
enddef

def Resume(menu: dict<any>, previous: number)
  var trail = getwinvar(previous, 'vimrc_preview_trail', {})
  if empty(trail)
    return
  endif
  menu.views = trail.views
  menu.search_history = trail.history
  menu.query_history = trail.history
  menu.address_history = trail.addresses
  var key = get(menu.browse, 'key', menu.path)
  var idx = indexof(menu.views, (_, view) => view.key ==# key
    && view.path ==# menu.path && view.query ==# trail.query)
  if idx >= 0
    var view = menu.views[idx]
    if view.digest ==# sha256(join(menu.lines, "\n"))
      menu.jumps = view.jumps
      Jumps.Move(menu, 0)
      return
    endif
  endif
  if !empty(trail.query)
    menu.find = Search.Index(menu.lines, trail.query, menu.lnum, menu.column, menu.folded)
    if menu.find.total > 0
      Search.Step(menu.lines, menu.find, 1)
      menu.lnum = menu.find.row
      menu.column = menu.find.column
      menu.selected = true
    endif
  endif
enddef

def InputKey(menu: dict<any>, key: string)
  if key ==# "\<Esc>"
    CancelInput(menu)
  elseif key ==# "\<CR>" || key ==# "\<kEnter>"
    if menu.line ? !empty(menu.address) : menu.find.total > 0
      View.RememberQuery(menu)
      FinishInput(menu)
      Render(menu.id, menu)
    elseif empty(menu.query)
      CancelInput(menu)
    endif
  elseif menu.line
    if index(VERTICAL, key) >= 0
      MoveAddress(menu, key)
    elseif View.RecallQuery(menu, key) || View.EditQuery(menu, key, true)
      ShowAddress(menu)
    endif
  elseif key ==# "\<Down>" || key ==# "\<C-N>"
    Step(menu, 1)
  elseif key ==# "\<Up>" || key ==# "\<C-P>"
    Step(menu, -1)
  elseif View.RecallQuery(menu, key) || View.EditQuery(menu, key)
    var saved = menu.saved
    menu.find = Search.Index(menu.lines, menu.query, saved.lnum, saved.column, menu.folded)
    if menu.find.total > 0
      Step(menu, 1)
    else
      # No stale target behind an empty or unmatched search.
      menu.lnum = saved.lnum
      menu.column = saved.column
      menu.first = saved.first
      menu.selected = saved.selected
      Render(menu.id, menu)
    endif
  endif
enddef

# The owning picker resolves its own window first. An autocommand handling
# the open can still redirect the edit or change the text under the mark.
def Place(menu: dict<any>, edit_color: bool)
  # An opening hook may change surrounding lines while leaving a duplicate
  # of the selected line at the same address. Check the whole snapshot.
  if !empty(&buftype) || expand('%:p') !=# menu.path || line('$') != len(menu.lines)
      || ((bufnr() != menu.buf || b:changedtick != menu.tick)
          && g:VimrcPreviewText(menu.path).lines !=# menu.lines)
    g:VimrcWarn('打开的内容已变化，未移动光标')
    return
  endif
  var column = edit_color ? menu.chip.token.start + 1 : menu.column
  normal! m'
  cursor(menu.lnum, column)
  normal! zvzz
  if edit_color
    # Hooks run as the selected file opens. Never start editing a different
    # token or reinterpret eight-digit 0x values under a new format setting.
    if line('.') != menu.lnum || col('.') != column || !Colors.Matches(menu)
      g:VimrcWarn('颜色或编辑状态已变化，请重新选择')
      return
    endif
    JVideColor
  endif
enddef

# Only a long color search owns a timer. The old popup can disappear
# between slices when the caller closes its list or changes files.
def FindColor(menu: dict<any>, job: dict<any>, timer: number = 0)
  if timer != menu.color_timer || empty(popup_getpos(menu.id))
    return
  endif
  menu.color_timer = 0
  if !Colors.Enabled(menu)
    if timer > 0
      Render(menu.id, menu)
    endif
    return
  endif
  var address = Colors.Next(menu, job)
  if !empty(address)
    Select(menu, address[0], address[1])
  elseif job.step <= len(menu.lines)
    if timer == 0
      popup_setoptions(menu.id, {title: ' 查找颜色… Esc 取消 '})
    endif
    menu.color_timer = timer_start(1, function(FindColor, [menu, job]))
  else
    if timer > 0
      Render(menu.id, menu)
    endif
    g:VimrcInfo('当前预览没有可用的颜色')
  endif
enddef

def Activate(menu: dict<any>, id: number, action: string)
  if has_key(menu, 'saved')
    InputKey(menu, action)
  elseif action ==# 'H'
    SelectHunk(menu)
  elseif action ==# '+' || action ==# '-'
    ResizeRange(menu, action ==# '+')
  elseif action ==# 'o'
    if menu.anchor > 0 && (menu.anchor != menu.lnum || menu.anchor_column != menu.column)
      var row = menu.anchor
      var column = menu.anchor_column
      Anchor(menu, menu.lnum, menu.column)
      Select(menu, row, column)
    endif
  elseif action ==# '/' || action ==# ':'
    StartInput(menu, action ==# ':')
  elseif action ==# "\<C-O>" || action ==# "\<C-R>"
    if Jumps.Move(menu, action ==# "\<C-O>" ? -1 : 1)
      # A search miss restored from the trail has no valid endpoint.
      if menu.anchor > 0 && menu.find.total == 0 && !empty(get(menu.find, 'query', ''))
        CancelRange(menu)
      else
        Render(id, menu)
      endif
    endif
  elseif action ==# 'zz' || action ==# 'zt' || action ==# 'zb'
    menu.first = action ==# 'zz' ? 0 : action ==# 'zt' ? menu.lnum : max([1, menu.lnum - menu.height + 1])
    Render(id, menu)
  elseif action ==# 'n' || action ==# 'N'
    Step(menu, action ==# 'n' ? 1 : -1)
  elseif action ==# '*' || action ==# '#'
    FindWord(menu, action ==# '*' ? 1 : -1)
  elseif action ==# 'c' || action ==# 'C'
    FindColor(menu, {direction: action ==# 'c' ? 1 : -1, row: menu.lnum, step: 0})
  elseif action ==# 'f' || action ==# 'F' || (action ==# 'y' && menu.anchor == 0)
    if Colors.Inspect(menu, action)
      menu.first = View.First(menu.lnum - 1, len(menu.lines), menu.height, menu.first - 1) + 1
      Render(id, menu)
    endif
  elseif action ==# '[' || action ==# ']'
    Browse(menu, action ==# ']' ? 1 : -1)
  elseif action ==# '.'
    Reset(menu)
  else
    Open(menu, id, action)
  endif
enddef

# Recheck the preview, even when the editor underneath is a tree or
# Finder buffer. Copy whole source lines, never clipped popup rows.
def Copy(menu: dict<any>, action: string): string
  if !g:VimrcLocalTerminal() || !Location.Readable(menu.path)
    return action ==# 'M' ? '片段不可复制' : action ==# 'y' ? '选区不可复制' : '位置不可复制'
  endif
  var current = g:VimrcPreviewText(menu.path)
  if current.lines !=# menu.lines
    return '预览已变化'
  endif
  if !empty(menu.chip)
    menu.chip.copied = false
  endif
  var modified = current.buf > 0 && getbufvar(current.buf, '&modified')
  if action ==# 'y' || action ==# 'M'
    var anchor = menu.anchor > 0 ? menu.anchor : menu.lnum
    var first = min([anchor, menu.lnum])
    var last = max([anchor, menu.lnum])
    if action ==# 'M'
      Location.CopyText(Location.Markdown(menu.path, menu.lines, first, last))
      return modified ? '已复制片段 · 未保存' : '已复制片段'
    endif
    Location.CopyText(join(menu.lines[first - 1 : last - 1], "\n") .. "\n")
    return printf('已复制 %d 行', last - first + 1)
  endif
  var command = action ==# 'R'
  Location.Copy(menu.path, menu.lnum, menu.column, command)
  if command && modified
    return '已复制命令 · 磁盘版'
  endif
  return command ? '已复制命令' : '已复制位置'
enddef

def Open(menu: dict<any>, id: number, action: string)
  if action ==# 'V' && menu.anchor > 0
    CancelRange(menu)
    return
  elseif menu.find.total == 0 && !empty(get(menu.find, 'query', ''))
    g:VimrcInfo('无匹配，请重新查找或按 . 复位')
    return
  endif
  if action ==# 'V'
    if menu.local_terminal && g:VimrcLocalTerminal()
      Anchor(menu, menu.lnum, menu.column)
      menu.first = View.First(menu.lnum - 1, len(menu.lines), menu.height, menu.first - 1) + 1
      Render(id, menu)
    endif
    return
  elseif action ==# 'Y' || action ==# 'R' || action ==# 'y' || action ==# 'M'
    var note = Copy(menu, action)
    popup_setoptions(id, {title: Header.CopyNotice(menu, note)})
    return
  endif
  if action ==# "\<C-L>" && has_key(menu.browse, 'Pick')
    var snapshot = g:VimrcPreviewText(menu.path)
    if snapshot.lines !=# menu.lines
      g:VimrcWarn('文件内容已变化，请重新预览')
    else
      snapshot.anchor = menu.anchor
      snapshot.anchor_column = menu.anchor_column
      menu.browse.Pick(id, menu.lnum, menu.column, snapshot)
    endif
    return
  endif
  var edit_color = action ==# 'e'
  if edit_color
    if empty(menu.chip) || !Colors.Enabled(menu)
      return
    elseif &lines < 18 || &columns < 52
      g:VimrcWarn('调色面板需要至少 52 列、18 行的弹窗空间')
      return
    endif
  elseif index(["\<CR>", "\<kEnter>", "\<C-V>", "\<C-X>", "\<C-T>"], action) < 0
    return
  endif
  var split = get({"\<C-V>": 'vsplit', "\<C-X>": 'split', "\<C-T>": 'tabedit'}, action, '')
  popup_close(id)
  var current = g:VimrcPreviewText(menu.path)
  if !empty(current.error)
    # Plain Enter must not create an empty buffer for a vanished file.
    g:VimrcWarn(current.error)
  elseif !edit_color && !menu.selected && menu.anchor == 0 && empty(split)
    # An ordinary Enter still reuses a newer live view.
    menu.Accept()
  elseif current.lines !=# menu.lines
    g:VimrcWarn('文件内容已变化，请重新预览')
  else
    menu.Accept(split, function(Place, [menu, edit_color]))
  endif
enddef

def Handle(menu: dict<any>, id: number, event: string): bool
  var align = menu.align
  if index(["\<Ignore>", "\<CursorHold>", "\<MouseMove>"], event) < 0
    menu.align = false
    if menu.color_timer > 0
      timer_stop(menu.color_timer)
      menu.color_timer = 0
      Render(id, menu)
      # Never apply a queued click, copy, edit or open to the old mark.
      if index(["\<Esc>", "\<C-C>", "\<CR>", "\<kEnter>", "\<C-T>", "\<C-V>", "\<C-X>",
          "\<C-L>", 'e', 'f', 'F', 'y', 'Y', 'R', 'V', 'M', 'o', '+', '-'], event) >= 0 || keytrans(event) =~# 'LeftMouse>$'
        return true
      endif
    endif
  endif
  if View.GuideKey(menu, id, event, Header.Guide(menu))
    return true
  endif
  # A queued HM, Hy or H CTRL-L must never fall through to the old mark
  # (often the line just before a pure deletion). Allow explicit recovery.
  if !empty(menu.hunk_error)
    if index(["\<Esc>", "\<C-C>", 'P', 'q', '[', ']', 'H', 'V', '/', ':'], event) < 0
      return true
    endif
    DismissHunkError(menu)
    if event ==# "\<Esc>"
      return true
    endif
  endif
  var wheel = keytrans(event)
  var scrolling = wheel =~# 'ScrollWheel\%(Up\|Down\)>$'
  var key = scrolling ? event : View.Pointer(menu, event, function(Pick, [menu]))
  if event ==# "\<LeftMouse>" && !get(menu.hit, 'picked', false)
    menu.hit.step = 0
  endif
  if has_key(menu, 'saved') && !scrolling && key !=# "\<C-C>"
    InputKey(menu, key)
  elseif align && index(['z', 'b', 't'], key) >= 0
    Activate(menu, id, 'z' .. key)
  elseif key ==# 'z'
    menu.align = true
  elseif key ==# "\<C-L>" && has_key(menu.browse, 'Pick')
    Open(menu, id, key)
  elseif key ==# "\<Esc>" && menu.anchor > 0
    CancelRange(menu)
  elseif index(["\<Esc>", "\<C-C>", "\<C-L>", 'P', 'q'], key) >= 0
    popup_close(id)
  elseif index(["\<CR>", "\<kEnter>", "\<C-V>", "\<C-X>", "\<C-T>", "\<C-O>", "\<C-R>",
      '.', '[', ']', '/', ':', 'n', 'N', '*', '#', 'c', 'C', 'f', 'F', 'y', 'e', 'Y', 'R', 'V', 'M', 'o', 'H',
      '+', '-'], key) >= 0
    Activate(menu, id, key)
  elseif key ==# 'J' || key ==# 'K'
      || (menu.anchor > 0 && (key ==# 'j' || key ==# 'k' || index(VERTICAL, key) >= 0))
    var row = MovedRow(menu, key)
    Select(menu, row, FirstColumn(menu, row))
  elseif index(["\<Left>", "\<Right>", "\<Tab>", "\<S-Tab>"], key) >= 0
    var text = menu.lines[menu.lnum - 1]
    var delta = key ==# "\<Right>" || key ==# "\<Tab>" ? 1 : -1
    var index = charidx(text, menu.column - 1) + delta
    var offset = index < 0 ? -1 : byteidx(text, index)
    if offset >= 0 && offset < strlen(text)
      Select(menu, menu.lnum, offset + 1)
    endif
  else
    var first = menu.first
    if scrolling
      menu.hit.step = 0
    endif
    if index(['j', "\<Down>", "\<C-N>"], key) >= 0 || wheel =~# 'ScrollWheelDown>$'
      first += 1
    elseif index(['k', "\<Up>", "\<C-P>"], key) >= 0 || wheel =~# 'ScrollWheelUp>$'
      first = max([1, first - 1])
    elseif key ==# "\<PageDown>" || key ==# "\<PageUp>"
      first = max([1, first + (key ==# "\<PageDown>" ? 1 : -1) * max([1, menu.height - 1])])
    elseif key ==# "\<Home>" || key ==# "\<End>"
      first = key ==# "\<Home>" ? 1 : len(menu.lines)
    endif
    if first != menu.first
      menu.first = first
      Render(id, menu)
    endif
  endif
  return true
enddef

# A separate, higher popup leaves the source picker and its query intact.
# The caller owns navigation and checks that its selection is still valid.
def g:VimrcShowTextPreview(path: string, lnum: number, column: number, Accept: func,
    label: string = '', browse: dict<any> = {}): number
  if &columns < 20 || &lines < 7
    g:VimrcWarn('请先扩大编辑窗口')
    return 0
  endif
  var snapshot = g:VimrcPreviewText(path)
  if !empty(snapshot.error)
    if !get(browse, 'quiet', false)
      g:VimrcWarn(snapshot.error)
    endif
    return 0
  endif
  var buf = snapshot.buf
  var row = max([1, min([len(snapshot.lines), lnum])])
  var text = snapshot.lines[row - 1]
  var col = SourceColumn(text, column)
  var history: list<string> = []
  var menu: dict<any> = {lines: snapshot.lines, buf: buf, tick: buf > 0 ? getbufvar(buf, 'changedtick') : 0,
    name: Card.Display(fnamemodify(path, ':~:.')), label: empty(label) ? '' : label .. ' · ',
    modified: buf > 0 && getbufvar(buf, '&modified') ? ' [+]' : '',
    path: path, lnum: row, column: col, original: [row, col], selected: false, first: 0,
    anchor: 0, anchor_column: 0, growth: {}, hunk_error: '',
    color_line: {}, color_timer: 0, chip: {}, has_colors: false,
    browse: browse, views: [], jumps: {entries: [], at: -1},
    find: {total: 0}, folded: [], query: '', caret: 0, query_history: history,
    local_terminal: g:VimrcLocalTerminal(), line: false, align: false, search_history: history, address_history: [],
    title_keys: Header.TITLE_KEYS, Activate: Activate, Accept: Accept}
  if get(browse, 'previous', 0) > 0
    Resume(menu, browse.previous)
  elseif menu.local_terminal && get(browse, 'anchor', 0) > 0 && browse.anchor <= len(snapshot.lines)
      && get(browse, 'digest', '') ==# sha256(join(snapshot.lines, "\n"))
    var at = get(browse, 'anchor_column', 0)
    Anchor(menu, browse.anchor, at > 0 ? SourceColumn(snapshot.lines[browse.anchor - 1], at)
      : FirstColumn(menu, browse.anchor))
  endif
  var id = popup_create([''], {filter: function(Handle, [menu]), zindex: 250, mapping: false,
    drag: false, wrap: false, scrollbar: false, border: [], highlight: 'Pmenu',
    moved: [line('.'), 0, col('$')]})
  try
    menu.id = id
    setwinvar(id, 'vimrc_text_preview', 1)
    View.SetupMenu(id, menu, function(Render, [id, menu]), true)
    if has('textprop')
      prop_type_add('JVidePickerIncSearch', {bufnr: winbufnr(id), highlight: 'IncSearch', priority: 30})
      prop_type_add('JVidePickerSearch', {bufnr: winbufnr(id), highlight: 'Search', priority: 15})
      prop_type_add('JVidePickerVisual', {bufnr: winbufnr(id), highlight: 'Visual', priority: 12})
    endif
    Render(id, menu)
  catch
    popup_close(id)
    throw 'JVide preview: ' .. v:exception
  endtry
  return id
enddef
