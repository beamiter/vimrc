" Test with a picker spy by default, or an adjacent SimpleFinder via make vim-finder.
set nocompatible hidden encoding=utf-8 nomore noswapfile
let s:repo = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:repo)
let g:simplecc_auto_start = 0
let g:simplecc_no_default_maps = 1
runtime plugin/simplecc.vim
runtime autoload/simplecc.vim
let s:sid = getscriptinfo({'name': 'autoload/simplecc.vim'})[0].sid
let s:dir = tempname()
let s:real = $SIMPLECC_TEST_FINDER ==# '1'
function! s:Publish(path, code) abort
  let item = {'line': 0, 'character': 3, 'end_line': 0, 'end_character': 4,
        \ 'severity': 2, 'source': 'Ruff', 'code': a:code, 'message': "check\nline"}
  call call(function(printf('<SNR>%d_OnDiagnostics', s:sid)),
        \ [{'uri': a:path, 'server': 'lint', 'items': empty(a:code) ? [] : [item]}])
endfunction
try
  call assert_false(empty(maparg('<Plug>(simplecc-pick-diagnostics)', 'n')))
  call assert_match('SimpleFinder', execute('SimpleCCPickDiagnostics'))
  call mkdir(s:dir .. '/.git', 'p')
  call mkdir(s:dir .. '/autoload', 'p')
  if s:real
    execute 'set runtimepath^=' .. fnameescape(s:repo .. '/../simplefinder')
    runtime plugin/simplefinder.vim
  else
    call writefile(['function! simplefinder#Pick(spec) abort',
          \ '  let g:received = deepcopy(a:spec)', 'endfunction'],
          \ s:dir .. '/autoload/simplefinder.vim')
    execute 'source ' .. fnameescape(s:dir .. '/autoload/simplefinder.vim')
    let g:simplefinder_pick_validate = 1
  endif
  let s:peer = s:dir .. '/a file.py'
  let s:here = s:dir .. '/b.py'
  execute 'edit ' .. fnameescape(s:peer)
  let s:buf = bufnr()
  call setline(1, '中😀here')
  call s:Publish(s:peer, 'F401')
  execute 'edit ' .. fnameescape(s:here)
  call setline(1, '中😀here')
  call s:Publish(s:here, 42)
  call setloclist(0, [{'lnum': 1, 'text': 'existing'}])
  let s:loc = getloclist(0)
  let s:qf = getqflist()
  SimpleCCPickDiagnostics Ruff F401
  if s:real
    call assert_equal('SimpleFinder', bufname())
    call assert_match('warning.*Ruff.*F401', getline(4))
    call assert_notmatch('42', join(getline(4, '$')))
    call s:Publish(s:here, 'updated')
    call feedkeys("\<CR>", 'xt')
    call assert_equal([s:buf, 8], [bufnr(), col('.')])
    SimpleFinderResume
    call s:Publish(s:peer, '')
    call feedkeys("\<CR>\<C-Q>", 'xt')
    call assert_equal('SimpleFinder', bufname(), 'expired diagnostic must not jump or export')
    call feedkeys("\<Esc>", 'xt')
  else
    call assert_equal('Ruff F401', g:received.query)
    let [s:row, s:other] = g:received.items
    call assert_match('warning.*Ruff.*F401.*a file.py:1:8.*check.*line', s:row.display)
    call assert_notmatch("\n", s:row.display)
    call assert_equal(['W', '42', "check\nline"], [s:other.type, s:other.user_data.code, s:other.text])
    call assert_true(g:received.Validate(s:row))
    call setline(1, 'edited')
    call assert_false(g:received.Validate(s:other))
    call s:Publish(s:here, '')
    call assert_true(g:received.Validate(s:row), 'independent publication per file')
    call s:Publish(s:peer, 'F402')
    call assert_false(g:received.Validate(s:row), 'same-tick replacement expires a row')
    SimpleCCPickDiagnostics
    let s:row = g:received.items[0]
    let g:simplecc_diag_sources = ['other']
    call assert_false(g:received.Validate(s:row))
    let g:simplecc_diag_sources = []
    call s:Publish(s:peer, '')
    call assert_false(g:received.Validate(s:row))
  endif
  call assert_equal(s:loc, getloclist(0))
  call assert_equal(s:qf, getqflist())
  if s:real
    call s:Publish(s:peer, 'F402')
    SimpleCCPickDiagnostics Ruff F402
    call feedkeys("\<C-Q>", 'xt')
    let [s:entry] = getqflist()
    call assert_equal([s:buf, 8, 'W', "check\nline"],
          \ [s:entry.bufnr, s:entry.col, s:entry.type, s:entry.text])
    call assert_equal({'source': 'Ruff', 'code': 'F402', 'character': 3}, s:entry.user_data)
  endif
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
