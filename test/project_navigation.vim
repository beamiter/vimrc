" Cross-file diagnostic navigation uses local cached positions only.
set nocompatible hidden encoding=utf-8 nomore noswapfile
let s:repo = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:repo)
let g:simplecc_auto_start = 0
let g:simplecc_no_default_maps = 1
runtime plugin/simplecc.vim
runtime plugin/simplecc.vim
runtime autoload/simplecc.vim
let s:sid = getscriptinfo({'name': 'autoload/simplecc.vim'})[0].sid
let s:dir = tempname()
let s:root = s:dir .. '/中文 project'
let s:here = s:root .. '/a.rs'
let s:peer = s:root .. '/src/中 [$] file.rs'
let s:stray = s:root .. '/outside.rs'

function! s:Publish(path, server, positions) abort
  let rows = map(copy(a:positions), {_, p -> {'line': p[0], 'character': p[1],
        \ 'severity': p[2], 'message': a:server .. string(p)}})
  call call(function(printf('<SNR>%d_OnDiagnostics', s:sid)),
        \ [{'uri': a:path, 'server': a:server, 'items': rows}])
endfunction
function! s:Check(buf, line, col) abort
  call assert_equal([a:buf, a:line, a:col], [bufnr(), line('.'), col('.')])
endfunction

try
  call assert_false(empty(maparg('<Plug>(simplecc-next-project-diagnostic)', 'n')))
  call assert_false(empty(maparg('<Plug>(simplecc-prev-project-diagnostic)', 'n')))
  call mkdir(s:root .. '/.git', 'p')
  call mkdir(s:root .. '/src', 'p')
  call mkdir(s:root .. '/nested/.git', 'p')
  call mkdir(s:root .. ' other/.git', 'p')
  for path in [s:root .. ' other/else.rs', s:root .. '/nested/test.rs', s:stray]
    execute 'edit ' .. fnameescape(path)
    call setline(1, 'foreign')
    call s:Publish(path, 'one', [[0, 1, 1]])
  endfor
  let b:simpleremote_path = '/tmp/a.rs'
  call writefile(['other'], s:peer)
  execute 'edit ' .. fnameescape(s:peer)
  let s:b = bufnr()
  call s:Publish(s:peer, 'two', [[0, 2, 1]])
  call setline(1, ['live', '中😀here'])
  call s:Publish(s:peer, 'one', [[1, 3, 1], [1, 2, 1], [1, 99, 1]])
  call writefile(['saved'], s:here)
  execute 'edit ' .. fnameescape(s:here)
  let s:a = bufnr()
  call setline(1, ['中😀here', "e\u0301x", 'end'])
  call s:Publish(s:here, 'one', [[0, 5, 2], [0, 1, 2], [0, 1, 3], [1, 1, 4], [2, 3, 2]])
  call setqflist([{'text': 'keep me'}])
  call setloclist(0, [{'text': 'mine'}])
  let s:qf = getqflist({'id': 0, 'changedtick': 0})
  let s:ll = getloclist(0, {'id': 0, 'changedtick': 0})
  let s:tags = gettagstack()
  let s:win = win_getid()
  let @/ = 'preserve'
  set nohidden autowriteall switchbuf=useopen,usetab
  call cursor(1, 1)
  call assert_match('Warning', execute('SimpleCCNextProjectDiag'))
  call s:Check(s:a, 1, 4)
  SimpleCCNextProjectDiag
  call s:Check(s:a, 1, 10)
  SimpleCCNextProjectDiag
  call s:Check(s:a, 2, 1)
  SimpleCCNextProjectDiag
  call s:Check(s:a, 3, 3)
  SimpleCCNextProjectDiag
  call s:Check(s:b, 2, 8)
  call assert_equal(s:win, win_getid())
  call assert_equal('中😀here', getline(2))
  call assert_true(&modified)
  call assert_equal(['other'], readfile(s:peer))
  " Native CTRL-O follows autowriteall, independently of these commands.
  set hidden noautowriteall
  call feedkeys("\<C-O>", 'xt')
  set nohidden autowriteall
  call s:Check(s:a, 3, 3)
  SimpleCCNextProjectDiag!
  call s:Check(s:b, 2, 8)
  SimpleCCNextProjectDiag
  call s:Check(s:a, 1, 4)
  SimpleCCPrevProjectDiag
  call s:Check(s:b, 2, 8)
  SimpleCCPrevProjectDiag
  call s:Check(s:a, 3, 3)
  SimpleCCPrevProjectDiag!
  call s:Check(s:b, 2, 8)
  call assert_equal(['saved'], readfile(s:here))
  call assert_equal(['other'], readfile(s:peer))
  call assert_equal(s:qf, getqflist({'id': 0, 'changedtick': 0}))
  call assert_equal(s:ll, getloclist(0, {'id': 0, 'changedtick': 0}))
  call assert_equal(s:tags, gettagstack())
  call assert_equal('preserve', @/)

  " Dirty, projected, unlisted and filtered diagnostics must not be reached.
  let g:simplecc_diag_sources = ['two']
  call assert_match('No matching', execute('SimpleCCNextProjectDiag'))
  let g:simplecc_diag_sources = []
  let g:simpleremote_status = 'connecting remote'
  SimpleCCNextProjectDiag
  unlet g:simpleremote_status
  let b:vimrc_remote_read = {'pending': 1}
  SimpleCCNextProjectDiag
  unlet b:vimrc_remote_read
  call setbufvar(s:a, '&buflisted', 0)
  SimpleCCNextProjectDiag
  call s:Check(s:b, 2, 8)
  call setbufvar(s:a, '&buflisted', 1)
  setlocal bufhidden=wipe
  SimpleCCNextProjectDiag
  call s:Check(s:b, 2, 8)
  setlocal bufhidden=
  call assert_equal(['other'], readfile(s:peer))

  " A BufEnter hook can withdraw a diagnostic after a target was chosen.
  augroup SimpleCCProjectJumpTest
    autocmd!
    autocmd BufEnter a.rs call s:Publish(s:here, 'one', []) | call cursor(3, 1)
  augroup END
  call assert_match('changed during', execute('SimpleCCNextProjectDiag'))
  call s:Check(s:a, 3, 1)
  call setbufline(s:b, 2, 'modified')
  call assert_match('No matching', execute('SimpleCCNextProjectDiag!'))
  call s:Check(s:a, 3, 1)
  " A project jump is independent of the bounded diagnostic report.
  call setline(1, repeat(['abcdef'], 300))
  call s:Publish(s:here, 'one', map(range(300), {_, i -> [i, 3, i == 299 ? 1 : 2]}))
  call cursor(298, 1)
  SimpleCCNextProjectDiag!
  call s:Check(s:a, 300, 4)
  SimpleCCNextProjectDiag
  call s:Check(s:a, 1, 4)
  SimpleCCPrevProjectDiag
  call s:Check(s:a, 300, 4)
  call assert_false(simplecc#core#IsRunning())
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  set noautowriteall hidden
  augroup SimpleCCProjectJumpTest
    autocmd!
  augroup END
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
