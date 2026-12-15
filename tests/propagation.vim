vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simpleeditorconfig.vim

var dir = tempname()
mkdir(dir .. '/src', 'p')
mkdir(dir .. '/vendor', 'p')
mkdir(dir .. '-other', 'p')
try
  var file = dir .. '/.editorconfig'
  writefile(['root = true', '[*.py]', 'indent_size = 2'], file)
  writefile(['root = true', '[*.py]', 'indent_size = 8'], dir .. '/vendor/.editorconfig')
  execute 'edit ' .. fnameescape(dir .. '/vendor/b.py')
  var nested = bufnr()
  setlocal shiftwidth=5
  execute 'edit ' .. fnameescape(dir .. '/src/note.txt')
  var note = bufnr()
  setlocal textwidth=68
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
  assert_equal(5, getbufvar(nested, '&shiftwidth'), 'nested root is unaffected')
  assert_equal(68, getbufvar(note, '&textwidth'), 'nonmatching section is unaffected')
  assert_equal(['unsaved'], getbufline(src, 1))
  # A line-only change updates the explanation without losing local overrides.
  setbufvar(src, '&shiftwidth', 6)
  append(1, '# comment')
  silent write
  assert_equal(6, getbufvar(src, '&shiftwidth'))
  assert_equal(4, getbufvar(src, 'simpleeditorconfig_trace')[0].lnum)
  setline(4, 'indent_size = unset')
  silent write
  assert_equal(getbufvar(src, 'simpleeditorconfig_baseline').shiftwidth, getbufvar(src, '&shiftwidth'))
  writefile(['root = true', '[*.py]', 'indent_size = 3'], file)
  SimpleEditorConfigReloadAll
  assert_equal(3, getbufvar(src, '&shiftwidth'))
  assert_equal(8, getbufvar(nested, '&shiftwidth'), 'explicit reload overrides local settings')
finally
  delete(dir, 'rf')
  delete(dir .. '-other', 'rf')
endtry

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
