vim9script

set nomore
const SOURCE = win_getid()
const ROOT = tempname()
mkdir(ROOT, 'p')
execute 'edit ' .. fnameescape(ROOT .. '/a test.txt')
setline(1, ['first', 'second'])
cursor(2, 2)
const POSITION = getpos('.')
const OTHER = bufadd(ROOT .. '/中文 #[1].txt')
const ROWS = [
  {bufnr: bufnr(), lnum: 1, col: 1, text: 'first', type: 'I'},
  {bufnr: bufnr(), lnum: 2, col: 2, end_col: 4, end_lnum: 2, type: 'E',
    text: 'error: 中文', user_data: {key: '中文'}},
  {bufnr: OTHER, lnum: 9, col: 12, module: 'component', text: 'more', type: 'W'},
  {valid: 0, text: 'footer'},
]
g:result_events = 0
autocmd User SimpleResultsChanged g:result_events += 1
assert_false(g:VimrcRefineResults(false, true))
assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), 'simple_quickfix_filter'))
setqflist([], ' ', {items: ROWS, idx: 2, title: 'first build'})
const ORIGINAL = getqflist({items: 0, id: 0, changedtick: 0, idx: 0})
setqflist([], ' ', {items: ROWS, title: 'second build'})
silent colder
setloclist(0, [], ' ', {items: ROWS, title: 'diagnostics'})
const LOCAL = getloclist(0, {id: 0, changedtick: 0})
@/ = 'unchanged'
autocmd User SimpleResultsChanged ++once throw 'broken display hook'
QFFilter 中文
assert_equal(3, getqflist({nr: 0}).nr, 'newer build must survive')
assert_equal('second build', getqflist({nr: 2, title: 0}).title)
assert_equal(ORIGINAL.items[1 : 2], getqflist())
assert_equal(1, getqflist({idx: 0}).idx)
assert_equal(ORIGINAL.id, getqflist({context: 0}).context.source_id)
assert_equal(LOCAL, getloclist(0, {id: 0, changedtick: 0}))
assert_false(bufloaded(OTHER))
assert_equal(SOURCE, win_getid())
assert_equal(POSITION, getpos('.'))
assert_equal(1, g:result_events)
assert_true(getqflist({winid: 0}).winid > 0)
silent :1chistory
assert_equal(ORIGINAL, getqflist({items: 0, id: 0, changedtick: 0, idx: 0}))
feedkeys(g:mapleader .. 'qu', 'xt')
assert_equal([ORIGINAL.items[0], ORIGINAL.items[2]], getqflist())
assert_equal(2, g:result_events)
cclose

const QF = getqflist({id: 0, changedtick: 0})
VimrcActions simple_loclist_filter
feedkeys("\<CR>component\<CR>", 'xt')
assert_equal([ORIGINAL.items[2]], getloclist(0))
assert_equal(3, g:result_events)
assert_equal(SOURCE, win_getid())
assert_equal(POSITION, getpos('.'))
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal('unchanged', @/)
silent lolder
LLFilter! first
assert_equal(ORIGINAL.items[1 :], getloclist(0))
VimrcAction simple_loclist_files
assert_equal(ORIGINAL.items[1 : 2], getloclist(0))
lclose

# Invalid patterns, empty results and cancellation must be non-destructive.
assert_false(g:VimrcRefineResults(false, false, '\('))
QFFilter bogus | let g:injected = 1
assert_false(exists('g:injected'))
feedkeys(g:mapleader .. "qf\<CR>", 'xt')
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(0, getqflist({winid: 0}).winid)
assert_equal(5, g:result_events)
assert_equal(POSITION, getpos('.'))

# A command-line mapping can simulate a provider refresh during input.
def Update(): string
  setqflist([], ' ', {items: ROWS, title: 'new owner'})
  return 'first'
enddef
cnoremap <expr> <F6> <SID>Update()
feedkeys(g:mapleader .. "qf\<F6>\<CR>", 'xt')
assert_equal('new owner', getqflist({title: 0}).title)
assert_equal(5, g:result_events)
delete(ROOT, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
