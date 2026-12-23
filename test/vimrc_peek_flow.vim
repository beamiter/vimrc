vim9script

# Exercise the controller without a language server, including the path
# from the native Quick Open hook to a real SimpleMulti edit.
set hidden nomore
const ROOT = tempname()
const SOURCE = ROOT .. '/订单.py'
const PEER = ROOT .. '/另一个.py'
mkdir(ROOT .. '/.git', 'p')
writefile(['old'], SOURCE)
writefile(['other'], PEER)
execute 'edit ' .. fnameescape(PEER)
setline(1, ['compute(5)', '另一行'])
const OTHER = bufnr()
execute 'edit ' .. fnameescape(SOURCE)
const ORIGINAL = ['# compute', '🇨🇳小计 = compute(1) + compute(2)', '未保存']
setline(1, ORIGINAL)
cursor(2, strlen('🇨🇳小计 = ') + 1)
const WIN = win_getid()
const BUF = bufnr()
const POS = getcurpos()
@/ = 'private'
setreg('"', 'untouched')
setqflist([{bufnr: BUF, lnum: 1, text: 'previous'}])
setloclist(0, [{bufnr: BUF, lnum: 3, text: 'existing'}])
const FIELDS = {id: 0, changedtick: 0}
const QF = getqflist(FIELDS)
const LOC = getloclist(0, FIELDS)
execute 'set runtimepath^=' .. fnameescape(g:vimrc_root .. '/runtime')
runtime plugin/simplemulti.vim

def Card(): list<string>
  var result = filter(popup_list(), (_, win) => getwinvar(win, 'vimrc_peek', false))
  return empty(result) ? [] : getbufline(winbufnr(result[0]), 1, '$')
enddef

def WaitFor(term: string): list<string>
  var start = reltime()
  while reltimefloat(reltime(start)) < 3.0
    var rows = Card()
    if !empty(rows) && stridx(rows[0], term) >= 0
      return rows
    endif
    sleep 10m
  endwhile
  throw 'Missing ' .. term .. ': ' .. string(Card())
enddef

def Intact()
  assert_equal([WIN, BUF, POS], [win_getid(), bufnr(), getcurpos()])
  assert_equal(QF, getqflist(FIELDS))
  assert_equal(LOC, getloclist(0, FIELDS))
  assert_equal('private', @/)
  assert_equal('untouched', getreg('"'))
  assert_equal(ORIGINAL, getline(1, '$'))
enddef

assert_equal('<Cmd>JVidePeek<CR>', maparg(g:mapleader .. 'sP', 'n'))
assert_match('上次搜索', execute('JVidePeek!'))
# No LSP means explicit text results, not an inferred definition.
VimrcPeek references
assert_match('项目文本.*compute', WaitFor('1/4')[0])
feedkeys("订单\<End>", 'xt')
assert_match('3/3', Card()[0])
feedkeys("\<C-R>", 'xt')
assert_match('订单', WaitFor('3/3')[0])
feedkeys("\<Esc>", 'xt')
Intact()
JVidePeek!
assert_match('订单', WaitFor('3/3')[0])
feedkeys("\<C-U>compute(", 'xt')
assert_match('1/3', Card()[0])
assert_match('本文件多选(2)', Card()[-1])
feedkeys(" 订单\<End>\<C-A>", 'xt')
assert_equal([], Card())
assert_equal(['compute', 'compute'], simplemulti#SelectionTexts())
assert_equal(2, simplemulti#Summary().primary)
Intact()
&l:undolevels = &l:undolevels
SimpleMultiReplace total
assert_equal(['# compute', '🇨🇳小计 = total(1) + total(2)', '未保存'], getline(1, '$'))
assert_equal(['compute(5)', '另一行'], getbufline(OTHER, 1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(ORIGINAL, getline(1, '$'))
assert_equal(['old'], readfile(SOURCE))
assert_equal(['other'], readfile(PEER))

# The Vim command, Visual mapping and remote hook all treat their input as
# literal data. A menu can be closed or replaced while the job is running.
cursor(2, strlen('🇨🇳小计 = ') + 1)
if exists('*getregion')
  feedkeys('v7l' .. g:mapleader .. 'sP', 'xt')
  assert_match('compute(', WaitFor('1/3')[0])
  feedkeys("\<Esc>", 'xt')
  assert_equal('untouched', getreg('"'))
endif
cursor(2, strlen('🇨🇳小计 = ') + 1)
VimrcGo
feedkeys("\<C-T>", 'xt')
WaitFor('1/4')
feedkeys("\<Esc>", 'xt')
VimrcGo !!compute(5)
WaitFor('1/1')
feedkeys("\<Esc>", 'xt')
g:vimrc_workbench_disabled_actions = ['simple_peek_text']
assert_false(g:VimrcWorkbenchQuery('!!compute'))
unlet g:vimrc_workbench_disabled_actions
assert_true(g:VimrcWorkbenchQuery('!!compute|let g:injected=1'))
feedkeys("\<Esc>", 'xt')
assert_false(exists('g:injected'))
assert_true(g:VimrcWorkbenchQuery('!!compute'))
WaitFor('1/4')
feedkeys("订单\<End>\<C-Q>", 'xt')
assert_equal([], Card())
var qf = getqflist({items: 0, idx: 0})
assert_equal(3, qf.idx)
assert_equal([1, 2, 2], mapnew(qf.items, (_, item) => item.lnum))
assert_equal(LOC, getloclist(0, FIELDS))
JVidePeek!
WaitFor('3/3')
feedkeys("\<C-L>", 'xt')
assert_equal(3, getloclist(0, {idx: 0}).idx)
assert_equal(qf, getqflist({items: 0, idx: 0}))

# Changing the source aborts an outstanding lookup, including before the
# first timer callback. A different project must not inherit a saved query.
JVidePeek compute
setline(1, '# another edit')
sleep 150m
assert_equal([], Card())
const SECOND = tempname()
mkdir(SECOND .. '/.git', 'p')
execute 'edit ' .. fnameescape(SECOND .. '/new.py')
assert_match('上次搜索', execute('JVidePeek!'))
assert_equal([], Card())
# A symlinked project must still match the name in the buffer table,
# including on Ctrl-A. No matches are read from the stale disk copy.
if has('unix') && executable('ln')
  const ALIAS = SECOND .. '/linked'
  system('ln -s ' .. shellescape(ROOT) .. ' ' .. shellescape(ALIAS))
  assert_equal(0, v:shell_error)
  writefile(['old'], ROOT .. '/linked.py')
  execute 'edit ' .. fnameescape(ALIAS .. '/linked.py')
  setline(1, 'via_link()')
  JVidePeek via_link
  assert_match('本文件多选(1)', WaitFor('1/1')[-1])
  feedkeys("\<C-A>", 'xt')
  assert_equal(['via_link'], simplemulti#SelectionTexts())
  assert_equal([], Card())
  delete(ALIAS)
endif
delete(ROOT, 'rf')
delete(SECOND, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
