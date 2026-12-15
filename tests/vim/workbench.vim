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
call assert_notmatch(' H:3 ', simpleline#ActiveStatusline(), 'details are opt-in')
let g:simpleline_show_diagnostic_details = 1
let b:simplecc_diag_counts.info = 4
call assert_match('I:4 .*H:3 ', simpleline#ActiveStatusline())
let s:detail_misses = simpleline#CacheStats().diag_misses
let b:simplecc_diag_counts.unused = repeat(['unrelated data'], 10000)
call simpleline#ActiveStatusline()
call assert_equal(s:detail_misses, simpleline#CacheStats().diag_misses,
      \ 'unrelated provider data is outside the numeric cache key')
let b:simplecc_diag_counts.hint = 9
call assert_match(' H:9 ', simpleline#ActiveStatusline(), 'in-place count changes are visible')
call assert_match('diagnostics provider: simplecc', execute('SimpleLineHealth'))
let b:simplecc_diag_counts.error = 7
call assert_match('E:7 ', simpleline#ActiveStatusline())
let s:misses = simpleline#CacheStats().diag_misses
call simpleline#ActiveStatusline()
call assert_equal(s:misses, simpleline#CacheStats().diag_misses)
doautocmd User SimpleCCDiagnosticsChanged
call simpleline#ActiveStatusline()
call assert_true(simpleline#CacheStats().diag_misses > s:misses)
let b:coc_diagnostic_info = {'error': 1, 'information': 8, 'hint': -1}
call assert_match(' E:1 ', simpleline#ActiveStatusline())
call assert_match(' I:8 ', simpleline#ActiveStatusline())
call assert_notmatch(' H:', simpleline#ActiveStatusline())
let g:simpleline_show_diagnostics = 0
call assert_notmatch('SimpleLineDiag', simpleline#ActiveStatusline())
let g:simpleline_show_diagnostics = 1
unlet b:coc_diagnostic_info
let b:simplecc_diag_counts = {'error': '%m', 'warning': -1, 'hint': '%f', 'info': []}
call assert_notmatch('SimpleLineDiag', simpleline#ActiveStatusline())
let g:simpleline_show_diagnostic_details = 0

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
let g:simpleline_sections = {'left': [], 'right': ['results']}
let s:items = [{'bufnr': bufnr(), 'lnum': 1, 'text': 'item 1'},
      \ {'bufnr': bufnr(), 'lnum': 1, 'text': 'item 2'}]
call setqflist([], ' ', {'items': s:items, 'idx': 1})
call setloclist(s:origin, [], ' ', {'items': s:items, 'idx': 2})
call assert_equal('%=', simpleline#ActiveStatusline(), 'hidden lists')
lopen
let s:ll = win_getid()
copen
call assert_equal('%=%#SimpleLineResults# QF 1/2 ', simpleline#ActiveStatusline())
let g:statusline_winid = s:ll
call assert_equal('%=%#SimpleLineResults# LL 2/2 ', simpleline#ActiveStatusline())
unlet g:statusline_winid
call win_gotoid(s:origin)
call assert_match('QF 1/2 LL 2/2', simpleline#ActiveStatusline())
call setqflist([], 'a', {'idx': 2})
doautocmd User SimpleResultsChanged
call assert_match('QF 2/2 LL 2/2', simpleline#ActiveStatusline())
let g:simpleline_show_results = 0
call assert_equal('%=', simpleline#ActiveStatusline())
let g:simpleline_show_results = 1
lclose
call assert_equal('%=%#SimpleLineResults# QF 2/2 ', simpleline#ActiveStatusline())
cclose
call assert_equal('%=', simpleline#ActiveStatusline())
let g:simpleline_show_hidden_results = 1
let g:simpleline_show_result_history = 1
call assert_equal('%=%#SimpleLineResults# QF 2/2 LL 2/2 ', simpleline#ActiveStatusline())
call setqflist([], ' ', {'items': s:items, 'idx': 1, 'title': '%{execute("quit!")} '})
call setloclist(s:origin, [], ' ', {'items': s:items[:0]})
silent colder
call assert_equal('%=%#SimpleLineResults# QF[1/2] 2/2 LL[2/2] 1/1 ', simpleline#ActiveStatusline())
silent cnewer
silent lolder
call assert_equal('%=%#SimpleLineResults# QF[2/2] 1/2 LL[1/2] 2/2 ', simpleline#ActiveStatusline())
new
call setloclist(0, [], 'f')
call assert_equal('%=%#SimpleLineResults# QF[2/2] 1/2 ', simpleline#ActiveStatusline())
let g:statusline_winid = s:origin
call assert_match('LL\[1/2\] 2/2', simpleline#ActiveStatusline())
unlet g:statusline_winid
close
lopen
call assert_equal('%=%#SimpleLineResults# LL[1/2] 2/2 ', simpleline#ActiveStatusline())
lclose
let g:simpleline_show_results = 0
call assert_equal('%=', simpleline#ActiveStatusline())
call simpleline#Disable()
call assert_false(exists('#SimpleLineAutoUpdate#User#SimpleResultsChanged'))
call assert_false(exists('#SimpleLineAutoUpdate#User#SimpleCCDiagnosticsChanged'))
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
