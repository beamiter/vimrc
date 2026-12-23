vim9script

var repo = expand('<sfile>:p:h:h')
var state = tempname()
g:simpletree_width_state_file = state
g:simpletree_width_persist_delay = 20
g:simpletree_set_default_mapping = 0

execute 'set runtimepath^=' .. fnameescape(repo)
# 会话状态（展开集合）也落盘：绝不碰用户真正的 state.json。
g:simpletree_state_file = tempname() .. '/state.json'
runtime plugin/simpletree.vim

new
vnew
setfiletype simpletree
vertical resize 33
g:SimpleTreeCaptureWidth()
sleep 60m
assert_equal(['33'], readfile(state))
assert_equal(33, g:simpletree_width)

# A narrow grid borrows space from the tree without saving that temporary
# width on WinLeave, refresh or exit. Explicit resizing still wins.
var saved_cols = &columns
g:simpletree_responsive_width = 1
set columns=60
doautocmd VimResized
assert_equal(20, winwidth(0))
g:SimpleTreeCaptureWidth(true)
assert_equal(33, g:simpletree_width)
assert_equal(['33'], readfile(state))
set columns=120
doautocmd VimResized
assert_equal(33, winwidth(0))
set columns=60
doautocmd VimResized
vertical resize 24
g:SimpleTreeCaptureWidth(true)
g:SimpleTreeFitWidth(win_getid())
assert_equal(24, winwidth(0), 'manual resize survives a redraw')
assert_equal(['24'], readfile(state))
g:simpletree_responsive_width = 0
&columns = saved_cols

assert_equal(1, g:simpletree_auto_refresh)
g:SimpleTreeToggleAutoRefresh()
assert_equal(0, g:simpletree_auto_refresh)
g:SimpleTreeToggleAutoRefresh()
assert_equal(1, g:simpletree_auto_refresh)

assert_equal(1, g:simpletree_auto_follow)
g:SimpleTreeToggleAutoFollow()
assert_equal(0, g:simpletree_auto_follow)

assert_equal(2, exists(':SimpleTreeVersion'))
assert_equal(2, exists(':SimpleTreeToggleAutoRefresh'))
assert_equal(2, exists(':SimpleTreeToggleAutoFollow'))

if filereadable(state)
  delete(state)
endif
if len(v:errors) > 0
  writefile(v:errors, $TMPDIR .. '/simpletree-vim-runtime-errors')
  cquit
endif
qa!
