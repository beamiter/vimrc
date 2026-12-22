vim9script

import '../config/tasks/test_runs.vim' as Tests

set hidden nomore
const DIR = tempname()
const ROOT = DIR .. '/测试 #1 with spaces'
const OTHER = DIR .. '/other'
mkdir(ROOT .. '/.git', 'p')
mkdir(OTHER .. '/.git', 'p')
const REL = 'test_;$(touch INJECTION).py'
const FILE = ROOT .. '/' .. REL
const RUN = ROOT .. '/args'
writefile(['class TestApi:', '    def test_one(self):', '        assert True',
  '', 'def test_two(): pass', 'def helper(): pass'], FILE)
writefile(['first', 'second', 'third'], ROOT .. '/src.py')
writefile(['ignored'], OTHER .. '/outside.py')
system('ln -s ' .. shellescape(OTHER) .. ' ' .. shellescape(ROOT .. '/link'))
assert_equal(0, v:shell_error)
execute 'edit ' .. fnameescape(FILE)
cursor(3, 1)

def Wait(phase: string)
  for attempt in range(500)
    if !g:VimrcTaskState().running
      assert_equal(phase, g:VimrcTaskState().phase)
      return
    endif
    sleep 10m
  endfor
  VimrcTaskStop
  assert_report('test did not finish')
enddef

def Actions(): list<string>
  return sort(filter(g:VimrcWorkbenchCapabilities(), (_, id) => id =~# '^simple_test_'))
enddef

assert_equal(['simple_test_setup'], Actions())
assert_equal(['pytest'], getcompletion('VimrcTestSetup py', 'cmdline'))
VimrcTestSetup pytest
assert_equal(['simple_test_file', 'simple_test_nearest', 'simple_test_project', 'simple_test_setup'], Actions())
assert_false(exists('g:vimrc_tests'))
assert_equal('idle', g:VimrcTaskState().phase)
execute 'edit ' .. fnameescape(OTHER .. '/outside.py')
assert_equal(['simple_test_setup'], Actions())
execute 'edit ' .. fnameescape(FILE)
VimrcTestSetup off
assert_equal(['simple_test_setup'], Actions())
assert_false(g:VimrcTest('nearest'))
assert_false(g:VimrcTest('last'))
for [key, command] in items({s: 'Setup', n: 'Nearest', f: 'File', p: 'Project', l: 'Last', j: 'Next', k: 'Prev', r: 'Results'})
  assert_equal('<Cmd>VimrcTest' .. command .. '<CR>', maparg(g:mapleader .. 'T' .. key, 'n'))
endfor
g:vimrc_tests = {}
for bad in [[], 'pytest', {pytest: 'command'}, {pytest: [32]}, {jest: ['']}, {custom: ['bad']}]
  g:vimrc_tests[ROOT] = bad
  assert_equal([], Actions())
endfor
# The fixture prints two unique locations and tries to reference unrelated
# projects. Job arguments go in a separate file for exact-boundary checks.
const ARGV = ['sh', '-c', 'printf "%s\n" "$@" > args; printf "%s\n" "src.py:2:2: error: broken" "src.py:2:2: error: duplicate" "src.py:3:2: error: second" "link/outside.py:1:1: outside" "../other/outside.py:1:1: outside"; exit 1', 'fixture', 'trusted arg']
g:vimrc_tests[ROOT] = {pytest: copy(ARGV)}
assert_equal(['simple_test_file', 'simple_test_nearest', 'simple_test_project'], Actions())
assert_true(g:VimrcWorkbenchResultsV2())
g:vimrc_native_quickfix = false
assert_false(g:VimrcWorkbenchResultsV2())
unlet g:vimrc_native_quickfix
g:simpleremote_workspace = {kind: 'ssh', root: ROOT}
assert_equal([], Actions())
assert_false(g:VimrcWorkbenchResultsV2())
assert_false(g:VimrcTest('nearest'))
unlet g:simpleremote_workspace
cursor(6, 1)
assert_false(g:VimrcWorkbenchAction('simple_test_nearest'))
assert_false(filereadable(RUN))
cursor(3, 1)
setline(3, '        assert False')
assert_false(g:VimrcTest('nearest'))
assert_false(filereadable(RUN))
edit!
cursor(3, 1)
setqflist([{bufnr: bufnr(), lnum: 1, text: 'my search'}])
const BEFORE = getqflist({id: 0, changedtick: 0})
assert_true(g:VimrcWorkbenchAction('simple_test_nearest'))
Wait('failed')
const ID = g:VimrcTaskState().id
const EXPECT = ['trusted arg', REL .. '::TestApi::test_one']
assert_equal(EXPECT, readfile(RUN))
assert_false(filereadable(ROOT .. '/INJECTION'))
assert_equal({id: ID, phase: 'failed', name: 'test:pytest:nearest'}, g:VimrcTaskSummary())
assert_equal('Test pytest failed', g:VimrcTaskStatusline())
assert_equal(7, len(Actions()))
setline(3, '        dirty')
set autowriteall
assert_false(g:VimrcTest('next'))
assert_true(&modified)
set noautowriteall
setlocal bufhidden=wipe
assert_false(g:VimrcTest('next'))
assert_equal('        dirty', getline(3))
assert_equal('        assert True', readfile(FILE)[2])
setlocal bufhidden=
edit!
assert_true(g:VimrcWorkbenchAction('simple_test_next'))
assert_equal([ROOT .. '/src.py', 2, 2], [expand('%:p'), line('.'), col('.')])
VimrcTestNext
assert_equal(3, line('.'))
VimrcTestPrev
assert_equal(2, line('.'))
assert_equal(BEFORE, getqflist({id: 0, changedtick: 0}))
assert_true(g:VimrcWorkbenchAction('simple_test_results'))
assert_equal('src.py', expand('%:t'))
assert_equal([2, 3], mapnew(getqflist(), (_, row) => row.lnum))
assert_equal(ID, getqflist({context: 0}).context.task_id)
cclose
# No implicit retry via changed argv, another workspace or a dirty source.
execute 'edit ' .. fnameescape(OTHER .. '/outside.py')
assert_equal(['simple_test_setup'], Actions())
assert_false(g:VimrcTest('last'))
assert_equal('', g:VimrcTaskStatusline())
execute 'edit ' .. fnameescape(ROOT .. '/src.py')
add(g:vimrc_tests[ROOT].pytest, 'changed')
assert_false(g:VimrcTest('last'))
assert_false(g:VimrcRerunFailedTask())
assert_equal(ID, g:VimrcTaskState().id)
g:vimrc_tests[ROOT].pytest = copy(ARGV)
setbufline(bufnr(FILE), 3, '        pass')
assert_false(g:VimrcTest('last'))
execute 'edit! ' .. fnameescape(FILE)
edit!
execute 'edit ' .. fnameescape(ROOT .. '/src.py')
delete(RUN)
assert_true(g:VimrcRerunFailedTask())
Wait('failed')
assert_equal(EXPECT, readfile(RUN))
g:vimrc_tasks = {}
g:vimrc_tasks[ROOT] = {check: ['true']}
VimrcTask check
Wait('done')
delete(RUN)
VimrcTestLast
Wait('failed')
assert_equal(EXPECT, readfile(RUN))
VimrcTestProject
Wait('failed')
assert_equal(['trusted arg'], readfile(RUN))
execute 'edit ' .. fnameescape(FILE)
VimrcTestFile
Wait('failed')
assert_equal(['trusted arg', REL], readfile(RUN))
g:vimrc_tests[ROOT].pytest = ['sleep', '20']
VimrcTestProject
assert_true(g:VimrcTaskState().running)
assert_false(g:VimrcTest('file'))
VimrcTaskStop
Wait('cancelled')
assert_false(g:VimrcTestState().next)
g:vimrc_tests[ROOT].pytest = ['true']
VimrcTestProject
Wait('done')
const LIST = getqflist({id: 0, changedtick: 0})
VimrcTestResults
assert_equal('vimrctask', &filetype)
assert_match('done', getline(1))
assert_equal(LIST, getqflist({id: 0, changedtick: 0}))
close
# Vitest uses substring path filters. A sibling added after a run must
# never widen the scope of a repeat from an implementation file.
const JS = ROOT .. '/price.test.js'
writefile(["it('price', () => {})"], JS)
execute 'edit ' .. fnameescape(JS)
g:vimrc_tests[ROOT] = {vitest: ['true']}
VimrcTestFile
Wait('done')
execute 'edit ' .. fnameescape(ROOT .. '/src.py')
writefile([], ROOT .. '/new-price.test.js')
assert_false(g:VimrcTest('last'))

# Some runners return a zero exit status after a test was renamed.
for [runner, message] in items({cargo: 'running 0 tests', go: 'ok    demo   0.011s [no tests to run]',
    jest: 'Tests: 2 skipped, 2 total', vitest: 'Tests  2 skipped (2)'})
  assert_true(Tests.NoMatch({runner: runner, scope: 'nearest'}, [message]))
  assert_false(Tests.NoMatch({runner: runner, scope: 'project'}, [message]))
endfor
assert_false(Tests.NoMatch({runner: 'cargo', scope: 'nearest'}, ['running 0 tests', 'running 1 test']))

# Stack frame columns from JS tools count UTF-16 units. A literal space in
# a bare Vitest path is part of the filename.
writefile(['文🙃x'], ROOT .. '/test price.ts')
for [runner, line] in items({jest: 'at Object.toBe (test price.ts:1:4)', vitest: '❯ test price.ts:1:4'})
  var rows = Tests.Failures({id: 42, phase: 'failed', root: ROOT, lines: [line], test: {runner: runner}})
  assert_equal(1, len(rows))
  assert_equal(8, rows[0].col)
endfor
enew!
delete(DIR, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
