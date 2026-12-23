vim9script

# Checkboxes belong to occurrences rather than list offsets. Keep them
# through filtering, rescans, native resume, and both export paths.
set hidden nomore
const ROOT = tempname()
const OTHER = tempname()
const SOURCE = ROOT .. '/cart.py'
const PEER = ROOT .. '/orders.py'
const FIRST = ['# price', '😀 单价 = price(1) + price(2)', '总计 = price(3)']
const ACTION = 'simple_resume_peek'
mkdir(ROOT .. '/.git', 'p')
mkdir(OTHER .. '/.git', 'p')
writefile(['before'], SOURCE)
writefile(['订单 = price(4)'], PEER)
execute 'edit ' .. fnameescape(SOURCE)
setline(1, FIRST)
cursor(2, 1)
execute 'set runtimepath^=' .. fnameescape(g:vimrc_root .. '/runtime')
runtime plugin/simplemulti.vim

def Card(): list<string>
  var ids = filter(popup_list(), (_, id) => getwinvar(id, 'vimrc_peek', false))
  return empty(ids) ? [] : getbufline(winbufnr(ids[0]), 1, '$')
enddef

def WaitFor(marker: string): list<string>
  for i in range(300)
    var rows = Card()
    if !empty(rows) && stridx(rows[0], marker) >= 0
      return rows
    endif
    sleep 10m
  endfor
  throw 'Missing ' .. marker .. ': ' .. string(Card())
enddef

def Boxes(): string
  return join(mapnew(filter(Card(), (_, row) => row =~# '^\[[x ]\]'), (_, row) => row[1]), '')
enddef

assert_equal([], g:VimrcWorkbenchCapabilities([ACTION]))
assert_equal('<Cmd>JVidePeek!<CR>', maparg(g:mapleader .. 'sH', 'n'))
assert_false(g:VimrcPeekReplaceWarning('not editing'))
JVidePeek price
WaitFor('1/5')
feedkeys("price(\<C-X>", 'xt')
assert_equal(' xxx', Boxes())
assert_match('已选 3', Card()[0])
feedkeys("\<C-E>", 'xt')
assert_match('空值删除', Card()[0])
# With an excluded cursor, start previewing the next included result.
feedkeys("小计e\<BS>&", 'xt')
assert_match('单价 = price(1) + 小计&(2)', join(Card()))
feedkeys("\<C-Q>\<C-A>\<Esc>", 'xt')
assert_equal(' xxx', Boxes())
assert_equal(FIRST, getline(1, '$'))
assert_equal([], getqflist())
feedkeys("\<C-R>", 'xt')
WaitFor('2/4')
assert_equal(' xxx', Boxes())
feedkeys("\<C-B>", 'xt')
assert_equal('   x', Boxes())
# File toggle applies only within the current filter.
feedkeys("\<C-U>", 'xt')
assert_equal('x   x', Boxes())
feedkeys("price(\<C-B>\<C-X>\<Esc>", 'xt')
assert_true(index(g:VimrcWorkbenchCapabilities()[: 143], ACTION) >= 0)
g:vimrc_workbench_disabled_actions = ['simple_peek_text']
assert_equal([], g:VimrcWorkbenchCapabilities([ACTION]))
unlet g:vimrc_workbench_disabled_actions

writefile(['订单 = price(4)', 'price(5)'], PEER)
assert_true(g:VimrcWorkbenchAction(ACTION))
WaitFor('1/5')
assert_equal(' xxxx', Boxes())
feedkeys("\<C-Q>", 'xt')
var qf = getqflist({items: 0, idx: 0})
assert_equal(1, qf.idx)
assert_equal([2, 3, 1, 2], mapnew(qf.items, (_, item) => item.lnum))
assert_equal(strlen('😀 单价 = price(1) + ') + 1, qf.items[0].col)
feedkeys(g:mapleader .. 'sH', 'xt')
WaitFor('1/5')
feedkeys(" cart\<End>\<C-X>\<C-L>", 'xt')
assert_equal([qf.items[0].col], mapnew(getloclist(0), (_, item) => item.col))
assert_equal(qf, getqflist({items: 0, idx: 0}))

JVidePeek!
WaitFor('3/3')
assert_equal(' x ', Boxes())
feedkeys("\<C-B>\<C-A>\<C-E>\<C-Q>\<C-L>", 'xt')
assert_equal('   ', Boxes())
assert_equal(qf, getqflist({items: 0, idx: 0}))
assert_equal(1, len(getloclist(0)))
feedkeys("\<C-X>\<Home>\<C-X>\<C-A>", 'xt')
assert_equal([], Card())
assert_equal(['price', 'price'], simplemulti#SelectionTexts())
assert_equal(1, simplemulti#Summary().primary)
SimpleMultiReplace amount
assert_equal(['# price', '😀 单价 = amount(1) + price(2)', '总计 = amount(3)'], getline(1, '$'))
assert_equal(['before'], readfile(SOURCE))

# The same address on an edited line must not inherit an old exclusion.
setline(1, ['# price', '😀 单价 = price(1) + price(9)', '总计 = price(3)'])
JVidePeek!
WaitFor('1/3')
assert_equal('xxx', Boxes())
assert_match('排除已失效', join(Card()))
feedkeys("\<C-E>" .. repeat('计', 171) .. "\<CR>", 'xt')
assert_match('超过 512 字节', join(Card()))
assert_false(g:VimrcReplaceActive())
feedkeys("\<C-U>总价", 'xt')
assert_notmatch('超过 512 字节', join(Card()))
assert_match('总价(1) + 总价(9)', join(Card()))
feedkeys("\<C-B>\<CR>", 'xt')
assert_match('请先勾选', join(Card()))
feedkeys("\<C-X>", 'xt')
assert_notmatch('请先勾选', join(Card()))
feedkeys("\<Esc>\<Esc>", 'xt')
execute 'edit ' .. fnameescape(OTHER .. '/cart.py')
assert_equal([], g:VimrcWorkbenchCapabilities([ACTION]))
try
  g:VimrcWorkbenchAction(ACTION)
  assert_report('resumed outside the original project')
catch /action is unavailable/
endtry
assert_equal([], Card())
delete(ROOT, 'rf')
delete(OTHER, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
