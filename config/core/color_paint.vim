vim9script

import './color_text.vim' as Color

# Reuse a bounded set of highlight names across edits. Vim does not reclaim
# highlight IDs after :highlight clear.
const LIMIT = 256
const MAX_MARKS = 512
const SELECTING = "^[vVsS\<C-V>\<C-S>]"
var slots: dict<string> = {}
var painted: dict<any> = {}
var parsed: dict<any> = {}
var groups: list<string> = []
var trial: dict<any> = {}
var pending = -1

def Cube(c: number): number
  return c < 48 ? 0 : c < 115 ? 1 : (c - 35) / 40
enddef

export def Paint(name: string, rgb: list<number>)
  # Pick whichever ink has the higher contrast ratio, including at the
  # middle of a slider where a fixed foreground can disappear.
  var dark = Color.Luminance(rgb) > sqrt(0.0525) - 0.05
  var index = 16 + 36 * Cube(rgb[0]) + 6 * Cube(rgb[1]) + Cube(rgb[2])
  execute printf('highlight %s gui=NONE guibg=%s guifg=%s cterm=NONE ctermbg=%d ctermfg=%d',
    name, Color.Hex(rgb), dark ? '#000000' : '#ffffff', index, dark ? 16 : 231)
enddef

export def Notify()
  # The native renderer caches resolved highlight IDs, including those in
  # popup properties. Invalidate them in the same batch as the source marks.
  if exists('#User#JTermVim9RenderInvalidate')
    doautocmd <nomodeline> User JTermVim9RenderInvalidate
  endif
enddef

def Assign(colors: dict<list<number>>): bool
  filter(slots, (hex, _) => has_key(colors, hex))
  if len(slots) == len(colors)
    return false
  endif
  var used: dict<bool> = {}
  for name in values(slots)
    used[name] = true
  endfor
  var i = 0
  for [hex, rgb] in items(colors)
    if has_key(slots, hex)
      continue
    endif
    while i < len(groups) && has_key(used, groups[i])
      i += 1
    endwhile
    var name = 'JVideColorChip' .. i
    slots[hex] = name
    Paint(name, rgb)
    if i == len(groups)
      if empty(prop_type_get(name))
        prop_type_add(name, {highlight: name, combine: false, priority: 25, override: mode() !~# SELECTING})
      endif
      add(groups, name)
    endif
    i += 1
  endfor
  return true
enddef

# Only walk folded windows line by line. A closed fold can span the entire
# file, even when there are just two source lines on screen.
def Ranges(): list<list<number>>
  var spans: list<list<number>> = []
  var first = line('w0')
  var at = first
  var last = line('w$')
  # A split can have no measured bottom row until its first redraw.
  if last < first
    last = line('$')
  endif
  var room = winheight(0)
  while at <= last && room > 0
    room -= 1
    var endFold = foldclosedend(at)
    if endFold < 0
      at += 1
    else
      if first < at
        add(spans, [first, at - 1])
      endif
      at = endFold + 1
      first = at
    endif
  endwhile
  if first < at
    add(spans, [first, at - 1])
  endif
  return spans
enddef

def Viewports(): dict<any>
  var result: dict<any> = {}
  for info in getwininfo()
    var buf = info.bufnr
    if info.tabnr != tabpagenr() || !empty(getbufvar(buf, '&buftype'))
      continue
    endif
    if !has_key(result, buf)
      var enabled = get(g:, 'jvide_color_preview', true) && getbufvar(buf, 'jvide_color_preview', true)
        && !getbufvar(buf, '&binary') && !getbufvar(buf, 'vimrc_large_file', false)
      # Undo restores text properties even after a toggle. Keep cleaning
      # these buffers without parsing any more source text.
      if !enabled && !getbufvar(buf, 'jvide_color_marked', false)
        continue
      endif
      result[buf] = {tick: getbufvar(buf, 'changedtick'), spans: [], enabled: enabled}
    endif
    if info.botline >= info.topline && info.botline - info.topline < info.height
      add(result[buf].spans, [info.topline, info.botline])
    elseif info.winid == win_getid()
      extend(result[buf].spans, Ranges())
    else
      var ranges = win_execute(info.winid, 'echo json_encode(' .. expand('<SID>') .. 'Ranges())')
      extend(result[buf].spans, json_decode(ranges))
    endif
  endfor
  return result
enddef

def Scan(buf: number, view: dict<any>, colors: dict<list<number>>, bg: list<number>, order: string,
    cache: dict<any>)
  var seen: dict<bool> = {}
  var count = 0
  for [first, last] in view.spans
    var n = first - 1
    for text in getbufline(buf, first, last)
      n += 1
      if strlen(text) > 8192 || has_key(seen, n)
        continue
      endif
      seen[n] = true
      # Retain only matches on this frame's visible lines. An edit or
      # slider drag should not reparse every CSS declaration on screen.
      var key = order .. text
      var tokens = has_key(parsed, key) ? parsed[key] : Color.Scan(text, order, MAX_MARKS)
      if !empty(tokens)
        cache[key] = tokens
      endif
      for token in tokens
        count += 1
        if count > MAX_MARKS
          return
        endif
        var rgba = token.rgba
        if !empty(trial) && trial.buf == buf && trial.tick == view.tick
            && trial.line == n && trial.start == token.start && !empty(popup_getpos(trial.id))
          rgba = trial.rgba
        endif
        var rgb = Color.Blend(rgba, bg)
        var hex = Color.Hex(rgb)
        if !has_key(colors, hex) && len(colors) >= LIMIT
          continue
        endif
        colors[hex] = rgb
        if !has_key(view.byLine, n)
          view.byLine[n] = []
        endif
        add(view.byLine[n], token)
        if !has_key(view.positions, hex)
          view.positions[hex] = []
        endif
        add(view.positions[hex], [n, token.start + 1, n, token.end + 1])
      endfor
    endfor
  endfor
enddef

def Erase(buf: number, spans: list<any>): bool
  var removed = 0
  if bufloaded(buf) && !empty(groups)
    var options = {bufnr: buf, types: groups, all: true}
    for [first, last] in spans
      removed += prop_remove(options, first, last)
    endfor
  endif
  return removed > 0
enddef

def Update(theme: bool = false)
  var nextView = Viewports()
  var colors: dict<list<number>> = {}
  var bg = Color.Background()
  var order = Color.Order()
  var old = painted
  var cache: dict<any> = {}
  for [buf, view] in items(nextView)
    view.positions = {}
    view.byLine = {}
    view.order = order
    if view.enabled
      Scan(str2nr(buf), view, colors, bg, order, cache)
    endif
  endfor
  parsed = cache
  if old ==# nextView
    if theme
      Notify()
    endif
    return
  endif
  var refreshTheme = Assign(colors) || theme
  var changed = false
  for [buf, view] in items(old)
    if !has_key(nextView, buf) || nextView[buf].spans != view.spans
      changed = Erase(str2nr(buf), view.spans) || changed
    endif
  endfor
  for [buf, view] in items(nextView)
    if get(old, buf, {}) ==# view
      continue
    endif
    var id = str2nr(buf)
    # Undo and line insertions may restore or move a mark. Always reconcile
    # the new viewport, including lines that no longer contain any colors.
    if getbufvar(id, 'jvide_color_marked', false)
      changed = Erase(id, view.spans) || changed
    endif
    for [hex, locations] in items(view.positions)
      prop_add_list({bufnr: id, type: slots[hex]}, locations)
    endfor
    if !empty(view.positions)
      changed = true
      setbufvar(id, 'jvide_color_marked', true)
    endif
  endfor
  painted = nextView
  if exists('*g:JVideColorPointer')
    g:JVideColorPointer(!empty(slots))
  endif
  if refreshTheme
    Notify()
  elseif changed && exists('#User#JTermVim9PopupChanged')
    doautocmd <nomodeline> User JTermVim9PopupChanged
  endif
enddef

# Mouse input must match a chip that was actually painted, including the
# viewport limits. Reuse the parser's byte spans without scanning on motion.
export def At(buf: number, lnum: number, column: number): dict<any>
  var view = get(painted, buf, {})
  if empty(view) || !has_key(view.byLine, lnum) || view.tick != getbufvar(buf, 'changedtick')
      || !getbufvar(buf, 'jvide_color_preview', true) || getbufvar(buf, 'vimrc_large_file', false)
      || getbufvar(buf, '&binary') || !empty(getbufvar(buf, '&buftype')) || view.order !=# Color.Order()
    return {}
  endif
  for token in view.byLine[lnum]
    if token.start >= column
      break
    endif
    if token.start < column && column <= token.end
      for prop in prop_list(lnum, {bufnr: buf})
        if prop.col == token.start + 1 && prop.length == token.end - token.start
            && get(prop, 'type', '') =~# '^JVideColorChip\d\+$'
          return {buf: buf, tick: view.tick, line: lnum, start: token.start,
            end: token.end, order: view.order, token: token}
        endif
      endfor
    endif
  endfor
  return {}
enddef

export def Preview(state: dict<any>)
  trial = empty(state) ? {} : {buf: state.buf, tick: state.tick, start: state.token.start,
    line: state.line, id: state.id, rgba: copy(state.rgba)}
  Update(!empty(state))
enddef

def Flush()
  pending = -1
  Update()
enddef

def Queue()
  if pending < 0 && (get(g:, 'jvide_color_preview', true) || get(b:, 'jvide_color_marked', false))
    pending = timer_start(28, (_) => Flush())
  endif
enddef

export def Stop()
  if pending >= 0
    timer_stop(pending)
    pending = -1
  endif
  for [buf, view] in items(painted)
    Erase(str2nr(buf), view.spans)
  endfor
  painted = {}
  parsed = {}
  slots = {}
enddef

export def Refresh()
  var had = !empty(slots)
  Stop()
  Update()
  if had && empty(slots)
    Notify()
  endif
enddef

export def Toggle()
  g:jvide_color_preview = !get(g:, 'jvide_color_preview', true)
  Refresh()
  echo g:jvide_color_preview ? '已开启颜色预览' : '已关闭颜色预览'
enddef

# A chip needs override on the cursor line. Yield it to Vim's own
# selection colors during Visual/Select mode, including mouse drags.
def Mode()
  if (v:event.old_mode =~# SELECTING) != (v:event.new_mode =~# SELECTING)
    for group in groups
      prop_type_change(group, {override: v:event.new_mode !~# SELECTING})
    endfor
  endif
enddef

augroup jvide_color_preview
  autocmd!
  autocmd VimEnter,BufWinEnter,BufWinLeave,WinEnter,TabEnter,WinScrolled,VimResized,TextChanged,TextChangedI,TextChangedP,InsertLeave * Queue()
  autocmd ModeChanged * Mode()
  autocmd ColorScheme * Refresh()
  autocmd User VimrcLargeFileChanged Queue()
  autocmd VimLeavePre * Stop()
augroup END
