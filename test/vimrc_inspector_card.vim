vim9script

import '../config/workbench/inspector_card.vim' as Card

set nomore
assert_equal('', Card.Clip('长', 0))
assert_equal(1, strwidth(Card.Clip('长', 1)))
# The last visible cell belongs to 中 when there is no room for a suffix.
assert_equal(0, Card.Focus('aaa中文', 4, 4, 0).column)
assert_equal(4, Card.Focus('aaa中文', 4, 4, 2).column)
assert_equal(4, Card.Focus('aaa中文', 4, 4, 3).column)
assert_equal(0, Card.Focus('aaa中文', 4, 5, 4).column)
const SOURCE = win_getid()
const TEXT = ["a\t嘿é", repeat('界', 5000) .. '标' .. repeat('文', 100), '',
  '上下文', 'unsaved', 'six', 'seven', 'eight']
setline(1, TEXT)
cursor(5, 2)
const BUF = bufnr()
const TICK = b:changedtick
botright vnew
vertical resize 32
setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted nomodifiable
const PANEL = win_getid()
const OTHER = popup_create('not owned by the inspector', {hidden: true})
g:card_updates = 0
autocmd User JTermVim9PopupChanged g:card_updates += 1

def Check(row: number, column: number, glyph: string): number
  redraw
  var before = getcurpos(SOURCE)
  assert_true(Card.Show(SOURCE, '预览' .. repeat('文档', 48), row, column))
  redraw
  var ids = filter(popup_list(), (_, id) => getwinvar(id, 'vimrc_inspector_card', false))
  assert_equal(1, len(ids))
  var id = ids[0]
  assert_equal(1, getwinvar(id, 'jterm_native_popup'))
  assert_equal('hover', getwinvar(id, 'jterm_native_popup_kind'))
  assert_false(has_key(popup_getoptions(id), 'filter'))
  assert_equal([], getmatches(id))
  var p = popup_getpos(id)
  var xy = win_screenpos(SOURCE)
  assert_true(p.visible && p.scrollbar == 0)
  assert_true(p.col >= xy[1] && p.col + p.width <= xy[1] + winwidth(SOURCE))
  assert_true(p.line >= xy[0] && p.line + p.height <= xy[0] + winheight(SOURCE))
  var buf = winbufnr(id)
  var lines = getbufline(buf, 1, '$')
  assert_match(printf('^%d:%d  预览', row, column), lines[0])
  assert_true(indexof(lines, (_, text) => strwidth(text) > p.core_width) < 0)
  var selected = indexof(lines, (_, text) => text =~# '^▶')
  assert_true(selected > 0)
  var props = prop_list(selected + 1, {bufnr: buf})
  assert_equal(2, len(props))
  var focus = filter(props, (_, prop) => prop.type ==# 'VimrcInspectorIncSearch')[0]
  assert_equal(glyph, strpart(lines[selected], focus.col - 1, focus.length))
  assert_equal(before, getcurpos(SOURCE))
  assert_equal(TICK, getbufvar(BUF, 'changedtick'))
  assert_equal(PANEL, win_getid())
  return id
enddef

var first = Check(1, 3, '嘿')
assert_equal(1, g:card_updates)
assert_match('unsaved', join(getbufline(winbufnr(first), 1, '$')))
Check(1, 7, 'é')
assert_equal({}, popup_getpos(first))
var deep = Check(2, 15001, '标')
assert_match('….*标.*…', join(getbufline(winbufnr(deep), 1, '$')))
Check(3, 1, ' ')
Card.Close()
Card.Close()
assert_equal([OTHER], popup_list())

# A compact window still fits a heading and target row. A smaller window
# drops the old preview rather than covering the inspector or a sibling.
botright new
win_gotoid(PANEL)
win_execute(SOURCE, 'vertical resize 24 | resize 4')
assert_equal([24, 4], [winwidth(SOURCE), winheight(SOURCE)])
Check(8, 1, 'e')
win_execute(SOURCE, 'vertical resize 22')
assert_false(Card.Show(SOURCE, '', 1, 1))
assert_equal([OTHER], popup_list())
assert_false(Card.Show(PANEL, '', 1, 1))
assert_false(Card.Show(0, '', 1, 1))
assert_equal(TEXT, getbufline(BUF, 1, '$'))
assert_equal([OTHER], popup_list())
popup_close(OTHER)
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
