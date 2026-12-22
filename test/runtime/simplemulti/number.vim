vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
runtime plugin/simplemulti.vim

setreg('"', 'keep')
@/ = 'original'
assert_false(simplemulti#Number())
assert_false(exists('b:simplemulti_state'))
assert_equal('<Cmd>SimpleMultiNumber<CR>', maparg('<Plug>(simplemulti-number)', 'n'))

# Selection order wraps from the last match. Numbering still starts at
# the top of the file and leaves UTF-8 text outside the ranges intact.
var original = ['中 tmp tmp', 'between', 'tmp 😀 tmp']
setline(1, original)
&l:undolevels = &l:undolevels
cursor(3, 10)
simplemulti#SelectNext(3)
assert_equal(4, simplemulti#Summary().count)
assert_equal(3, simplemulti#GetState().items[0].lnum)
feedkeys("\<Plug>(simplemulti-number)", 'xt')
assert_equal(['中 1 2', 'between', '3 😀 4'], getline(1, '$'))
assert_equal({}, simplemulti#Summary())
assert_false(simplemulti#CanUndoSelection())
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(original, getline(1, '$'))
assert_equal([], prop_list(1) + prop_list(3))

# Signed decimal arguments, not octal. Width is a minimum digit count,
# excluding a minus sign. Check adjacent slots and heterogeneous ranges.
enew!
setline(1, ['猫猫 ☀', "e\u0301 😀"])
&l:undolevels = &l:undolevels
SimpleMultiSearch \m\S
SimpleMultiNumber +0008 -005 03
assert_equal(['008003 -002', '-007 -012'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(['猫猫 ☀', "e\u0301 😀"], getline(1, '$'))

# Upward insertion cursors clamp to short lines and consume no bytes.
enew!
setline(1, ['abc', '', '中xyz'])
cursor(3, 4)
:2SimpleMultiAbove
assert_equal('vertical', simplemulti#Summary().kind)
assert_true(simplemulti#Number("9\t1\t1"))
assert_equal(['ab9c', '10', '中11xyz'], getline(1, '$'))
assert_equal({}, simplemulti#Summary())

# A mixed set replaces text and inserts at empty cursors in the same edit.
enew!
setline(1, ['one', 'one', 'three'])
&l:undolevels = 0
cursor(1, 1)
SimpleMultiNext
SimpleMultiBelow
SimpleMultiNumber 9
assert_equal(['9', '10', '11three'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(['one', 'one', 'three'], getline(1, '$'))

enew!
setline(1, '1,2,3')
SimpleMultiSearch \d
var saved = simplemulti#SelectionSnapshot()
var tick = b:changedtick
var sequence = undotree().seq_cur
assert_false(simplemulti#Number())
for arg in ['1.2', '1e3', 'bad', '-', '0x80', '+', '1 +3 -1', '1 1 65',
    '1 1 3 extra', "1\n1", '1|let g:injected=1', '9223372036854775808',
    '-9223372036854775809', '0 9223372036854775808', '0 -9223372036854775809',
    '1 1 999999999999999999999999999999', '9223372036854775806 1',
    '-9223372036854775807 -1', '0 -9223372036854775808']
  assert_false(simplemulti#Number(arg), arg)
endfor
SimpleMultiNumber 1|let g:injected=1
assert_false(exists('g:injected'))
setlocal readonly
assert_false(simplemulti#Number('5'))
setlocal noreadonly nomodifiable
assert_false(simplemulti#Number('5'))
setlocal modifiable undolevels=-1
assert_false(simplemulti#Number('5'))
setlocal undolevels=1000
g:simplemulti_max_selections = 2
assert_false(simplemulti#Number('5'))
g:simplemulti_max_selections = 1000
assert_equal('1,2,3', getline(1))
assert_equal(saved, simplemulti#SelectionSnapshot())
assert_true(simplemulti#CanUndoSelection())
assert_equal(tick, b:changedtick)
assert_equal(sequence, undotree().seq_cur)

# Each term fits. Computing start + i * step would overflow at i = 2.
SimpleMultiNumber -9223372036854775807 9223372036854775807
assert_equal('-9223372036854775807,0,9223372036854775807', getline(1))
setline(1, 'a b')
SimpleMultiSearch \k
SimpleMultiNumber 0 -9223372036854775808
assert_equal('0 -9223372036854775808', getline(1))
SimpleMultiSearch \m\S\+
SimpleMultiNumber -09223372036854775808 1 20
assert_equal('-09223372036854775808 -09223372036854775807', getline(1))
SimpleMultiSearch \m\S\+
SimpleMultiNumber -0 0 64
assert_equal(repeat('0', 64) .. ' ' .. repeat('0', 64), getline(1))
SimpleMultiSearch \m\S\+
SimpleMultiNumber 7
assert_equal('7 8', getline(1))
SimpleMultiSearch \m\S\+
setline(1, 'stale')
assert_false(simplemulti#Number())
assert_equal('stale', getline(1))
assert_equal('keep', getreg('"'))
assert_equal('original', @/)

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
