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
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
