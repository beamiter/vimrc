vim9script
set hidden nomore
def Layout(): list<any>
  return [winlayout(), winrestcmd()]
enddef

def Snapshot(): list<any>
  var state: list<any> = []
  for nr in range(1, winnr('$'))
    add(state, [winbufnr(nr), getcurpos(win_getid(nr))[1 : 2]])
  endfor
  return state
enddef

assert_equal('<Cmd>VimrcZoom<CR>', maparg(' wz', 'n'))
assert_false(g:VimrcZoom())
assert_equal([], g:VimrcWorkbenchCapabilities(['simple_window_zoom']))
setline(1, range(1, 200))
vsplit
vertical resize 23
setlocal winfixwidth
var left = win_getid()
wincmd l
split
resize 6
var top = win_getid()
wincmd j
var bottom = win_getid()
for [id, row] in [[left, 137], [top, 11], [bottom, 65]]
  win_execute(id, 'call cursor(' .. row .. ', 1)')
endfor
redraw
var original = Layout()
var cursors = Snapshot()
var before = [winwidth(0), winheight(0)]
var keep = &splitkeep
assert_equal(['simple_window_zoom'], g:VimrcWorkbenchCapabilities(['simple_window_zoom']))
feedkeys(' wz', 'xt')
assert_true(winwidth(0) > before[0] && winheight(0) > before[1])
assert_equal(keep, &splitkeep)
assert_equal(bottom, win_getid())
assert_equal(cursors, Snapshot())
VimrcAction simple_window_zoom
assert_equal(original, Layout())
assert_equal(cursors, Snapshot())
assert_true(getwinvar(left, '&winfixwidth'))
assert_true(&modified)

# Session state is local to the tab and must not undo new edits or motion.
VimrcZoom
setline(91, '已修改')
tabnew
assert_false(exists('t:vimrc_zoom'))
vsplit
var other = Layout()
VimrcZoom
VimrcZoom
assert_equal(other, Layout())
tabclose
assert_true(exists('t:vimrc_zoom'))
# Vim itself can scroll the source on :tabclose with splitkeep=screen.
# Motion after returning must be retained by the resize operation.
cursor(91, 1)
VimrcZoom
assert_equal(original, Layout())
assert_equal(91, line('.'))
assert_equal('已修改', getline(91))

# A new split invalidates the previous frame, even with the same window count.
VimrcZoom
win_execute(top, 'close')
split
var changed = Layout()
assert_false(g:VimrcZoom())
assert_false(exists('t:vimrc_zoom'))
assert_equal(changed, Layout())
wincmd =
VimrcZoom
doautocmd VimResized
assert_false(exists('t:vimrc_zoom'))
assert_equal(keep, &splitkeep)

# Two columns each split into rows above a shared full-width pair. Restoring
# by individual :resize calls can shift the horizontal divider between them.
only
setlocal nowinfixheight nowinfixwidth
set lines=56 columns=183
redraw
resize
vertical resize
belowright :34split
:1wincmd w
aboveleft :86vsplit
aboveleft :9split
:3wincmd w
aboveleft :10split
aboveleft :3split
:6wincmd w
aboveleft :10split
:1wincmd w
belowright :3split
var nested = Layout()
var focused = win_getid()
VimrcZoom
assert_notequal(nested, Layout())
VimrcZoom
assert_equal(nested, Layout())
assert_equal(focused, win_getid())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qa!
