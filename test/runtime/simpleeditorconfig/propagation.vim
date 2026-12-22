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
  # A change to text width must leave the manual indent override in place.
  setbufvar(src, '&textwidth', 72)
  append(4, ['max_line_length = off', 'insert_final_newline = false'])
  silent write
  assert_equal(6, getbufvar(src, '&shiftwidth'))
  assert_equal(0, getbufvar(src, '&textwidth'))
  assert_false(getbufvar(src, '&endofline'))
  setbufvar(src, '&textwidth', 70)
  setline(4, 'indent_size = tab')
  append(6, 'tab_width = 3')
  silent write
  assert_equal(3, getbufvar(src, '&shiftwidth'), 'indent inherits tab width')
  assert_equal(3, getbufvar(src, '&tabstop'))
  assert_equal(70, getbufvar(src, '&textwidth'), 'preserve locally adjusted width')
  setline(7, 'tab_width = 5')
  silent write
  assert_equal(5, getbufvar(src, '&shiftwidth'))
  assert_equal(5, getbufvar(src, '&softtabstop'))
  assert_equal(70, getbufvar(src, '&textwidth'))
  setline(4, 'indent_size = unset')
  silent write
  assert_equal(getbufvar(src, 'simpleeditorconfig_baseline').shiftwidth, getbufvar(src, '&shiftwidth'))
  assert_equal(5, getbufvar(src, '&tabstop'))
  assert_equal(['unsaved'], getbufline(src, 1))
  writefile(['root = true', '[*.py]', 'indent_size = 3'], file)
  SimpleEditorConfigReloadAll
  assert_equal(3, getbufvar(src, '&shiftwidth'))
  assert_equal(8, getbufvar(nested, '&shiftwidth'), 'explicit reload overrides local settings')
  # Siblings share the ancestry walk, never their glob matches or traces.
  for size in [4, 7]
    writefile(['root = true', '[*.py]', $'indent_size = {size}',
      '[*.txt]', $'indent_size = {size + 1}'], file)
    SimpleEditorConfigReloadAll
    assert_equal(size, getbufvar(src, '&shiftwidth'))
    assert_equal(size + 1, getbufvar(note, '&shiftwidth'))
    assert_equal('*.py', getbufvar(src, 'simpleeditorconfig_trace')[0].pattern)
    assert_equal('*.txt', getbufvar(note, 'simpleeditorconfig_trace')[0].pattern)
  endfor
finally
  delete(dir, 'rf')
  delete(dir .. '-other', 'rf')
endtry

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
