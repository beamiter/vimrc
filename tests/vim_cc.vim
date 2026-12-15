" Exercise the real SimpleCC store without a daemon or a language server.
set nocompatible nomore hidden noswapfile encoding=utf-8
set lines=30 columns=100
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
let s:cc = empty($SIMPLECC_ROOT) ? s:root .. '/../simplecc' : $SIMPLECC_ROOT
execute 'set runtimepath^=' .. fnameescape(s:cc)
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplecc_auto_start = 0
let g:simplecc_no_default_maps = 1
runtime plugin/simplecc.vim
runtime plugin/simplemotion.vim
runtime autoload/simplecc.vim

let s:file = tempname() .. '.rs'
execute 'edit ' .. fnameescape(s:file)
call setline(1, ['hidden', 'fold', '中😀x'])
setlocal foldmethod=manual
1,2fold
let s:sid = getscriptinfo({'name': 'autoload/simplecc.vim'})[0].sid
let s:Publish = function(printf('<SNR>%d_OnDiagnostics', s:sid))
let s:items = repeat([{'line': 0, 'character': 0, 'end_line': 0, 'end_character': 1,
      \ 'message': 'folded', 'severity': 1}], 270)
call add(s:items, {'line': 2, 'character': 3, 'end_line': 2, 'end_character': 4,
      \ 'message': 'visible', 'severity': 2})
call s:Publish({'uri': s:file, 'server': 'test', 'items': s:items})
redraw!
call assert_equal(1, len(simplemotion#DiagnosticTargets()))
call assert_equal([], simplemotion#DiagnosticTargets('error'))
SimpleMotionDiagnostics warning
call assert_equal([3, 8], getpos('.')[1:2])

" An export visits every visible buffer, including multiple views of one
" buffer, without borrowing either a neighbor's list or the quickfix stack.
let s:first = bufnr()
let s:neighbor = win_getid()
call setloclist(0, [], ' ', {'title': 'neighbor'})
split
vnew
let s:other = tempname() .. '.rs'
execute 'file ' .. fnameescape(s:other)
call setline(1, '😀ok')
let s:source = win_getid()
let s:second = bufnr()
call s:Publish({'uri': s:other, 'server': 'test', 'items': [
      \ {'line': 0, 'character': 2, 'end_line': 0, 'end_character': 3,
      \ 'message': 'also here', 'severity': 2},
      \ {'line': 0, 'character': 2, 'end_line': 0, 'end_character': 3,
      \ 'message': 'same position', 'severity': 1}]})
call setqflist([], ' ', {'title': 'global'})
let s:qf = getqflist({'id': 0, 'changedtick': 0})
call setloclist(0, [], ' ', {'title': 'first'})
call setloclist(0, [], ' ', {'title': 'newer'})
let s:previous = getloclist(0, {'id': 0, 'nr': 0})
silent lolder
let s:before = getloclist(0, {'id': 0, 'changedtick': 0})
let g:results_events = []
augroup MotionListTest
  autocmd!
  autocmd User SimpleResultsChanged call add(g:results_events, win_getid())
augroup END
let g:simplemotion_max_targets = 1
redraw!
SimpleMotionLoclist hint
call assert_equal(s:before, getloclist(0, {'id': 0, 'changedtick': 0}))
call assert_equal([], g:results_events)
call assert_equal(['warning'], getcompletion('SimpleMotionLoclist wa', 'cmdline'))
SimpleMotionDiagnostics! warning
call assert_equal(1, getwininfo(win_getid())[0].loclist)
call assert_equal([[s:first, 3, 8, 'W', 'visible'], [s:second, 1, 5, 'W', 'also here']],
      \ map(getloclist(s:source), {_, v -> [v.bufnr, v.lnum, v.col, v.type, v.text]}))
call assert_equal(s:previous.id, getloclist(s:source, {'id': 0, 'nr': s:previous.nr}).id)
call assert_equal('neighbor', getloclist(s:neighbor, {'title': 0}).title)
lclose
call win_gotoid(s:source)
redraw!
SimpleMotionLoclist
call assert_equal(3, len(getloclist(s:source)))
call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
call assert_equal([s:source, s:source], g:results_events)
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
