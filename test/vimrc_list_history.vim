vim9script

set nomore
const SOURCE = win_getid()
const TMP = tempname()
mkdir(TMP .. '/autoload', 'p')
setline(1, ['one', 'two', 'three'])
cursor(2, 1)
var item = {bufnr: bufnr(), lnum: 1, col: 1, text: 'item'}
assert_equal('<Cmd>QFHistory<CR>', maparg(g:mapleader .. 'qh', 'n'))
assert_equal('<Cmd>LLHistory<CR>', maparg(g:mapleader .. 'qH', 'n'))
assert_match('暂无', execute('LLHistory'))
assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), 'simple_quickfix_history'))
for name in ['中文 | let g:injected = 1', 'build', 'build']
  setqflist([], ' ', {title: name, items: [item]})
  setloclist(0, [], ' ', {title: name, items: [item]})
endfor
var pos = getpos('.')
var origin = getqflist({id: 0, changedtick: 0})
var local = getloclist(0, {id: 0, changedtick: 0})
# Even without plugins, choose by newest-first order. Do not jump to a match.
feedkeys(g:mapleader .. "qh2\<CR>", 'xt')
assert_equal(2, getqflist({nr: 0}).nr)
assert_equal(SOURCE, win_getid())
assert_equal(pos, getpos('.'))
assert_true(getqflist({winid: 0}).winid > 0)
assert_equal(local, getloclist(0, {id: 0, changedtick: 0}))
cclose
silent cnewer
assert_equal(origin, getqflist({id: 0, changedtick: 0}))

writefile(['vim9script', 'export def Pick(spec: dict<any>)',
  '  g:picker = spec', 'enddef'], TMP .. '/autoload/simplefinder.vim')
execute 'source ' .. fnameescape(TMP .. '/autoload/simplefinder.vim')
VimrcAction simple_quickfix_history
assert_equal(3, len(g:picker.items))
assert_match('^[*] #3', g:picker.items[0].display)
assert_match('中文', g:picker.items[-1].display)
assert_equal(origin, getqflist({id: 0, changedtick: 0}))
g:picker.Accept(g:picker.items[-1], '')
assert_false(exists('g:injected'))
assert_equal(1, getqflist({nr: 0}).nr)
assert_equal(3, getqflist({nr: '$'}).nr)
assert_equal(pos, getpos('.'))
# Replace the history entry at number 2, then replay its old callback.
setqflist([], ' ', {items: [item], title: 'replacement'})
g:picker.Accept(g:picker.items[1], '')
assert_equal('replacement', getqflist({title: 0}).title)
cclose

VimrcAction simple_loclist_history
split
g:picker.Accept(g:picker.items[1], '')
assert_equal(3, getloclist(0, {nr: 0}).nr)
close
setloclist(0, [], 'a', {nr: 2, items: [item]})
g:picker.Accept(g:picker.items[1], '')
assert_equal(3, getloclist(0, {nr: 0}).nr)
g:picker.Accept(g:picker.items[2], '')
assert_equal(1, getloclist(0, {nr: 0}).nr)
assert_equal(SOURCE, win_getid())
assert_equal(pos, getpos('.'))
assert_equal('replacement', getqflist({title: 0}).title)
lclose
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
