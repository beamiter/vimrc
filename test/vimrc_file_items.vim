vim9script

set hidden nomore columns=130 lines=36
const DIR = tempname()
const ROOT = DIR .. '/测试 # workspace'
const FILE = ROOT .. '/test_api.py'
const LOG = ROOT .. '/runs'
mkdir(ROOT .. '/.git', 'p')
mkdir(DIR .. '/autoload')
writefile(['# source', 'def test_alpha():', '    assert 1 == 2  # 失败', '',
  'def test_failed_name():', '    assert True', '', 'def test_other(): pass'], FILE)
writefile(['first', 'second', 'third'], ROOT .. '/lib.py')
execute 'edit ' .. fnameescape(FILE)
execute 'set runtimepath^=' .. fnameescape(DIR)
var symbols = DIR .. '/autoload/simpletreesitter.vim'
writefile(['vim9script', 'export def SymbolSnapshot(buf: number, limit: number = 128): dict<any>',
  '  return {items: deepcopy(g:test_symbols)}', 'enddef'], symbols)
execute 'source ' .. fnameescape(symbols)
g:test_symbols = [{name: 'test_alpha', kind: 'function', lnum: 2, column: 5},
  {name: 'test_other', kind: 'function', lnum: 8, column: 5}]
const ARGV = ['sh', '-c', 'printf "%s\n" "$@" >> runs; sleep 0.12; case "$1" in *test_alpha) echo "test_api.py:3:5: error: 失败"; exit 1;; *) echo "another result";; esac', 'fixture']
const WIN = win_getid()
cursor(1, 4)
setreg('"', 'keep')
setqflist([{bufnr: bufnr(), lnum: 1, text: 'unrelated'}])
setloclist(0, [{bufnr: bufnr(), lnum: 2, text: 'local'}])
const QF = getqflist({id: 0, changedtick: 0, idx: 0})
const LL = getloclist(0, {id: 0, changedtick: 0, idx: 0})
const POS = getcurpos()
const TICK = b:changedtick

def Popup(): number
  var win = get(filter(popup_list(), (_, id) => getwinvar(id, 'vimrc_file_items', false)), 0, 0)
  assert_true(win > 0 && get(popup_getpos(win), 'visible', 0) == 1, 'missing file picker')
  return win
enddef

def Rows(): list<string>
  return filter(getbufline(winbufnr(Popup()), 1, '$'), (_, text) => text =~# '^. . \s*\d\+  ')
enddef

def Body(preview: bool = false): string
  var content = preview
    ? filter(getbufline(winbufnr(Popup()), 1, '$'), (_, text) => stridx(text, '│') >= 0)
    : Rows()
  return join(content, "\n")
enddef

def Check()
  assert_equal(POS, getcurpos(WIN))
  assert_equal(TICK, b:changedtick)
  assert_equal(WIN, win_getid())
  assert_equal(QF, getqflist({id: 0, changedtick: 0, idx: 0}))
  assert_equal(LL, getloclist(0, {id: 0, changedtick: 0, idx: 0}))
  assert_equal('keep', getreg('"'))
enddef

def WaitRun(expected: string)
  for attempt in range(300)
    if !g:VimrcTaskState().running && Body() =~# 'test ' .. expected
      break
    endif
    sleep 10m
  endfor
  assert_equal(expected, g:VimrcTaskState().phase)
  assert_match('test ' .. expected, Body())
  Check()
enddef

# Navigation needs no trust grant. A disabled, cancelled or moved prompt
# cannot set an executable, and confirming a preset only enables its actions.
assert_equal({}, g:VimrcTestIndex())
var discovery = g:VimrcTestIndex(true)
assert_equal('', discovery.runner)
assert_equal(['setup', 'setup', 'setup'], mapnew(discovery.items, (_, row) => row.phase))
assert_false(g:VimrcRunIndexedTest('pytest', 2, 'test_alpha', discovery.revision))
g:vimrc_discover_tests = false
assert_equal({}, g:VimrcTestIndex(true))
unlet g:vimrc_discover_tests
assert_true(g:VimrcWorkbenchAction('simple_test_setup'))
assert_equal(1, len(popup_list()))
cursor(2, 1)
feedkeys("4\<CR>", 'xt')
assert_equal({}, g:VimrcTestIndex())
assert_equal([], popup_list())
setpos('.', POS)
JVideFile test other
assert_match('setup', Body())
feedkeys("\<C-T>\<Esc>", 'xt')
assert_match('test_other', Body())
assert_match('setup', Body())
feedkeys("\<C-T>4\<CR>", 'xt')
assert_equal('pytest', g:VimrcTestIndex().runner)
assert_match('test_other', getbufline(winbufnr(Popup()), line('.', Popup()))[0])
assert_equal('idle', g:VimrcTaskState().phase)
feedkeys("\<Esc>", 'xt')
VimrcTestSetup off
assert_equal({}, g:VimrcTestIndex())
Check()
g:vimrc_tests = {}
g:vimrc_tests[ROOT] = copy({pytest: ARGV})
assert_equal('<Cmd>JVideFile<CR>', maparg(g:mapleader .. 'vf', 'n'))
assert_true(g:VimrcWorkbenchAction('simple_file_items'))
assert_equal(1, len(popup_list()))
assert_equal(5, len(Rows()))
feedkeys("test", 'xt')
assert_equal(3, len(Rows()))
assert_match('assert 1 == 2', Body(true))
feedkeys("\<C-N>", 'xt')
assert_match('▶.*def test_failed_name', Body(true))
feedkeys("\<C-G>", 'xt')
assert_match('▶.*def test_failed_name', Body(true))
feedkeys("\<End>", 'xt')
assert_match('▶.*def test_other', Body(true))
feedkeys("\<Esc>", 'xt')
assert_equal([], popup_list())
assert_false(filereadable(LOG))
Check()

var items = g:VimrcWorkbenchFileItems()
var alpha = items[0]
var other = filter(copy(items), (_, item) => item.kind ==# 'symbol' && item.label ==# 'test_other')[0]
assert_equal('test', alpha.kind)
assert_equal(['actions', 'column', 'detail', 'fingerprint', 'kind', 'label', 'line'], sort(keys(alpha)))
assert_equal(['run'], alpha.actions)
assert_false(has_key(other, 'actions'))
for [query, action] in [['[test other', 'run'], ['[test', 'debug'], ['[', 'setup'],
    ['[', 'run | quit'], ['@test', 'run'], ['[failed', 'run'], ['', 'run']]
  assert_false(g:VimrcWorkbenchFileAction(query, alpha.fingerprint, action))
endfor
assert_false(g:VimrcWorkbenchFileAction('[test', other.fingerprint, 'run'))
g:vimrc_native_file_actions = false
assert_false(has_key(g:VimrcWorkbenchFileItems()[0], 'actions'))
assert_false(g:VimrcWorkbenchFileAction('[test', alpha.fingerprint, 'run'))
unlet g:vimrc_native_file_actions
assert_equal([], popup_list())
assert_false(filereadable(LOG))
Check()
assert_false(g:VimrcWorkbenchFilePeek('@test', alpha.fingerprint))
assert_false(g:VimrcWorkbenchFilePeek('[test not_found', alpha.fingerprint))
assert_false(g:VimrcWorkbenchFilePeek('[test', repeat('a', 64)))
assert_equal([], popup_list())
reverse(g:test_symbols)
assert_true(g:VimrcWorkbenchFilePeek('@test', other.fingerprint))
assert_match('▶.*def test_other', Body(true))
assert_equal(2, len(Rows()))
feedkeys("\<C-R>", 'xt')
assert_false(filereadable(LOG))
feedkeys("\<C-V>", 'xt')
assert_notequal(WIN, win_getid())
assert_equal([8, 5], [line('.'), col('.')])
close
Check()

assert_true(g:VimrcWorkbenchFilePeek('[test', alpha.fingerprint))
feedkeys("\<C-R>", 'xt')
assert_equal('running', g:VimrcTaskState().phase)
assert_match('running', Body())
feedkeys("\<C-R>\<C-G>", 'xt')
WaitRun('failed')
assert_equal(['test_api.py::test_alpha'], readfile(LOG))
assert_match('失败位置', getbufline(winbufnr(Popup()), '$')[0])
assert_match('▶.*assert 1 == 2', Body(true))
assert_match('test_api.py.*error: 失败.*3:5', join(getbufline(winbufnr(Popup()), 1, '$'), "\n"))
feedkeys("\<C-E>", 'xt')
assert_equal([3, 5], [line('.'), col('.')])
assert_equal([], popup_list())
feedkeys("\<C-O>", 'xt')
Check()

# The latest run belongs to a different test now. The failed row must
# still open the first test's own log and its actual failure position.
JVideFile test other
feedkeys("\<C-R>", 'xt')
feedkeys("\<Esc>", 'xt')
JVideFile test other
WaitRun('done')
feedkeys("\<Esc>", 'xt')
assert_equal(['test_api.py::test_alpha', 'test_api.py::test_other'], readfile(LOG))
JVideFile failed
assert_match('test_alpha', Body())
assert_notmatch('test_failed_name', Body())
assert_match('▶.*assert 1 == 2', Body(true))
feedkeys("\<C-L>", 'xt')
assert_equal('vimrctask', &filetype)
assert_match('test_alpha', getline(1))
assert_match('失败', getline(2))
close
Check()
VimrcGo [failed
feedkeys("\<C-E>", 'xt')
assert_equal([3, 5], [line('.'), col('.')])
feedkeys("\<C-O>", 'xt')
Check()

# Direct operations use the original result, never the latest task.
var failed = g:VimrcWorkbenchFileItems()[0]
assert_equal(['run', 'failure', 'log'], failed.actions)
assert_false(g:VimrcWorkbenchFileAction('[test', alpha.fingerprint, 'run'))
assert_true(g:VimrcWorkbenchFileAction('[failed', failed.fingerprint, 'log'))
assert_match('test_alpha', getline(1))
close
Check()
assert_true(g:VimrcWorkbenchFileAction('[failed', failed.fingerprint, 'failure'))
assert_equal([3, 5], [line('.'), col('.')])
feedkeys("\<C-O>", 'xt')
Check()

# Never start from a stale row, changed/disabled runner or modified file.
JVideFile test alpha
g:vimrc_tests[ROOT].pytest = ['sh', '-c', 'touch wrong', 'fixture']
feedkeys("\<C-R>", 'xt')
assert_equal([], popup_list())
assert_false(g:VimrcTaskState().running)
assert_false(filereadable(ROOT .. '/wrong'))
g:vimrc_tests[ROOT].pytest = ARGV
JVideFile test
g:vimrc_workbench_disabled_actions = ['simple_test_nearest']
feedkeys("\<C-R>\<Esc>", 'xt')
unlet g:vimrc_workbench_disabled_actions
assert_equal(2, g:VimrcTaskState().id)
Check()
setline(3, '    assert 1 == 1  # 未保存')
JVideFile test alpha
assert_match('未保存', Body(true))
feedkeys("\<C-R>\<Esc>", 'xt')
assert_equal(2, g:VimrcTaskState().id)
assert_true(&modified)
assert_equal('    assert 1 == 2  # 失败', readfile(FILE)[2])
JVideFile
g:vimrc_workbench_disabled_actions = ['simple_file_items']
feedkeys("\<CR>", 'xt')
assert_equal([], popup_list())
assert_false(g:VimrcWorkbenchFileItemsEnabled())
assert_equal([], g:VimrcWorkbenchFileItems())
unlet g:vimrc_workbench_disabled_actions
set lines=12 columns=47
JVideFile test
assert_equal(1, len(popup_list()))
feedkeys("\<Esc>", 'xt')
set lines=36 columns=130
JVideFile
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
assert_equal([], popup_list())
enew!
delete(DIR, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
