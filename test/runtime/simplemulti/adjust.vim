vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

setreg('"', 'keep')
@/ = 'original'
assert_false(simplemulti#Adjust())
assert_false(exists('b:simplemulti_state'))

# Each selected value is adjusted independently, across dirty UTF-8 lines.
# Growing and shrinking fields must not shift later slots on the same line.
var original = ['端口 009, 9, +001, 10', 'keep 0x10', '😀 -001, -10, 099']
setline(1, original)
&l:undolevels = &l:undolevels
for [key, expected] in [
    [':SimpleMultiAdjust', ['端口 010, 10, +002, 11', 'keep 0x10', '😀 000, -9, 100']],
    [':SimpleMultiAdjust -02', ['端口 007, 7, -001, 8', 'keep 0x10', '😀 -003, -12, 097']],
    ["3\<Plug>(simplemulti-increment)", ['端口 012, 12, +004, 13', 'keep 0x10', '😀 002, -7, 102']],
    ["\<Plug>(simplemulti-decrement)", ['端口 008, 8, +000, 9', 'keep 0x10', '😀 -002, -11, 098']]]
  # Select only the numbers on the first and last lines.
  SimpleMultiSearch \m\%(^\|[ ,]\)\zs[+-]\=\d\+\ze\%(,\|$\)
  assert_equal(7, simplemulti#Summary().count)
  if key[0] ==# ':'
    execute key
  else
    feedkeys(key, 'xt')
  endif
  assert_equal(expected, getline(1, '$'), key)
  assert_true(&modified)
  assert_equal({}, simplemulti#Summary())
  assert_false(simplemulti#CanUndoSelection())
  silent undo
  doautocmd <nomodeline> TextChanged
  assert_equal(original, getline(1, '$'))
endfor

# A failed last field leaves all previous fields and the undo tree alone.
enew!
for bad in ['-', '0xA', '1.5', '1e2', '3px', '中文', "1\u0301", '９',
    '9223372036854775808', '-9223372036854775809', '9223372036854775807']
  setline(1, '007 998 ' .. bad)
  SimpleMultiSearch \m\S\+
  var before = simplemulti#SelectionSnapshot()
  var original_tick = b:changedtick
  assert_false(simplemulti#Adjust(), bad)
  assert_equal(original_tick, b:changedtick)
  assert_equal(before, simplemulti#SelectionSnapshot())
  assert_equal('007 998 ' .. bad, getline(1))
endfor

setline(1, '9 -9223372036854775808')
SimpleMultiSearch \m\S\+
var saved = simplemulti#SelectionSnapshot()
var tick = b:changedtick
var sequence = undotree().seq_cur
for delta in ['-1', '-0', '0x10', '1 2', '+', '1e5', '-9223372036854775809', '9223372036854775808']
  assert_false(simplemulti#Adjust(delta), delta)
endfor
SimpleMultiAdjust 1|let g:injected=1
assert_false(exists('g:injected'))
setlocal readonly
assert_false(simplemulti#Adjust())
setlocal noreadonly nomodifiable
assert_false(simplemulti#Adjust())
setlocal modifiable undolevels=-1
assert_false(simplemulti#Adjust())
setlocal undolevels=1000
g:simplemulti_max_selections = 1
assert_false(simplemulti#Adjust())
g:simplemulti_max_selections = 1000
assert_equal(saved, simplemulti#SelectionSnapshot())
assert_true(simplemulti#CanUndoSelection())
assert_equal(tick, b:changedtick)
assert_equal(sequence, undotree().seq_cur)

SimpleMultiAdjust +0001
assert_equal('10 -9223372036854775807', getline(1))
setline(1, '0 9223372036854775807')
SimpleMultiSearch \m\S\+
SimpleMultiAdjust -9223372036854775808
assert_equal('-9223372036854775808 -1', getline(1))
SimpleMultiSearch \m\S\+
SimpleMultiAdjust 9223372036854775807
assert_equal('-1 9223372036854775806', getline(1))
SimpleMultiSearch \m\S\+
setline(1, 'another edit')
assert_false(simplemulti#Adjust())
assert_equal('another edit', getline(1))

enew!
setline(1, ['10', '20'])
SimpleMultiBelow
assert_false(simplemulti#Adjust())
assert_equal('vertical', simplemulti#Summary().kind)
assert_equal(['10', '20'], getline(1, '$'))
assert_equal('keep', getreg('"'))
assert_equal('original', @/)

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
