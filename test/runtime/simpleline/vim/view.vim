" Active window coordinates and the VimrcZoom snapshot.
set nocompatible nomore
let s:root = fnamemodify(expand('<sfile>'), ':p:h:h:h')
execute 'set runtimepath^=' . fnameescape(s:root)
let g:simpleline_auto_enable = 0
let g:simpleline_git_enabled = 0
let g:simpleline_nerdfont = 0
runtime plugin/simpleline.vim
call simpleline#Enable()
set columns=160 laststatus=2
vertical resize
call assert_true(index(simpleline#SegmentNames(), 'view') >= 0)
let g:simpleline_show_view = 1
call assert_notmatch('SimpleLineView', simpleline#ActiveStatusline())
tab split
call assert_match('%#SimpleLineView# T2 ', simpleline#ActiveStatusline())
vertical aboveleft split
let s:left = win_getid()
let s:right = win_getid(2)
call assert_match('%#SimpleLineView# T2 W1 ', simpleline#ActiveStatusline())
call assert_notmatch('SimpleLineView', simpleline#InactiveStatusline())
unlet g:simpleline_show_view
call assert_notmatch('SimpleLineView', simpleline#ActiveStatusline())
let g:simpleline_show_view = 1
let g:simpleline_sections = {'left': ['view'], 'right': []}

" Use the target ID for both its position and its width, including other tabs.
let t:vimrc_zoom = {'layout': winlayout(), 'screen': [&columns, &lines], 'borders': []}
let s:saved = deepcopy(t:vimrc_zoom)
let g:statusline_winid = s:right
call assert_equal('%#SimpleLineView# T2 W2 %#SimpleLineZoom# ZOOM %=', simpleline#ActiveStatusline())
let g:statusline_winid = win_getid(1, 1)
call assert_equal('%#SimpleLineView# T1 %=', simpleline#ActiveStatusline())
let g:statusline_winid = -999
call assert_equal('%=', simpleline#ActiveStatusline())
unlet g:statusline_winid
tabfirst
let g:statusline_winid = s:left
call assert_equal('%#SimpleLineView# T2 W1 %#SimpleLineZoom# ZOOM %=', simpleline#ActiveStatusline())
unlet g:statusline_winid
tabclose
call assert_equal('%#SimpleLineView# W1 %#SimpleLineZoom# ZOOM %=', simpleline#ActiveStatusline())

" Preserve room for filenames in tiny splits. Global status uses screen width.
vertical resize 55
call assert_equal('%#SimpleLineZoom# ZOOM %=', simpleline#ActiveStatusline())
let g:statusline_winid = s:right
call assert_equal('%#SimpleLineView# W2 %#SimpleLineZoom# ZOOM %=', simpleline#ActiveStatusline())
unlet g:statusline_winid
vertical resize 31
call assert_equal('%=', simpleline#ActiveStatusline())
set laststatus=3
call assert_equal('%#SimpleLineView# W1 %#SimpleLineZoom# ZOOM %=', simpleline#ActiveStatusline())
call assert_equal(s:saved, t:vimrc_zoom)

" A different tree, a stale screen or malformed state cannot signal zoom.
split
call assert_notmatch('ZOOM', simpleline#ActiveStatusline())
close
let t:vimrc_zoom.screen[0] += 1
call assert_notmatch('ZOOM', simpleline#ActiveStatusline())
let t:vimrc_zoom = {'layout': 1, 'screen': [&columns, &lines]}
call assert_notmatch('ZOOM', simpleline#ActiveStatusline())
let t:vimrc_zoom = 'bad'
call assert_notmatch('ZOOM', simpleline#ActiveStatusline())
unlet t:vimrc_zoom
call assert_notmatch('ZOOM', simpleline#ActiveStatusline())
let g:simpleline_sections = {'left': [], 'right': []}
call assert_equal('%=', simpleline#ActiveStatusline())

if !empty(v:errors)
  for error in v:errors
    echomsg error
  endfor
  cquit 1
endif
qa!
