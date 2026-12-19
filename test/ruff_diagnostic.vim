" Optional real-daemon gate: two F401 diagnostics on the same import line.
set nocompatible encoding=utf-8 hidden nomore noswapfile
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:root)
let g:simplecc_daemon_path = s:root .. '/target/debug/simplecc-daemon'
let g:simplecc_auto_start = 0
let g:simplecc_no_default_maps = 1
let g:simplecc_auto_install = 0
runtime plugin/simplecc.vim
let s:dir = tempname()
call mkdir(s:dir)
let g:simplecc_config_path = s:dir .. '/test.json'
let s:source = ['import os; import sys', '', 'print("hello")']
call writefile([json_encode({'languageServers': {'ruff': {
      \ 'command': exepath('ruff'), 'args': ['server'], 'priority': 1000,
      \ 'filetypes': ['python'], 'rootPatterns': ['pyproject.toml']}}})],
      \ g:simplecc_config_path)
call writefile([], s:dir .. '/pyproject.toml')
call writefile(s:source, s:dir .. '/module.py')
function! s:Wait(condition) abort
  let started = reltime()
  while reltimefloat(reltime(started)) < 6.0
    if eval(a:condition) | return 1 | endif
    sleep 20m
  endwhile
  return 0
endfunction
try
  if !executable('ruff') | throw 'ruff is required' | endif
  execute 'lcd ' .. fnameescape(s:dir)
  edit module.py
  setlocal filetype=python
  SimpleCCStart
  if !s:Wait("len(simplecc#DiagnosticSnapshot(0, v:true).items) >= 2")
    throw 'missing Ruff diagnostics'
  endif
  let s:rows = filter(simplecc#DiagnosticSnapshot(0, v:true).items, {_, d -> d.code ==# 'F401'})
  call sort(s:rows, {a, b -> a.column - b.column})
  call assert_equal(['F401', 'F401'], map(copy(s:rows), {_, d -> d.code}))
  call assert_equal([8, 19], map(copy(s:rows), {_, d -> d.column}))
  call assert_equal('ruff', s:rows[1].server)
  call cursor(1, 8)
  if !simplecc#CodeActionForDiagnostic(s:rows[1]) || !s:Wait('!empty(popup_list())')
    throw 'missing targeted action'
  endif
  let s:menu = popup_list()[0]
  let s:titles = getbufline(winbufnr(s:menu), 1, '$')
  let s:index = match(s:titles, 'Remove unused import')
  if s:index < 0 | throw 'unexpected actions ' .. string(s:titles) | endif
  call popup_close(s:menu, s:index + 1)
  call assert_true(s:Wait("getline(1) !=# s:source[0]"))
  call assert_match('^import os;\?\s*$', getline(1))
  call assert_equal(s:source, readfile('module.py'))
  call assert_false(simplecc#DiagnosticCurrent(s:rows[1]))
catch
  call assert_report(v:exception .. ' at ' .. v:throwpoint)
finally
  SimpleCCStop
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
