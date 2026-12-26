vim9script

import '../config/workbench/color_hover.vim' as Card
import '../config/core/color_text.vim' as Color

set nomore hidden
setlocal nonumber norelativenumber signcolumn=no nowrap
setline(1, ['颜色 🎨  #fbbf24', 'alpha = 0x80123456', 'rgb(167, 139, 250)']
  + repeat(['text'], 17) + ['#5eead4'])
cursor(1, 1)
redraw!

def Hit(win: number, n: number): dict<any>
  var buf = winbufnr(win)
  var token = Color.Scan(getbufline(buf, n)[0])[0]
  return {win: win, buf: buf, line: n, start: token.start, end: token.end, token: token, order: 'argb'}
enddef

def Check(win: number, n: number): list<string>
  var view = winsaveview()
  var original = [win_getid(), bufnr(), b:changedtick, undotree().seq_cur]
  var hit = Hit(win, n)
  var id = Card.Show(hit)
  assert_true(id > 0)
  if id <= 0
    return []
  endif
  assert_equal(id, Card.Id())
  assert_equal(1, getwinvar(id, 'jvide_color_hover'))
  var pos = popup_getpos(id)
  var area = getwininfo(win)[0]
  assert_true(pos.col >= area.wincol && pos.col + pos.width <= area.wincol + area.width)
  assert_true(pos.line >= area.winrow && pos.line + pos.height <= area.winrow + area.height)
  assert_false(has_key(popup_getoptions(id), 'filter'))
  assert_equal(0, pos.scrollbar)
  var first = screenpos(win, n, hit.start + 1)
  var last = screenpos(win, n, hit.end)
  assert_true(pos.line > last.row || pos.line + pos.height <= first.row)
  var caret = screenpos(win_getid(), line('.'), col('.'))
  assert_true(caret.row < pos.line || caret.row >= pos.line + pos.height
    || caret.col < pos.col || caret.col >= pos.col + pos.width)
  var buf = winbufnr(id)
  var rows = getbufline(buf, 1, '$')
  assert_equal(len(rows), pos.core_height)
  assert_true(max(mapnew(rows, (_, row) => strwidth(row))) <= pos.core_width)
  assert_equal(Color.Hex(hit.token.rgba), hlget(prop_list(1, {bufnr: buf})[0].type)[0].guibg)
  assert_equal(original, [win_getid(), bufnr(), b:changedtick, undotree().seq_cur])
  assert_equal(view, winsaveview())
  return rows
enddef

assert_equal(21.0, Color.Contrast([255, 255, 255], [0, 0, 0, 255]))
assert_equal(1.0, Color.Contrast([180, 120, 60], [180, 120, 60]))
const SOURCE = win_getid()
var rows = Check(SOURCE, 1)
assert_match('#fbbf24.*0xfbbf24', get(rows, 0, ''))
assert_match('rgb(251, 191, 36)', join(rows))
assert_match('背景对比.*点击色块调色', join(rows))
rows = Check(SOURCE, 2)
assert_match('#12345680.*0x80123456.*ARGB', get(rows, 0, ''))
assert_match('黑底 #091a2b.*白底 #8899aa', get(rows, 1, ''))
assert_match('A 50.2%', join(rows))
assert_equal(1, len(popup_list()))
# A cursor immediately below the first chip must remain visible. In a
# wide viewport the popup can shift a few cells to the right of it.
cursor(2, 18)
winrestview({topline: 1})
Check(SOURCE, 1)
cursor(21, 1)
redraw!
Check(SOURCE, 21)
popup_clear()
assert_equal(0, Card.Id())
Card.Close()
cursor(1, 1)
normal! zt
vertical new
redraw!
Check(SOURCE, 3)
Card.Close()
assert_equal([], popup_list())

# A narrow split needs a shorter footer, while a stale source window
# must never leave a popup on a different file.
setlocal nonumber norelativenumber signcolumn=no nowrap
setline(1, ['#11223380', 'code', 'tail'])
vertical resize 24
redraw!
var narrow = Hit(win_getid(), 1)
rows = Check(narrow.win, 1)
assert_match('点击调色', join(rows))
var keyboard = Card.Show(narrow, false)
var footer = getbufline(winbufnr(keyboard), '$')[0]
assert_match(':JVideColor', footer)
assert_notmatch('点击', footer)
Card.Close()
close!
assert_equal(0, Card.Show(narrow))
assert_equal([], popup_list())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
