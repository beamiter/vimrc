vim9script

set nomore
const ROOT = tempname()
mkdir(ROOT, 'p')
execute 'edit ' .. fnameescape(ROOT .. '/中文 #1.txt')
setline(1, ['work', 'text', 'third'])
cursor(2, 2)
const ORIGIN = win_getid()
const POS = getpos('.')
const OTHER = bufadd(ROOT .. '/other [a].txt')
const A = {bufnr: bufnr(), lnum: 1, col: 3, end_col: 5, text: 'alpha', type: 'W',
  user_data: {request: 88}}
const B = {bufnr: OTHER, lnum: 12, col: 4, text: '中文', type: 'E', module: 'other',
  user_data: {name: 'original'}}
const C = {bufnr: bufnr(), lnum: 2, col: 2, text: 'beta', type: 'E'}
const OLD = {bufnr: bufnr(), lnum: 3, text: 'old warning', type: 'W'}
const HEADER = {valid: 0, text: 'header'}
const BEFORE = [A, OLD, OLD, HEADER]
const AFTER = [extend(copy(A), {user_data: {request: 99}}), A, OLD, B, C, HEADER]
g:events = 0
autocmd User SimpleResultsChanged g:events += 1
assert_false(g:VimrcResultAction(false, 'transfer'))
assert_false(g:VimrcResultAction(true, 'delta'))
assert_false(g:VimrcHasResultSource(true))
assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), 'simple_quickfix_delta'))
assert_equal('<Cmd>LLToQF<CR>', maparg(g:mapleader .. 'qT', 'n'))
setqflist([], ' ', {title: 'previous', items: BEFORE})
assert_false(g:VimrcResultAction(false, 'delta'))
setqflist([], ' ', {title: 'current', items: AFTER, idx: 4})
const CURRENT = getqflist({items: 0, id: 0, changedtick: 0, idx: 0})
const ROWS = CURRENT.items
setqflist([], ' ', {title: 'later', items: AFTER})
silent colder
for bad in ['2', '9', '-1', '1xx', '1 | let g:oops = 1']
  assert_false(g:VimrcResultAction(false, 'delta', false, bad))
endfor
assert_false(exists('g:oops'))
assert_equal(0, g:events)
assert_equal(CURRENT, getqflist({items: 0, id: 0, changedtick: 0, idx: 0}))
autocmd User VimrcWorkbenchChanged ++once throw 'broken display hook'
assert_true(g:VimrcWorkbenchAction('simple_quickfix_delta'))
assert_equal([ROWS[1], ROWS[3], ROWS[4]], getqflist())
assert_equal(2, getqflist({idx: 0}).idx)
assert_equal(4, getqflist({nr: 0}).nr)
assert_equal('later', getqflist({nr: 3, title: 0}).title)
assert_equal(1, g:events)
assert_true(g:VimrcHasResultSource(false))
QFFilter ^中文$
assert_equal([ROWS[3]], getqflist())
feedkeys(g:mapleader .. 'qr', 'xt')
assert_equal(4, getqflist({nr: 0}).nr)
QFSource
assert_equal(CURRENT, getqflist({items: 0, id: 0, changedtick: 0, idx: 0}))
assert_equal(4, g:events)
assert_false(g:VimrcHasResultSource(false))
assert_false(g:VimrcResultAction(false, 'delta', false, '3'))
QFNew! 1
assert_equal([ROWS[2]], getqflist())
QFSource
assert_equal(1, getqflist({nr: 0}).nr)
silent :2chistory
assert_equal(POS, getpos('.'))

# A transfer keeps the full metadata and both stacks. Exports from a result
# window use the owner and preserve focus, even with another list open.
setloclist(0, [], ' ', {title: 'old local', items: BEFORE})
VimrcAction simple_quickfix_transfer
assert_equal(ROWS, getloclist(0))
assert_equal(4, getloclist(0, {idx: 0}).idx)
assert_equal(ORIGIN, win_getid())
assert_equal(POS, getpos('.'))
assert_false(bufloaded(OTHER))
var copied = getloclist(0)
copied[0].user_data.request = 100
assert_equal(99, getqflist()[0].user_data.request)
LLNew 1
assert_equal([ROWS[1], ROWS[3], ROWS[4]], getloclist(0))
VimrcAction simple_loclist_source
assert_equal(copied, getloclist(0))
LLFilter ^中文$
const FILTERED = getloclist(0, {items: 0, id: 0, changedtick: 0})
assert_false(g:VimrcResultAction(true, 'transfer', true))
LLToQF
assert_equal([ROWS[3]], getqflist())
silent lolder
QFSource
assert_equal(FILTERED, getloclist(0, {items: 0, id: 0, changedtick: 0}))
LLSource
LLSource
assert_equal(CURRENT.id, getqflist({id: 0}).id)
assert_equal(POS, getpos('.'))
assert_equal(ORIGIN, win_getid())
lclose
const QFWIN = getqflist({winid: 0}).winid
assert_true(win_gotoid(QFWIN))
QFToLL!
assert_equal(QFWIN, win_getid())
assert_equal([ROWS[0], ROWS[1], ROWS[2], ROWS[4]], getloclist(ORIGIN))
const LLWIN = getloclist(ORIGIN, {winid: 0}).winid
assert_true(LLWIN > 0 && win_gotoid(LLWIN))
LLToQF
assert_equal(LLWIN, win_getid())
assert_equal(getloclist(ORIGIN), getqflist())
assert_true(win_gotoid(ORIGIN))
assert_equal(POS, getpos('.'))
setloclist(0, [], 'a', {items: [OLD]})
assert_false(g:VimrcHasResultSource(false), 'modified source is stale')
assert_false(g:VimrcResultAction(false, 'source'))
cclose
lclose

# Only follow a location list back to the window that owns it.
new
const OTHER_WIN = win_getid()
setloclist(0, [], ' ', {items: [C], title: 'other owner'})
LLToQF
setloclist(0, [], ' ', {items: [B], title: 'newer local'})
win_gotoid(ORIGIN)
const OWN_LIST = getloclist(0, {id: 0}).id
QFSource
assert_equal(ORIGIN, win_getid())
assert_equal(OWN_LIST, getloclist(0, {id: 0}).id)
assert_equal('other owner', getloclist(OTHER_WIN, {title: 0}).title)
win_execute(OTHER_WIN, 'lclose | close')
assert_false(g:VimrcHasResultSource(false))
assert_false(g:VimrcResultAction(false, 'source'))

# A provider can supply arbitrary context. Invalid metadata cannot dispatch.
for ctx in ['hello', [], {vimrc: ['refine']}, {vimrc: 'delta', source_id: -1},
    {vimrc: 'transfer', source_location: false, source_window: '0', source_id: 1, source_tick: 1}]
  setqflist([], ' ', {items: [A], context: ctx})
  assert_false(g:VimrcHasResultSource(false))
endfor
const SELF = getqflist({id: 0, changedtick: 0})
setqflist([], 'a', {context: {vimrc: 'delta', source_id: SELF.id, source_location: false,
  source_tick: SELF.changedtick + 1, source_window: 0}})
assert_false(g:VimrcHasResultSource(false))

# There can be enough room to create a list but no room for a third split.
# Publication still succeeds and the result is available for later use.
silent! cclose
silent! lclose
if &lines >= 20
  var minimum = &lines / 3
  &winheight = minimum + 1
  &winminheight = minimum
  split
  var events = g:events
  assert_true(g:VimrcResultAction(false, 'transfer'))
  assert_equal(events + 1, g:events)
  assert_equal(1, len(getloclist(0)))
  assert_equal(0, getloclist(0, {winid: 0}).winid)
endif
delete(ROOT, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
