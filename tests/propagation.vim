vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simpleeditorconfig.vim

var dir = tempname()
mkdir(dir .. '/src', 'p')
mkdir(dir .. '-other', 'p')
try
  var file = dir .. '/.editorconfig'
  writefile(['root = true', '[*.py]', 'indent_size = 2'], file)
  execute 'edit ' .. fnameescape(dir .. '/src/a.py')
  var src = bufnr()
  setline(1, 'unsaved')
  SimpleEditorConfigReload
  assert_equal(2, &l:shiftwidth)
  execute 'edit ' .. fnameescape(dir .. '-other/b.py')
  var other = bufnr()
  setlocal shiftwidth=7
  execute 'edit ' .. fnameescape(file)
  setline(3, 'indent_size = 4')
  silent write
  assert_equal(4, getbufvar(src, '&shiftwidth'))
  assert_equal(7, getbufvar(other, '&shiftwidth'))
  assert_equal(['unsaved'], getbufline(src, 1))
  writefile(['root = true', '[*.py]', 'indent_size = 3'], file)
  SimpleEditorConfigReloadAll
  assert_equal(3, getbufvar(src, '&shiftwidth'))
finally
  delete(dir, 'rf')
  delete(dir .. '-other', 'rf')
endtry

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
