vim9script

set hidden nomore
const ROOT = tempname() .. ' 项目'
mkdir(ROOT .. '/.git', 'p')
mkdir(ROOT .. '/src')
const LOG = ROOT .. '/args'
const ARGV = ['sh', '-c', 'printf "%s\n" "$@" > args', 'fixture']

def Source(relative: string, lines: list<string>)
  var path = ROOT .. '/' .. relative
  writefile(lines, path)
  execute 'edit ' .. fnameescape(path)
  cursor(line('$'), 2)
enddef

def Rows(): list<any>
  return mapnew(g:VimrcTestIndex().items, (_, item) => [item.lnum, item.label, item.phase])
enddef

def Discover(name: string, text: string, label: string)
  Source(name, [text])
  assert_equal({}, g:VimrcTestIndex())
  var data = g:VimrcTestIndex(true)
  assert_equal('', data.runner, name)
  assert_equal([{lnum: 1, label: label, phase: 'setup', run_id: 0}], data.items, name)
  assert_equal({}, g:VimrcTestState(), name)
  assert_false(filereadable(LOG))
enddef

def Run(runner: string, lnum: number, label: string, args: list<string>)
  var index = g:VimrcTestIndex()
  assert_equal(runner, index.runner)
  var before = [bufnr(), b:changedtick, getpos('.'), @/, getqflist({id: 0, changedtick: 0})]
  assert_true(g:VimrcRunIndexedTest(runner, lnum, label, index.revision))
  for attempt in range(500)
    if !g:VimrcTaskState().running
      break
    endif
    sleep 10m
  endfor
  assert_equal('done', g:VimrcTaskState().phase)
  assert_equal(args, readfile(LOG))
  delete(LOG)
  assert_equal(before, [bufnr(), b:changedtick, getpos('.'), @/, getqflist({id: 0, changedtick: 0})])
  assert_equal(index.revision, g:VimrcTestIndex().revision)
  assert_true(indexof(Rows(), (_, row) => row ==# [lnum, label, 'done']) >= 0)
enddef

Discover('api_test.py', 'def test_api(): pass', 'test_api')
Discover('src/read_test.go', 'func TestRead(t *testing.T) {}', 'TestRead')
Discover('src/lib.rs', '#[test] fn parse() {}', 'parse')
Discover('api.spec.ts', "it('read', () => {})", 'read')
Discover('ui.test.jsx', "test('render', () => {})", 'render')
mkdir(ROOT .. '/__tests__')
Discover('__tests__/api.js', "test('fetch', () => {})", 'fetch')
Source('implementation.py', ['def test_sample(): pass'])
assert_equal({}, g:VimrcTestIndex(true))
Source('regular.js', ["it('production', () => {})"])
assert_equal({}, g:VimrcTestIndex(true))
Source('test_api.py', ['"""', 'def test_fake(): pass', '"""', 'class TestClass:',
  '    async def test_fetch(self):', '        def test_nested(): pass',
  'def test_plain(): pass', 'def helper(): pass'])
assert_equal({}, g:VimrcTestIndex())
g:vimrc_tests = {}
g:vimrc_tests[ROOT] = {pytest: copy(ARGV), go: ARGV, cargo: ARGV, jest: ARGV}
setqflist([{bufnr: bufnr(), lnum: 1, text: 'unrelated'}])
var snapshot = g:VimrcTestIndex()
const PYTHON = [[5, 'TestClass::test_fetch', ''], [7, 'test_plain', '']]
assert_equal(PYTHON, Rows())
snapshot.items[0].label = 'test_forged'
assert_equal(PYTHON, Rows())
assert_false(g:VimrcRunIndexedTest('pytest', 5, 'test_forged'))
assert_false(g:VimrcRunIndexedTest('pytest', 6, 'TestClass::test_fetch'))
assert_false(g:VimrcRunIndexedTest('go', 7, 'test_plain'))
g:simpleremote_workspace = {kind: 'ssh', root: ROOT}
assert_equal({}, g:VimrcTestIndex())
assert_false(g:VimrcRunIndexedTest('pytest', 7, 'test_plain'))
unlet g:simpleremote_workspace
add(g:vimrc_tests[ROOT].pytest, 'changed')
assert_false(g:VimrcRunIndexedTest('pytest', 7, 'test_plain'))
assert_notequal(snapshot.revision, g:VimrcTestIndex().revision)
assert_false(g:VimrcRunIndexedTest('pytest', 7, 'test_plain', snapshot.revision))
g:vimrc_tests[ROOT].pytest = copy(ARGV)
snapshot = g:VimrcTestIndex()
setline(7, 'def test_new(): pass')
assert_false(g:VimrcRunIndexedTest('pytest', 7, 'test_plain'))
assert_equal([7, 'test_new', ''], Rows()[1])
assert_false(g:VimrcRunIndexedTest('pytest', 7, 'test_new'))
edit!
assert_equal(PYTHON, Rows())
assert_false(g:VimrcRunIndexedTest('pytest', 7, 'test_plain', snapshot.revision))
assert_false(filereadable(LOG))
Run('pytest', 5, 'TestClass::test_fetch', ['test_api.py::TestClass::test_fetch'])
Run('pytest', 7, 'test_plain', ['test_api.py::test_plain'])
assert_equal(['done', 'done'], mapnew(Rows(), (_, row) => row[2]))
setline(8, 'def helper(): return 42')
assert_equal(['stale', 'stale'], mapnew(Rows(), (_, row) => row[2]))
edit!
assert_equal(['stale', 'stale'], mapnew(Rows(), (_, row) => row[2]))
g:vimrc_tests[ROOT].pytest = ['sh', '-c', 'exec sleep 30', 'fixture']
assert_equal(PYTHON, Rows())
assert_true(g:VimrcRunIndexedTest('pytest', 7, 'test_plain'))
assert_equal('running', Rows()[1][2])
assert_false(g:VimrcRunIndexedTest('pytest', 5, 'TestClass::test_fetch'))
VimrcTaskStop
assert_equal('cancelled', Rows()[1][2])

Source('src/api_test.go', ['package api', 'func TestOne(t *testing.T) {',
  '  t.Log("}")', '}', 'func TestTwo(t *testing.T) {}', 'func TestMain(m *testing.M) {}'])
assert_equal([[2, 'TestOne', ''], [5, 'TestTwo', '']], Rows())
Run('go', 2, 'TestOne', ['-run', '^TestOne$', './src'])
Source('src/api.rs', ['mod inner {', '    #[tokio::test]', '    async fn fetch() {}',
  '    #[test] fn parse() {}', '}', '#[test] fn a() {} #[test] fn b() {}'])
assert_equal([[3, 'api::inner::fetch', ''], [4, 'api::inner::parse', '']], Rows())
Run('cargo', 3, 'api::inner::fetch', ['--lib', '--', '--exact', 'api::inner::fetch'])

Source('ui.test.ts', ["describe('api', () => {", "  it('测试 + [1]', () => {})",
  "  test('same', () => {})", "  test('SAME', () => {})", "  it(variable, () => {})", '})'])
assert_equal([[2, 'api 测试 + [1]', '']], Rows())
Run('jest', 2, 'api 测试 + [1]', ['--runTestsByPath', 'ui.test.ts', '-t', '^api 测试 \+ \[1\]$'])
g:vimrc_tests[ROOT] = {vitest: ARGV}
assert_equal([[2, 'api 测试 + [1]', '']], Rows())
Run('vitest', 2, 'api 测试 + [1]', ['--dir', '.', '--exclude', '**/*/*', 'ui.test.ts',
  '-t', '^api (?:> )?测试 \+ \[1\]$'])
writefile([], ROOT .. '/new-ui.test.ts')
assert_false(g:VimrcRunIndexedTest('vitest', 2, 'api 测试 + [1]'))
assert_false(filereadable(LOG))
Source('many.test.ts', mapnew(range(513), (i, _) => printf("test('row %d', () => {})", i)))
assert_equal([], Rows())
Source('oversize.test.ts', ["it('small', () => {})"] + repeat([''], 20000))
assert_equal([], Rows())
enew!
delete(ROOT, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
