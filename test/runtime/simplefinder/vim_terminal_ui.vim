vim9script

set nocompatible encoding=utf-8 nomore noswapfile hidden mouse=a columns=120 lines=28
const RUNTIME = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
g:simplefinder_terminal_ui = 1
g:simplefinder_preview = 0
g:simplefinder_panel_width = 32
runtime plugin/simplefinder.vim

# The runtime suite stages the plugin without a vimrc. Stand in for the
# shared JVide view, close history and terminal mouse handlers.
g:restored = []
g:closed = []
def g:VimrcRestoreBufferView()
  add(g:restored, [win_getid(), bufnr()])
  cursor(8, 4)
enddef
def g:VimrcCloseBuffer(target: number)
  if getbufvar(target, 'pending', false)
    throw 'Remote write pending'
  endif
  add(g:closed, target)
  execute 'bdelete ' .. target
enddef
def g:VimrcFinderClicks(): bool
  return exists('##KeyInputPre')
enddef
nnoremap <silent> <LeftRelease> <LeftRelease><Cmd>call simplefinder#PanelRelease()<CR>
nnoremap <silent> <ScrollWheelDown> <Cmd>call simplefinder#PanelWheel(1)<CR>
nnoremap <silent> <ScrollWheelUp> <Cmd>call simplefinder#PanelWheel(-1)<CR>

const TMP = tempname()
mkdir(TMP)
execute 'cd ' .. fnameescape(TMP)
for name in ['owner.txt', '邻居[1].txt', 'hidden.txt', 'closed.txt']
  writefile(repeat(['中文abc'], 10), name)
endfor
edit hidden.txt
var hidden = bufnr()
edit owner.txt
var owner = win_getid()
var original = bufnr()
cursor(2, 7)
execute 'vsplit ' .. fnameescape('邻居[1].txt')
var peer = win_getid()
var shared = bufnr()
setline(7, '中文unsaved')
cursor(7, 4)
win_gotoid(owner)
setline(1, 'unsaved')
var layout = winlayout()

# A regular local split wins even with 'nohidden' and two edited files.
set nohidden
for command in ['SimpleFinderBuffers 邻居', 'SimpleFinderRecent 邻居']
  execute command
  assert_match('邻居', getline(4))
  feedkeys("\<CR>", 'xt')
  assert_equal([peer, 7, 4], [win_getid(), line('.'), col('.')])
  assert_equal(layout, winlayout())
  assert_equal('中文unsaved', getline(7))
  win_gotoid(owner)
  assert_equal([original, 2, 7], [bufnr(), line('.'), col('.')])
  assert_equal('unsaved', getline(1))
endfor
set hidden
SimpleFinderBuffers 邻居
feedkeys("\<C-v>", 'xt')
assert_equal(3, winnr('$'))
assert_equal(shared, bufnr())
close
SimpleFinderBuffers 邻居:3:4
feedkeys("\<CR>", 'xt')
assert_equal([owner, 3, 4], [win_getid(), line('.'), col('.')])
assert_equal([7, 4], getcurpos(peer)[1 : 2])
SimpleFinderBuffers 邻居
feedkeys("\<CR>", 'xt')
assert_equal([owner, 3, 4], [win_getid(), line('.'), col('.')])
assert_equal([], g:restored)

SimpleFinderBuffers hidden
feedkeys("\<CR>", 'xt')
assert_equal([[owner, hidden]], g:restored)
assert_equal([8, 4], getcurpos()[1 : 2])
SimpleFinderRecent owner
feedkeys("\<CR>", 'xt')
assert_equal([owner, original], g:restored[1])
assert_equal('unsaved', getline(1))

# Previews cannot take focus. An explicit opt-out uses the original window.
setwinvar(peer, '&previewwindow', 1)
SimpleFinderBuffers 邻居
feedkeys("\<CR>", 'xt')
assert_equal([owner, shared], [win_getid(), bufnr()])
setwinvar(peer, '&previewwindow', 0)
execute 'buffer ' .. original
var restores = len(g:restored)
g:simplefinder_terminal_ui = 0
SimpleFinderBuffers 邻居
assert_equal('', maparg('<2-LeftMouse>', 'n'))
feedkeys("\<CR>", 'xt')
assert_equal([owner, shared], [win_getid(), bufnr()])
assert_equal(restores, len(g:restored))
execute 'buffer ' .. original
g:simplefinder_terminal_ui = 1

# An editor in another tab must keep its own view and stay in that tab.
tabnew
var other = win_getid()
SimpleFinderBuffers 邻居
feedkeys("\<CR>", 'xt')
assert_equal([other, shared], [win_getid(), bufnr()])
assert_equal([7, 4], getcurpos(peer)[1 : 2])
tabclose

badd closed.txt
var closed = bufnr('closed.txt')
setbufvar(closed, 'pending', true)
SimpleFinderBuffers closed
var panel = win_getid()
feedkeys("\<C-d>", 'xt')
assert_match('Remote write pending', getline('$'))
assert_true(buflisted(closed))
setbufvar(closed, 'pending', false)
feedkeys("\<C-d>", 'xt')
assert_equal([closed], g:closed)
assert_false(buflisted(closed))
assert_equal(panel, win_getid())
feedkeys("\<Esc>", 'xt')
SimpleFinderBuffers owner
feedkeys("\<C-d>", 'xt')
assert_match('Unsaved changes', getline('$'))
assert_equal([closed], g:closed)
feedkeys("\<Esc>", 'xt')

# Match properties use the full filename's indices even when the panel
# only has room for a short suffix. The actual buffer name stays intact.
var deep = repeat('很长的路径/', 8) .. '订单.txt'
execute 'badd ' .. fnameescape(deep)
SimpleFinderBuffers 订单:2:4
assert_match('^▸  ….*订单\.txt:2:4$', getline(4))
assert_true(strdisplaywidth(getline(4)) <= winwidth(0))
var marks = prop_list(4, {types: ['sf_match']})
assert_equal(['订', '单'], mapnew(marks, (_, p) => strpart(getline(4), p.col - 1, p.length)))
feedkeys("\<Esc>", 'xt')
assert_true(buflisted(deep))

# Simulate leaving the press cell and returning before release. A motion
# event that stays within the same cell is common on a real pointer tap.
def DragBack(row: number, col: number)
  test_setmouse(row, col)
  feedkeys("\<LeftMouse>", 'xt')
  test_setmouse(row, col - 1)
  feedkeys("\<LeftDrag>", 'xt')
  test_setmouse(row, col)
  feedkeys("\<LeftDrag>\<LeftRelease>", 'xt')
enddef

if exists('##KeyInputPre') && exists('*test_setmouse')
  # Scroll a disk preview right to either edge. The next report in the
  # opposite direction must work even after a burst of excess wheel input.
  writefile(mapnew(range(1, 68), (_, n) => printf('中文 %03d', n)), 'scroll.txt')
  badd scroll.txt
  g:simplefinder_preview = 1
  for side in ['left', 'right']
    g:simplefinder_position = side
    SimpleFinderBuffers scroll:33:1
    redraw!
    var id = popup_list()[0]
    var pos = popup_getpos(id)
    var title = popup_getoptions(id).title
    var start = getbufline(winbufnr(id), 1, '$')
    var results = getline(1, '$')
    assert_match('scroll.txt:33:1.*–.*/68', title)
    test_setmouse(pos.core_line + 1, pos.core_col + 2)
    feedkeys(repeat("\<ScrollWheelUp>", 40), 'xt')
    assert_equal(['中文 001'], getbufline(winbufnr(id), 1))
    assert_match('↓ 点击复位', popup_getoptions(id).title)
    feedkeys("\<ScrollWheelDown>", 'xt')
    assert_equal(['中文 002'], getbufline(winbufnr(id), 1))
    feedkeys(repeat("\<PageDown>", 10), 'xt')
    assert_equal(['中文 068'], getbufline(winbufnr(id), '$'))
    feedkeys("\<ScrollWheelUp>", 'xt')
    assert_equal(['中文 067'], getbufline(winbufnr(id), '$'))
    assert_match('↑ 点击复位', popup_getoptions(id).title)
    DragBack(pos.line, pos.core_col + 2)
    assert_equal(['中文 067'], getbufline(winbufnr(id), '$'))
    feedkeys("\<LeftMouse>\<LeftDrag>\<LeftRelease>", 'xt')
    assert_equal(start, getbufline(winbufnr(id), 1, '$'))
    assert_equal(title, popup_getoptions(id).title)
    assert_equal(results, getline(1, '$'))
    assert_false(bufloaded('scroll.txt'))

    # At either side of the screen, the second cell of 文 must map to
    # byte four. A drag, query edit or intervening redraw cancels a pick.
    var row = index(start, '中文 034')
    assert_true(row >= 0)
    DragBack(pos.core_line + row, pos.core_col + 3)
    assert_equal(title, popup_getoptions(id).title)
    feedkeys("\<LeftMouse>", 'xt')
    simplefinder#Reflow()
    feedkeys("\<LeftRelease>", 'xt')
    assert_equal(title, popup_getoptions(id).title)
    feedkeys("\<LeftMouse>\<LeftDrag>\<LeftRelease>", 'xt')
    assert_match('选中 34:4', popup_getoptions(id).title)
    assert_equal(start, getbufline(winbufnr(id), 1, '$'))
    assert_equal(results, getline(1, '$'))
    assert_false(bufloaded('scroll.txt'))
    feedkeys("\<BS>2", 'xt')
    assert_match('scroll.txt:33:2', popup_getoptions(id).title)
    assert_notmatch('选中', popup_getoptions(id).title)
    feedkeys("\<C-e>", 'xt')
    assert_equal([], popup_list())
    feedkeys("\<Esc>", 'xt')
  endfor
  # An explicit destination in a recent file opens in the requested
  # split. The previous unsaved editor for that file keeps its own view.
  SimpleFinderRecent 邻居
  redraw!
  var preview = popup_list()[0]
  var where = popup_getpos(preview)
  test_setmouse(where.core_line + 3, where.core_col + 2)
  feedkeys("\<LeftMouse>\<LeftRelease>", 'xt')
  assert_match('选中 4:4', popup_getoptions(preview).title)
  feedkeys("\<C-x>", 'xt')
  assert_equal([shared, 4, 4], [bufnr(), line('.'), col('.')])
  assert_equal([7, 4], getcurpos(peer)[1 : 2])
  close
  win_gotoid(owner)
  g:simplefinder_preview = 0
  for n in range(1, 51)
    execute printf('badd row%02d', n)
  endfor
  SimpleFinderBuffers row
  panel = win_getid()
  var start = win_screenpos(0)
  test_setmouse(start[0] + 4, start[1] + 4)
  feedkeys(repeat("\<ScrollWheelDown>", winheight(0)), 'xt')
  assert_notmatch('row01', getline(4))
  var selected = matchstr(getline(5), 'row\d\+')
  feedkeys("\<LeftMouse>\<LeftRelease>", 'xt')
  assert_equal(5, line('.'))
  assert_match('^▸  ' .. selected, getline('.'))
  feedkeys("\<2-LeftMouse>", 'xt')
  assert_equal(panel, win_getid())
  simplefinder#Reflow()
  feedkeys("\<2-LeftRelease>", 'xt')
  assert_equal(panel, win_getid(), 'a redraw interrupts an unfinished click')
  test_setmouse(start[0] + 5, start[1] + 4)
  feedkeys("\<LeftMouse>", 'xt')
  test_setmouse(start[0] + 4, start[1] + 4)
  feedkeys("\<LeftRelease>\<2-LeftMouse>\<2-LeftRelease>", 'xt')
  assert_equal(panel, win_getid(), 'release has to match the first press')
  if mode(1) ==# 'v'
    feedkeys("\<Esc>", "xt")
  endif
  feedkeys("\<LeftMouse>\<LeftRelease>\<2-LeftMouse>\<2-LeftRelease>", 'xt')
  assert_equal(owner, win_getid())
  assert_equal(selected, bufname())
  assert_false(exists('#SimpleFinderMouse#KeyInputPre'))
  nnoremap <2-LeftMouse> <Nop>
  SimpleFinderBuffers row
  assert_equal('<Nop>', maparg('<2-LeftMouse>', 'n'))
  assert_false(exists('#SimpleFinderMouse#KeyInputPre'))
  feedkeys("\<Esc>", 'xt')
endif

execute 'cd ' .. fnameescape(RUNTIME)
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
