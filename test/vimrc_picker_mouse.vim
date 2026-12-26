vim9script

set nomore mouse=a
const FILE = tempname()
const SOURCE = '品牌色 = 0x38bdf8, #fff'
writefile([SOURCE], FILE)
execute 'edit ' .. fnameescape(FILE)
cursor(1, 15)
redraw!
const ORIGIN = [line('.'), col('.'), b:changedtick, undotree().seq_cur]

def Picker(): number
  return get(filter(popup_list(), (_, id) => getwinvar(id, 'jvide_color_picker', false)), 0, 0)
enddef

def Row(n: number): string
  return getbufline(winbufnr(Picker()), n)[0]
enddef

# Rows match Vim line numbers. Offsets are zero-based screen cells.
def Mouse(key: string, row: number, offset: number)
  var pos = popup_getpos(Picker())
  test_setmouse(pos.core_line + row - 1, pos.core_col + offset)
  feedkeys(key, 'xt')
enddef

def Click(row: number, offset: number)
  Mouse("\<LeftMouse>", row, offset)
  Mouse("\<LeftRelease>", row, offset)
enddef

JVideColor
assert_match('复制 y.*重置 r.*取消 Esc.*应用 Enter', Row(14))
assert_equal(52, strwidth(Row(14)))
# The release of the click which opened the panel is harmless.
Mouse("\<LeftRelease>", 14, 44)
assert_true(Picker() > 0)
Mouse("\<MouseMove>", 14, 4)
assert_equal(ORIGIN, [line('.'), col('.'), b:changedtick, undotree().seq_cur])
# A drag stays in the initial channel, even across other controls.
Mouse("\<2-LeftMouse>", 4, 9)
assert_match('0x00bdf8', Row(10))
Mouse("\<2-LeftDrag>", 6, 51)
Mouse("\<2-LeftRelease>", 14, 43)
assert_match('0xffbdf8', Row(10))
Mouse("\<3-ScrollWheelDown>", 4, 23)
assert_match('0xfebdf8', Row(10))
Mouse("\<ScrollWheelUp>", 4, 23)
Click(11, 13)
assert_match('^>  rgb(255, 189, 248)', Row(11))
setreg('"', 'untouched')
# Cross-button release, or dragging away and back, cancels a press.
Mouse("\<LeftMouse>", 14, 3)
Mouse("\<LeftRelease>", 14, 45)
Mouse("\<LeftMouse>", 14, 4)
Mouse("\<LeftDrag>", 14, 21)
Mouse("\<LeftRelease>", 14, 4)
assert_equal('untouched', getreg('"'))
Mouse("\<LeftMouse>", 14, 3)
assert_equal('untouched', getreg('"'))
Mouse("\<LeftRelease>", 14, 6)
assert_equal('rgb(255, 189, 248)', getreg('"'))
assert_match('已复制', Row(13))
# A configured clipboard receives only the explicit output, on release.
const CLIP = tempname() .. '/autoload'
mkdir(CLIP, 'p')
writefile(['vim9script', 'export def CopyText(text: string): bool',
  '  add(g:copies, text)', '  setreg(''"'', text, ''v'')', '  return true', 'enddef'],
  CLIP .. '/simpleclipboard.vim')
execute 'source ' .. fnameescape(CLIP .. '/simpleclipboard.vim')
g:copies = []
Mouse("\<LeftMouse>", 14, 5)
assert_equal([], g:copies)
Mouse("\<LeftRelease>", 14, 5)
assert_equal(['rgb(255, 189, 248)'], g:copies)
delete(fnamemodify(CLIP, ':h'), 'rf')
Click(14, 16)
assert_match('^>  0x38bdf8', Row(10))
Click(7, 9)
assert_match('^>  0x0038bdf8', Row(10))
Click(14, 30)
assert_equal(0, Picker())
assert_equal(ORIGIN, [line('.'), col('.'), b:changedtick, undotree().seq_cur])
assert_equal(SOURCE, getline(1))

# Clicking outside is a cancel, not a change to the source position.
JVideColor
Click(6, 9)
Mouse("\<LeftMouse>", 1, -3)
assert_true(Picker() > 0)
Mouse("\<LeftRelease>", 1, -3)
assert_equal(0, Picker())
assert_equal(ORIGIN, [line('.'), col('.'), b:changedtick, undotree().seq_cur])

# A count prefix from Vim's mousetime must not swallow the action.
JVideColor
Click(5, 51)
Mouse("\<2-LeftMouse>", 14, 40)
assert_equal(SOURCE, getline(1))
Mouse("\<2-LeftRelease>", 14, 46)
assert_equal(0, Picker())
assert_equal('品牌色 = 0x38fff8, #fff', getline(1))
undo
assert_equal(SOURCE, getline(1))
assert_false(&modified)

# The narrow layout has less padding but preserves every hit target.
set columns=52 lines=18
redraw!
cursor(1, 15)
JVideColor
assert_equal(44, strwidth(Row(14)))
Click(4, 9)
Click(14, 43)
assert_equal('品牌色 = 0x00bdf8, #fff', getline(1))
assert_equal(0, Picker())
delete(FILE)
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
