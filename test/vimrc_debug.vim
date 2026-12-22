vim9script

import '../config/debug/plan.vim' as Plan
import '../config/debug/marks.vim' as Marks
import '../config/tasks/test_runs.vim' as Tests

set nomore hidden columns=116 lines=32
const ROOT = tempname() .. '/可信项目 # one'
const SOURCE = ROOT .. '/test_订单.py'
const OTHER = ROOT .. '/场景.py'
mkdir(ROOT .. '/.git', 'p')
writefile(['def test_order():', '    # first comment', '    total = 8', '    assert total == 8'], SOURCE)
writefile(['print(5)'], OTHER)
execute 'edit ' .. fnameescape(SOURCE)
cursor(4, 5)
const WIN = win_getid()
const BUF = bufnr()
const TEXT = getline(1, '$')
setqflist([{bufnr: BUF, lnum: 1, text: 'untouched'}])
const QF = getqflist({id: 0, changedtick: 0, idx: 0})

def Points(): list<number>
  return get(Marks.All(ROOT), SOURCE, [])
enddef

def Action(action: string): bool
  return index(g:VimrcWorkbenchCapabilities(), 'simple_debug_' .. action) >= 0
enddef

def Rejected(kind: string, row: dict<any> = {}): string
  try
    Plan.Build(kind, row)
  catch
    return v:exception
  endtry
  return 'accepted'
enddef

def Bar(): list<string>
  var id = get(filter(popup_list(), (_, win) => getwinvar(win, 'jvide_debug', false)), 0, 0)
  return id > 0 ? getbufline(winbufnr(id), 1, '$') : []
enddef

assert_equal('idle', g:JVideDebugState().phase)
assert_true(Action('file'))
assert_true(Action('breakpoint'))
assert_true(has_key(g:VimrcShortcutTargets(), '<Cmd>JVideDebug breakpoint<CR>'))
var match = filter(g:VimrcWorkbenchActions(), (_, entry) => entry.id ==# 'simple_debug_breakpoint')
assert_equal(['JVideDebug', 'breakpoint'], [match[0].command, match[0].argument])
assert_false(Action('continue'))
assert_false(Action('test'))
assert_false(g:JVideDebug('test'))
assert_false(g:JVideDebug('other'))
assert_equal('<Cmd>JVideDebug breakpoint<CR>', maparg(g:mapleader .. 'db', 'n'))
assert_equal('<Cmd>JVideDebug next<CR>', maparg(g:mapleader .. 'dn', 'n'))
assert_true(g:VimrcWorkbenchAction('simple_debug_breakpoint'))
assert_equal([4], Points())
JVideDebug breakpoint
assert_equal([], Points())
cursor(3, 1)
feedkeys(' db', 'xt')
assert_equal([3], Points())
append(1, '    # inserted')
assert_equal([4], Points(), 'Vim signs track an edit')
assert_false(Action('file'))
assert_match('保存', Rejected('file'))
normal! u
assert_equal(TEXT, getline(1, '$'))
assert_equal([3], Points())
execute 'edit ' .. fnameescape(OTHER)
assert_equal([3], Points())
assert_match('保存', execute("call setbufline(" .. BUF .. ", 1, '# dirty') | JVideDebug file"))
execute 'buffer ' .. BUF
normal! u
assert_false(&modified)
cursor(4, 5)
JVideDebug clear
assert_equal([], Points())
assert_equal('idle', g:JVideDebugState().phase)
g:vimrc_workbench_disabled_actions = ['simple_debug_breakpoint']
assert_false(Action('breakpoint'))
unlet g:vimrc_workbench_disabled_actions

# Build launch arguments without starting an adapter or reading .vscode.
mkdir(ROOT .. '/.vscode')
writefile(['{"program":"wrong.py","args":["unsafe"]}'], ROOT .. '/.vscode/launch.json')
g:jvide_debug_python = '/bin/false'
g:jvide_debug_adapter_python = '/bin/true'
var spec = Plan.Build('file', {})
assert_equal([SOURCE, [], ['/bin/false']], [spec.launch.program, spec.launch.args, spec.launch.python])
assert_equal(['/bin/true', '-I', '-m', 'debugpy.adapter'], spec.adapter)
assert_true(spec.launch.stopOnEntry)
assert_false(spec.launch.subProcess)
assert_equal('internalConsole', spec.launch.console)
assert_false(Tests.Debuggable(['sh', '-c', 'echo test']))
assert_true(Tests.Debuggable(['/tmp/venv/bin/python3.11', '-m', 'pytest', '-q']))
g:vimrc_tests = {}
g:vimrc_tests[ROOT] = {pytest: ['sh', '-c', 'touch should-never-run']}
assert_false(Action('test'))
assert_match('pytest', Rejected('test'))
g:vimrc_tests[ROOT] = {pytest: ['python3', '-m', 'pytest', '-q']}
assert_true(Action('test'))
var index = g:VimrcTestIndex()
var row = {runner: 'pytest', revision: index.revision, label: 'test_order', lnum: 1}
var pytest = Plan.Build('test', row)
assert_equal('pytest', pytest.launch.module)
assert_equal(['-q', 'test_订单.py::test_order'], pytest.launch.args)
assert_equal([3], pytest.points[SOURCE])
assert_equal(3, pytest.temporary)
assert_equal([], Points())
g:vimrc_tests[ROOT].pytest = ['python3', '-m', 'pytest', '-s']
assert_match('变化', Rejected('test', row))
assert_equal(-1, stridx(string(g:JVideDebugSummary()), 'test_order'))
assert_false(filereadable(ROOT .. '/should-never-run'))

g:simpleremote_workspace = {root: ROOT, kind: 'ssh'}
assert_false(Action('file'))
assert_equal({}, g:JVideDebugSummary())
assert_false(g:JVideDebug('file'))
unlet g:simpleremote_workspace
b:vimrc_large_file = 1
assert_false(Action('test'))
unlet b:vimrc_large_file

JVideDebug
assert_match('Debug', join(Bar(), "\n"))
feedkeys("\<Esc>", 'xt')
assert_equal([], popup_list())
JVideDebug breakpoint
assert_equal([4], Points())
JVideDebug
execute 'source ' .. fnameescape(g:jvide_root .. '/.vimrc')
assert_equal([], popup_list())
assert_equal([4], Points(), 'reload preserves breakpoints')
assert_equal(QF, getqflist({id: 0, changedtick: 0, idx: 0}))
assert_equal([WIN, BUF, 4, 5], [win_getid(), bufnr(), line('.'), col('.')])
assert_equal(TEXT, readfile(SOURCE))
JVideDebug clear
enew!
delete(ROOT, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
