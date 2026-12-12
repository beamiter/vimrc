vim9script

set nomore ignorecase diffopt+=iwhite
const A = ['<<<<<<< HEAD', '我方 💡', '||||||| common', '基线', '=======', '对方', '>>>>>>> origin/abc']
const B = ['<<<<<<<<<<<', '===========', 'right', '>>>>>>>>>>>']
const C = ['<<<<<<< a', 'left', '=======', '>>>>>>> b']
const RAW = ['标题', '=======', '  <<<<<<< no'] + A + B + ['gap'] + C + ['end']
const BLOCKS = g:VimrcMergeBlocks(RAW)
assert_equal([[4, 10], [11, 14], [16, 19]], mapnew(BLOCKS, (_, b) => [b.first, b.last]))
assert_equal(['HEAD', 'common', 'origin/abc'],
  [BLOCKS[0].ours_label, BLOCKS[0].base_label, BLOCKS[0].theirs_label])
assert_equal(['我方 💡'], g:VimrcMergeChoice(BLOCKS[0], 'ours'))
assert_equal(['对方'], g:VimrcMergeChoice(BLOCKS[0], 'theirs'))
assert_equal(['基线'], g:VimrcMergeChoice(BLOCKS[0], 'base'))
assert_equal(['我方 💡', '对方'], g:VimrcMergeChoice(BLOCKS[0], 'both'))
assert_equal(['对方', '我方 💡'], g:VimrcMergeChoice(BLOCKS[0], 'reverse'))
assert_equal([], g:VimrcMergeChoice(BLOCKS[1], 'ours'))
assert_false(BLOCKS[1].has_base)
assert_equal([], g:VimrcMergeChoice(BLOCKS[2], 'theirs'))
assert_equal([], g:VimrcMergeBlocks(['=======', '>>> 1+1', '======= example', '    <<<<<<<', '<<<<mark']))
assert_equal(['>>> 1+1', '2'], g:VimrcMergeBlocks(['<<<<<<<', '>>> 1+1', '2', '=======', '>>>>>>>'])[0].ours)
assert_equal(['>>> 1+1', '2'], g:VimrcMergeChoice(BLOCKS[0], ['>>> 1+1', '2']))
var short = g:VimrcMergeBlocks(['<<<', '|||', '===', '>>>'])[0]
assert_true(short.has_base)
assert_equal([], short.base)

def Verify(raw: list<string>, choices: list<any>, expected: list<string>): dict<any>
  var plan = g:VimrcMergeResult(raw, g:VimrcMergeBlocks(raw), choices)
  assert_equal(expected, plan.text, string(choices))
  assert_equal(raw, g:VimrcHunkText(raw, plan.text, plan.hunks, repeat([false], len(plan.hunks))))
  assert_equal(expected, g:VimrcHunkText(raw, plan.text, plan.hunks, repeat([true], len(plan.hunks))))
  return plan
enddef

const PART = Verify(RAW, ['base', '', 'delete'], RAW[: 2] + ['基线'] + B + ['gap', 'end'])
assert_equal(2, PART.count)
assert_equal([4, 5, 10], PART.starts)
assert_equal(0, Verify(RAW, ['', '', ''], RAW).count)
const MIXED = Verify(RAW, [['定制', ''], 'both', []], RAW[: 2] + ['定制', '', 'right', 'gap', 'end'])
assert_equal([{old: 3, new: 3, removed: 11, added: 3}, {old: 15, new: 7, removed: 4, added: 0}], MIXED.hunks)
assert_equal(3, MIXED.count)
Verify(A + B, ['delete', 'ours'], [''])
Verify(A, [['']], [''])
Verify(B + C, ['theirs', 'ours'], ['right', 'left'])
Verify(A + B + C, ['', 'ours', ''], A + C)
Verify(repeat(A, 1000), repeat(['base'], 1000), repeat(['基线'], 1000))

def Reject(Operation: func, reason: string)
  try
    Operation()
    assert_report('should have rejected ' .. reason)
  catch
    assert_match(reason, v:exception, v:throwpoint)
  endtry
enddef

Reject(() => g:VimrcMergeBlocks(A[: -2]), '没有结束')
Reject(() => g:VimrcMergeBlocks(['<<<<<<< a'] + A), '嵌套')
Reject(() => g:VimrcMergeBlocks(['<<<<<<<', '=======', '>>>>>>>>']), '宽度')
Reject(() => g:VimrcMergeBlocks(['<<<<<<<', '|||||| base', '=======', '>>>>>>>']), '宽度')
Reject(() => g:VimrcMergeBlocks(['<<<<<<<', '<<<', '===', '>>>', '=======', '>>>>>>>']), '嵌套')
Reject(() => g:VimrcMergeBlocks(['<<<<<<<', '=======', '=======', '>>>>>>>']), '次序')
Reject(() => g:VimrcMergeBlocks(['<<<<<<<', '>>>>>>>']), '次序')
Reject(() => g:VimrcMergeBlocks(['>>>>>>> b']), '缺失')
Reject(() => g:VimrcMergeBlocks(repeat(C, 1001)), '1000')
Reject(() => g:VimrcMergeChoice(BLOCKS[1], 'base'), '没有共同基线')
Reject(() => g:VimrcMergeChoice(BLOCKS[1], 'unknown'), '无效')
Reject(() => g:VimrcMergeChoice(BLOCKS[0], A), '标记')
Reject(() => g:VimrcMergeChoice(BLOCKS[0], ["a\nb"]), '二进制')
Reject(() => g:VimrcMergeChoice(BLOCKS[0], ["ab\r"]), '行尾')
Reject(() => g:VimrcMergeChoice(BLOCKS[0], [repeat('a', 20000)]), '超长行')
Reject(() => g:VimrcMergeResult(RAW, BLOCKS, ['']), '已变化')
Reject(() => g:VimrcMergeResult(RAW, reverse(copy(BLOCKS)), ['', '', '']), '已变化')

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
