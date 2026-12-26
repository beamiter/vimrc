vim9script

import './preview_search.vim' as Search

# A preview has its own jump list. Store only confirmed destinations, not
# the search index (up to 20,001 numbers) or the underlying snapshot.
export def Record(menu: dict<any>)
  if has_key(menu, 'saved')
    return
  endif
  var jumps = menu.jumps
  var mark = {lnum: menu.lnum, column: menu.column, selected: menu.selected,
    query: get(menu.find, 'query', ''), hit: get(menu.find, 'at', 0)}
  if jumps.at >= 0 && jumps.entries[jumps.at].mark ==# mark
    # Scrolling, resizing and cancelling a prompt keep the forward trail.
    jumps.entries[jumps.at].first = menu.first
    return
  endif
  if jumps.at + 1 < len(jumps.entries)
    remove(jumps.entries, jumps.at + 1, -1)
  endif
  add(jumps.entries, {mark: mark, first: menu.first})
  if len(jumps.entries) > 32
    remove(jumps.entries, 0)
  endif
  jumps.at = len(jumps.entries) - 1
enddef

# Resume only within the same immutable snapshot. In particular, a search
# with no hit must remain unopenable after moving back to it.
export def Move(menu: dict<any>, delta: number): bool
  var jumps = menu.jumps
  var next = jumps.at + delta
  if next < 0 || next >= len(jumps.entries)
    return false
  endif
  jumps.at = next
  var entry = jumps.entries[next]
  var mark = entry.mark
  menu.lnum = mark.lnum
  menu.column = mark.column
  menu.first = entry.first
  menu.selected = mark.selected
  menu.chip = {}
  if mark.query !=# get(menu.find, 'query', '')
    menu.find = empty(mark.query) ? {total: 0}
      : Search.Index(menu.lines, mark.query, menu.lnum, menu.column, menu.folded)
  endif
  if mark.hit > 0
    Search.Step(menu.lines, menu.find, mark.hit - menu.find.at)
  endif
  return true
enddef
