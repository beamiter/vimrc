" SimpleCC publishes a dictionary and an event. No LSP call belongs on redraw.
set nocompatible nomore hidden
let s:root = fnamemodify(expand('<sfile>'), ':p:h:h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simpleline_auto_enable = 0
let g:simpleline_git_enabled = 0
let g:simpleline_nerdfont = 0
runtime plugin/simpleline.vim
call simpleline#Enable()
call assert_match('selections', string(simpleline#SegmentNames()))
call assert_notmatch(' SEL ', simpleline#ActiveStatusline())
let b:simplecc_diag_counts = {'error': 2, 'warning': 5, 'hint': 3}
call assert_match('E:2 .*W:5', simpleline#ActiveStatusline())
call assert_match('diagnostics provider: simplecc', execute('SimpleLineHealth'))
let b:simplecc_diag_counts.error = 7
call assert_match('E:7 ', simpleline#ActiveStatusline())
let s:misses = simpleline#CacheStats().diag_misses
call simpleline#ActiveStatusline()
call assert_equal(s:misses, simpleline#CacheStats().diag_misses)
doautocmd User SimpleCCDiagnosticsChanged
call simpleline#ActiveStatusline()
call assert_true(simpleline#CacheStats().diag_misses > s:misses)
let b:coc_diagnostic_info = {'error': 1}
call assert_match(' E:1 ', simpleline#ActiveStatusline())
unlet b:coc_diagnostic_info
let b:simplecc_diag_counts = {'error': '%m', 'warning': -1}
call assert_notmatch('SimpleLineDiag', simpleline#ActiveStatusline())

" A late, partial or failing sibling never breaks the line. The selected
" window owns the counts even when a different window is current.
let s:tmp = tempname()
call mkdir(s:tmp .. '/autoload', 'p')
call writefile(['function! simplemulti#Summary(buf) abort',
      \ '  if get(g:, "fail", 0) | throw "provider unavailable" | endif',
      \ '  return getbufvar(a:buf, "test_summary", {})', 'endfunction'],
      \ s:tmp .. '/autoload/simplemulti.vim')
execute 'source ' .. fnameescape(s:tmp .. '/autoload/simplemulti.vim')
call delete(s:tmp, 'rf')
let b:test_summary = {'primary': 2, 'count': 5}
let b:simplecc_diag_counts = {'error': 7}
call assert_match(' SEL 2/5 ', simpleline#ActiveStatusline())
let s:origin = win_getid()
new
call assert_notmatch(' SEL \| E:7 ', simpleline#ActiveStatusline())
let g:statusline_winid = s:origin
call assert_match(' SEL 2/5 .* E:7 ', simpleline#ActiveStatusline())
unlet g:statusline_winid
close
let g:simpleline_show_selections = 0
call assert_notmatch(' SEL ', simpleline#ActiveStatusline())
let g:simpleline_show_selections = 1
let g:simpleline_sections = {'left': ['selections'], 'right': []}
call assert_equal('%#SimpleLineSelections# SEL 2/5 %=', simpleline#ActiveStatusline())
for s:bad in [v:null, {}, {'primary': '3', 'count': 4}, {'primary': 3, 'count': 1}]
  let b:test_summary = s:bad
  call assert_equal('%=', simpleline#ActiveStatusline())
endfor
let g:fail = 1
call assert_equal('%=', simpleline#ActiveStatusline())
call simpleline#Disable()
call assert_false(exists('#SimpleLineAutoUpdate#User#SimpleCCDiagnosticsChanged'))
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
