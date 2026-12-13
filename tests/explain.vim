vim9script

set nocompatible hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simpleeditorconfig.vim
const BASE = tempname()
mkdir(BASE .. '/src', 'p')
const PARENT = BASE .. '/.editorconfig'
const CHILD = BASE .. '/src/.editorconfig'
writefile(['root = true', '[*]', 'indent_size=8', 'tab_width=6', 'indent_style=space',
  '[*.js]', 'indent_size=3', '[src/*.py]', 'indent_size=4'], PARENT)
writefile(['# child', '[*.py]', 'tab_width=unset', 'indent_size=5',
  '', 'INDENT_SIZE = 2   # final'], CHILD)
try
  execute 'edit ' .. fnameescape(BASE .. '/src/文件.py')
  assert_equal(2, &l:shiftwidth)
  var trace = simpleeditorconfig#Trace('INDENT_SIZE')
  assert_equal([3, 9, 4, 6], mapnew(trace, (_, rule) => rule.lnum))
  assert_equal(['8', '4', '5', '2'], mapnew(trace, (_, rule) => rule.value))
  assert_equal([PARENT, PARENT, CHILD, CHILD], mapnew(trace, (_, rule) => rule.path))
  assert_equal(['overridden', 'overridden', 'overridden', 'effective'],
    mapnew(trace, (_, rule) => rule.status))
  trace[0].value = '0'
  assert_equal('8', simpleeditorconfig#Trace('indent_size')[0].value)
  assert_equal(['overridden', 'unset'],
    mapnew(simpleeditorconfig#Trace('tab_width'), (_, rule) => rule.status))
  assert_equal(['indent_size', 'indent_style'],
    getcompletion('SimpleEditorConfigExplain indent_', 'cmdline'))
  assert_match('effective.*indent_size = 2.*\.editorconfig:6',
    execute('SimpleEditorConfigExplain indent_size'))
  assert_notmatch('tab_width', execute('SimpleEditorConfigExplain indent_size'))
  assert_match('No matching', execute('SimpleEditorConfigExplain missing'))
  assert_match('SimpleEditorConfigExplain', maparg('<Plug>(simpleeditorconfig-explain)', 'n'))
  writefile(['[*]', 'indent_size=7'], CHILD)
  assert_equal('2', simpleeditorconfig#Trace('indent_size')[-1].value,
    'explain the applied rules until Reload')
  SimpleEditorConfigReload
  assert_equal('7', simpleeditorconfig#Trace('indent_size')[-1].value)
  assert_equal(7, &l:shiftwidth)
  enew
  assert_equal([], simpleeditorconfig#Trace())
finally
  delete(BASE, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
