vim9script

import '../config/core/color_text.vim' as Color
import '../config/workbench/inspector_card.vim' as Card

set nomore hidden

def Chips(win: number, n: number = 1): list<dict<any>>
  return filter(prop_list(n, {bufnr: winbufnr(win)}),
    (_, p) => get(p, 'type', '') =~# '^JVide\%(Finder\|Preview\)Color')
enddef

def Values(win: number, n: number = 1): list<string>
  var line = getbufline(winbufnr(win), n)[0]
  return mapnew(Chips(win, n), (_, p) => strpart(line, p.col - 1, p.length))
enddef

def BG(win: number, i: number = 0): string
  return hlget(Chips(win)[i].type)[0].guibg
enddef

# Popup marks are byte-indexed in the displayed text, including the
# gutter, expanded tabs, escaped control bytes and multibyte glyphs.
var source = "中\t\x01文 rgb(1,\t2, 3) 0x801234ab #0cf"
var prefix = '> 9 │ '
var row = {source: source, prefix: prefix}
var id = popup_create([prefix .. Card.Display(source)], {wrap: false})
var dest = winbufnr(id)
var old = getcurpos()
prop_type_add('TestFocus', {bufnr: dest, highlight: 'IncSearch', priority: 30})
prop_add(1, 1, {type: 'TestFocus', length: 1, bufnr: dest})
assert_false(g:JVidePreviewSwatches(win_getid(), [row], 'preview'))
assert_true(g:JVidePreviewSwatches(id, [row], 'preview'))
assert_equal(['rgb(1,  2, 3)', '0x801234ab', '#0cf'], Values(id))
assert_equal('#010203', BG(id))
assert_equal(Color.Hex(Color.Blend([18, 52, 171, 128], Color.Background())), BG(id, 1))
assert_equal('#00ccff', BG(id, 2))
assert_equal(14, prop_type_get(Chips(id)[0].type, {bufnr: dest}).priority)
assert_equal({}, prop_type_get(Chips(id)[0].type))
g:jvide_color_0x_order = 'rgba'
assert_true(g:JVidePreviewSwatches(id, [row], 'preview'))
assert_equal(Color.Hex(Color.Blend([128, 18, 52, 171], Color.Background())), BG(id, 1))
assert_equal(4, len(prop_list(1, {bufnr: dest})))
unlet g:jvide_color_0x_order

# A Finder popup keeps raw tabs and can contain undisplayed text to the
# right of the visible area. A second preview must not recolor either.
var left = repeat('例', 130)
var visible = "中\t#abc 0x123456     #aabbcc"
var finder = popup_create(['…' .. visible], {wrap: false, maxwidth: 26})
var clipped = {source: left .. visible, offset: strlen(left) - strlen('…')}
assert_true(g:JVidePreviewSwatches(finder, [clipped], 'finder'))
assert_equal(['#abc', '0x123456'], Values(finder))
# Measure the last literal byte in the popup, independent of the
# current window's shorter tab stops. Paint it once it fits exactly.
var tabbed = "\t#123456"
var narrow = popup_create([tabbed], {wrap: false, maxwidth: 14})
win_execute(narrow, 'setlocal tabstop=8')
setlocal tabstop=4
assert_false(g:JVidePreviewSwatches(narrow, [{source: tabbed}], 'finder'))
popup_setoptions(narrow, {maxwidth: 15, minwidth: 15})
assert_true(g:JVidePreviewSwatches(narrow, [{source: tabbed}], 'finder'))
assert_equal(['#123456'], Values(narrow))
popup_close(narrow)
setlocal tabstop<
var other = popup_create(['#feb'], {wrap: false})
assert_true(g:JVidePreviewSwatches(other, [{source: '#feb'}], 'preview'))
assert_equal('#ffeebb', BG(other))
assert_equal('#aabbcc', BG(finder))
assert_equal('#010203', BG(id))
assert_equal(old, getcurpos())
assert_equal([], Chips(win_getid()))

# Toggling off removes only swatches, even if the content has not changed.
g:jvide_color_preview = false
assert_false(g:JVidePreviewSwatches(id, [row], 'preview'))
assert_equal(['TestFocus'], mapnew(prop_list(1, {bufnr: dest}), (_, p) => p.type))
unlet g:jvide_color_preview
b:jvide_color_preview = false
assert_true(g:JVidePreviewColorsEnabled(0))
assert_false(g:JVidePreviewSwatches(id, [row], 'preview', bufnr()))
unlet b:jvide_color_preview
b:vimrc_large_file = true
assert_false(g:JVidePreviewColorsEnabled(bufnr()))
unlet b:vimrc_large_file
setlocal binary
assert_false(g:JVidePreviewColorsEnabled(bufnr()))
setlocal nobinary
if exists('+key')
  setlocal key=test
  assert_false(g:JVidePreviewColorsEnabled(bufnr()))
  setlocal key=
endif
assert_true(g:JVidePreviewColorsEnabled(bufnr()))
popup_close(finder)
popup_close(other)
assert_false(g:JVidePreviewSwatches(finder, [clipped], 'finder'))

# Preserve lexical context outside the excerpt. Neither half a color nor
# the suffix of an identifier is a valid color even if it looks like one.
for [line, shown] in [['#abc123', '#abc…'], ['#abc123x', '#abc123…'],
    ['#fff' .. repeat(' ', 8189), '#fff'], ['#f00', '#0f0']]
  popup_settext(id, [shown])
  assert_false(g:JVidePreviewSwatches(id, [{source: line}], 'preview'), shown)
  assert_equal([], Chips(id))
endfor
source = repeat('#111 ', 1500) .. "中\t#abc 0xffccee #abc" .. repeat(' ', 400)
var col = stridx(source, '0xff') + 4
var focus = Card.Focus(source, col, 34)
popup_settext(id, [prefix .. focus.text])
assert_true(g:JVidePreviewSwatches(id,
  [{source: source, prefix: prefix, column: col, offset: focus.offset}], 'preview'))
assert_equal(['#abc', '0xffccee', '#abc'], Values(id))
popup_close(id)

# Retain a finite palette on a dense page. Closed popups release slots
# for reuse and a single repeated color can be marked at most 256 times.
var lines = mapnew(range(24), (_, i) => join(mapnew(range(7),
  (_, j) => printf('#%06x', i * 7 + j))))
id = popup_create(lines, {wrap: false})
var size = popup_getpos(id).core_height
assert_true(g:JVidePreviewSwatches(id, mapnew(lines, (_, line) => ({source: line})), 'preview'))
assert_equal(min([128, size * 7]), len(prop_type_list({bufnr: winbufnr(id)})))
# During ] / [ navigation the next preview paints before its predecessor
# closes. Neither full palette can borrow a live highlight name.
var swapped = reverse(copy(lines))
var next = popup_create(swapped, {wrap: false})
assert_true(g:JVidePreviewSwatches(next, mapnew(swapped, (_, line) => ({source: line})), 'preview'))
assert_equal(min([128, size * 7]), len(prop_type_list({bufnr: winbufnr(next)})))
assert_equal('#000000', BG(id))
assert_equal(swapped[0][: 6], BG(next))
popup_close(id)
id = next
lines = repeat([repeat('#abc ', 15)], 24)
popup_settext(id, lines)
assert_true(g:JVidePreviewSwatches(id, mapnew(lines, (_, line) => ({source: line})), 'preview'))
assert_equal(min([256, size * 15]), len(prop_list(1, {bufnr: winbufnr(id), end_lnum: -1})))
popup_close(id)
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
