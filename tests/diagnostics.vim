vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemotion.vim

assert_equal([], simplemotion#DiagnosticTargets())
var dir = tempname()
mkdir(dir .. '/autoload', 'p')
try
  var stub = dir .. '/autoload/simplecc.vim'
  writefile(['function! simplecc#DiagnosticSnapshot(buf)',
    '  return {"items": g:items}', 'endfunction'], stub)
  execute 'source ' .. fnameescape(stub)
  set lines=30 columns=100
  setline(1, ['code', 'fold', 'fold', '中a'])
  setlocal foldmethod=manual
  :2,3fold
  g:items = [{line: 3, column: 1}, {line: 4, column: 4}, {line: 4, column: 4}]
  redraw!
  assert_equal(1, len(simplemotion#DiagnosticTargets()))
  SimpleMotionDiagnostics
  assert_equal([4, 4], getcurpos()[1 : 2])
finally
  delete(dir, 'rf')
endtry

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
