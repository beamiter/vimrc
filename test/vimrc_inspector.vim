vim9script

set nomore hidden columns=144 lines=40
const TMP = tempname()
const ROOT = TMP .. '/测试 #1'
const FILE = ROOT .. '/test_中文.py'
const OTHER = ROOT .. '/second.py'
mkdir(ROOT .. '/.git', 'p')
mkdir(TMP .. '/autoload')
writefile(['# top', '中文 = 1'] + mapnew(range(20), (i, _) => printf('def test_%d(): pass', i + 1)), FILE)
writefile(['second'], OTHER)
execute 'set runtimepath^=' .. fnameescape(TMP)
g:reads = 0
g:issues = [
  {line: 2, column: 4, text: "类型不符\n| let g:trap = 1", kind: 'error', fresh: true},
  {line: 3, column: 1, text: 'old', kind: 'warning', fresh: false}]
g:hunks = [{lnum: 2, end_lnum: 2, old_count: 1, new_count: 1}]
g:symbols = [{lnum: 4, column: 5, name: '函数' .. repeat('字', 100), kind: 'method', container_name: '类'}]
for [plugin, name, data] in [['simplecc', 'DiagnosticSnapshot', 'issues'],
    ['simplegit', 'HunkSnapshot', 'hunks'], ['simpletreesitter', 'SymbolSnapshot', 'symbols']]
  var script = TMP .. '/autoload/' .. plugin .. '.vim'
  writefile(['vim9script', 'export def ' .. name .. '(buf: number, limit: number = 128): dict<any>',
    '  g:reads += 1',
    '  return {items: buf == g:src ? deepcopy(g:' .. data .. ') : [], partial: true}',
    'enddef'], script)
  execute 'source ' .. fnameescape(script)
endfor

def Keys(keys: string)
  feedkeys(keys, 'xt')
enddef

def Body(): string
  return join(getline(1, '$'), "\n")
enddef

def Card(): number
  return get(filter(popup_list(), (_, id) => getwinvar(id, 'vimrc_inspector_card', false)), 0, 0)
enddef

assert_equal('<Cmd>VimrcInspector<CR>', maparg(g:mapleader .. 'vi', 'n'))
assert_equal('<Cmd>VimrcInspectorFocus<CR>', maparg(g:mapleader .. 'vI', 'n'))
assert_false(g:VimrcInspector())
execute 'edit ' .. fnameescape(FILE)
const WIN = win_getid()
g:src = bufnr()
var fileItems = g:VimrcWorkbenchFileItems()
assert_true(g:VimrcWorkbenchFileItemsEnabled())
assert_true(!empty(fileItems))
assert_true(len(fileItems) <= 128)
assert_equal(fileItems, g:VimrcWorkbenchFileItems())
for item in fileItems
  assert_match('^[0-9a-f]\{64}$', item.fingerprint)
  assert_true(item.line > 0 && item.column > 0)
  assert_true(strchars(item.label) <= 256)
endfor
g:vimrc_native_file_items = false
assert_equal([], g:VimrcWorkbenchFileItems())
g:vimrc_native_file_items = true
assert_true(index(mapnew(fileItems, (_, item) => item.kind), 'symbol') >= 0)
var keepPosition = getcurpos()
assert_true(g:VimrcWorkbenchQueryV3('['))
assert_equal(keepPosition, getcurpos())
feedkeys("\<Esc>", 'xt')
assert_true(empty(popup_list()))
g:vimrc_native_file_items = false
assert_true(g:VimrcWorkbenchQueryV3('[symbol'))
feedkeys("\<CR>", 'xt')
assert_equal(4, line('.'))
g:vimrc_native_file_items = true
cursor(1, 1)
assert_true(g:VimrcWorkbenchQueryV3('[symbol'))
g:symbols[0].name = 'changed'
feedkeys("\<CR>", 'xt')
assert_equal(1, line('.'))
g:symbols[0].name = '函数' .. repeat('字', 100)
cursor(1, 1)
VimrcGo [
feedkeys("函数\<BS>数\<CR>", 'xt')
assert_equal(4, line('.'))
cursor(1, 1)
g:vimrc_workbench_disabled_actions = ['simple_inspector']
assert_false(g:VimrcWorkbenchFileItemsEnabled())
assert_false(g:VimrcWorkbenchQueryV3('['))
unlet g:vimrc_workbench_disabled_actions
g:simpleremote_workspace = {id: 1}
assert_equal([], g:VimrcWorkbenchFileItems())
assert_false(g:VimrcWorkbenchQueryV3('['))
unlet g:simpleremote_workspace
setpos('.', keepPosition)
g:reads = 0

b:simplegit_status_dict = {head: 'main', changed: 1}
g:vimrc_tests = {}
g:vimrc_tests[ROOT] = {pytest: ['sh', '-c', 'printf "%s" "$1" > chosen', 'fixture']}
setqflist([{bufnr: g:src, lnum: 4, text: 'keep'}])
setloclist(0, [{bufnr: g:src, lnum: 3, text: 'local'}])
setreg('"', 'unchanged')
const QF = getqflist({id: 0, changedtick: 0, idx: 0})
const LL = getloclist(0, {id: 0, changedtick: 0, idx: 0})
cursor(1, 1)
const POS = getcurpos()
const TICK = b:changedtick
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_inspector') >= 0)
assert_equal(0, g:reads)
VimrcAction simple_inspector
const PANEL = win_getid()
const PBUF = bufnr()
assert_equal('vimrcinspector', &ft)
assert_equal('nofile', &bt)
assert_equal(48, winwidth(0))
assert_false(&modifiable || &modified || &buflisted || &swapfile)
assert_match('main.*[~]1', Body())
assert_match('类型不符', Body())
assert_notmatch('old', Body())
assert_match('Git 改动', Body())
assert_match('类.函数.*…', Body())
assert_true(indexof(getline(1, '$'), (_, text) => strwidth(text) >= winwidth(0)) < 0)

Keys('dp')
assert_true(Card() > 0)
assert_equal(POS, getcurpos(WIN))
assert_equal(TICK, getbufvar(g:src, 'changedtick'))
assert_false(exists('g:trap'))
g:reads = 0
for i in range(15)
  doautocmd User SimpleCCDiagnosticsChanged
endfor
sleep 180m
assert_equal(3, g:reads, 'coalesced provider updates')
Keys("\<CR>")
assert_equal(WIN, win_getid())
assert_equal([2, 4], getcurpos()[1 : 2])
assert_equal(0, Card())
assert_equal(QF, getqflist({id: 0, changedtick: 0, idx: 0}))
assert_equal(LL, getloclist(0, {id: 0, changedtick: 0, idx: 0}))
assert_equal('unchanged', getreg('"'))

# Another diagnostic or hunk can take the same line without a text edit.
cursor(1, 1)
VimrcInspectorFocus
Keys('d')
g:issues[0].text = 'replacement'
Keys("\<CR>")
assert_equal(POS, getcurpos(WIN))
VimrcInspectorFocus
Keys('h')
g:hunks[0].old_count = 2
Keys("\<CR>")
assert_equal(POS, getcurpos(WIN))
VimrcInspectorFocus
Keys("s\<CR>")
assert_equal([4, 5], getcurpos()[1 : 2])

# Expanding selects the first hidden item. Collapsing returns to its own
# control even if long lists shifted every row below it.
VimrcInspectorFocus
Keys("tk\<CR>")
assert_notmatch('test_1$', Body())
Keys('t')
assert_match('test_1$', getline('.'))
Keys("5j\<CR>")
assert_match('test_6$', getline('.'))
Keys("15j\<CR>")
assert_match('展开其余 15', getline('.'))
Keys('tjr')
assert_equal(WIN, win_getid())
assert_equal([4, 5], getcurpos()[1 : 2])
for i in range(100)
  if !g:VimrcTaskState().running
    break
  endif
  sleep 20m
endfor
assert_equal(['test_中文.py::test_2'], readfile(ROOT .. '/chosen'))
VimrcInspectorFocus
assert_match('✓.*test_2', getline('.'))
assert_match('测试结果', Body())
var id = g:VimrcTaskState().id
Keys('t')
g:vimrc_tests[ROOT].pytest = ['echo', 'different']
Keys('r')
assert_equal(id, g:VimrcTaskState().id)
VimrcInspectorFocus
Keys('tp')
setbufline(g:src, 3, 'def test_stale(): pass')
Keys('r')
assert_equal(id, g:VimrcTaskState().id)
assert_true(getbufvar(g:src, '&modified'))
assert_equal(0, Card())

# A reload keeps one panel and its callbacks. No global handler should
# retarget a detached tab or follow its notification into this tab.
VimrcInspectorFocus
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
Keys('R')
assert_match('test_stale', Body())
Keys('tp')
execute 'tabedit ' .. fnameescape(OTHER)
assert_equal(0, Card())
assert_false(exists('t:vimrc_inspector'))
VimrcInspector
assert_match('second.py', getline(1))
assert_notmatch('test_stale', Body())
Keys('q')
tabclose
assert_equal(PANEL, win_getid())
assert_match('test_stale', Body())

# A copied split is not authorized to dispatch the owning panel's row.
split
var duplicate = win_getid()
Keys("t\<CR>r")
assert_equal(duplicate, win_getid())
Keys('q')
assert_equal(PANEL, win_getid())
Keys("\<Esc>")
assert_equal(WIN, win_getid())
execute 'edit ' .. fnameescape(OTHER)
sleep 160m
assert_match('second.py', getbufline(PBUF, 1)[0])
VimrcInspector
assert_false(bufexists(PBUF))
assert_false(exists('t:vimrc_inspector'))
assert_equal(1, winnr('$'))
g:simpleremote_workspace = {id: 1}
assert_false(g:VimrcInspector())
unlet g:simpleremote_workspace
g:vimrc_workbench_disabled_actions = ['simple_inspector']
assert_false(g:VimrcInspector())
unlet g:vimrc_workbench_disabled_actions
b:vimrc_large_file = 1
assert_false(g:VimrcInspector())
unlet b:vimrc_large_file

set columns=80
execute 'buffer ' .. g:src
VimrcInspector
assert_true(&winfixheight)
Keys('tp')
assert_true(Card() > 0)
execute 'edit ' .. fnameescape(OTHER)
assert_equal(0, Card())
assert_false(exists('t:vimrc_inspector'))
assert_false(&winfixheight)
sleep 160m
assert_equal('second', getline(1))
assert_equal(QF, getqflist({id: 0, changedtick: 0, idx: 0}))
assert_false(exists('g:trap'))

# A split hook may move back to the dirty source before setup or paint.
# In either case the caller must keep its text and its normal buffer type.
setline(1, 'unsaved local changes')
g:redirect_source = win_getid()
autocmd BufEnter * ++once call win_gotoid(g:redirect_source)
assert_false(g:VimrcInspector())
assert_equal(g:redirect_source, win_getid())
assert_equal('unsaved local changes', getline(1))
assert_true(&modified && &modifiable && empty(&buftype))
assert_false(exists('t:vimrc_inspector'))
autocmd FileType vimrcinspector ++once call win_gotoid(g:redirect_source)
VimrcInspector
assert_equal(g:redirect_source, win_getid())
assert_equal('unsaved local changes', getline(1))
assert_true(&modified && &modifiable && empty(&buftype))
assert_true(exists('t:vimrc_inspector'))
VimrcInspector
assert_false(exists('t:vimrc_inspector'))
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
