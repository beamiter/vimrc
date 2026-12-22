vim9script

import '../config/tasks/test_discovery.vim' as Tests

set nomore hidden
def Source(path: string, lines: list<string>, row: number)
  enew!
  execute 'file ' .. fnameescape(path)
  setline(1, lines)
  cursor(row, 1)
enddef

def Check(runner: string, scope: string, args: list<string>)
  var original = [bufnr(), b:changedtick, getpos('.'), @/]
  var result = Tests.Discover(runner, bufname(), scope)
  assert_equal(args, get(result, 'args', []), string(result))
  assert_false(empty(get(result, 'label', '')))
  assert_equal(original, [bufnr(), b:changedtick, getpos('.'), @/])
enddef

def Reject(runner: string, scope: string = 'nearest', path: string = '')
  var value = Tests.Discover(runner, empty(path) ? bufname() : path, scope)
  assert_true(has_key(value, 'error') && !has_key(value, 'args'), string(value))
enddef

Source('tests/测试 file.py', ['class TestApi:', '    @pytest.mark.asyncio',
  '    async def test_create(self):', '        assert True', '',
  'def test_plain(): pass', 'def helper(): pass'], 4)
Check('pytest', 'nearest', ['tests/测试 file.py::TestApi::test_create'])
Check('pytest', 'file', ['tests/测试 file.py'])
cursor(6, 1)
Check('pytest', 'nearest', ['tests/测试 file.py::test_plain'])
cursor(7, 1)
Reject('pytest')
for path in ['-k.py', '@args.py', '../escape.py', '/tmp/file.py', 'x/../../a.py',
    'a//b.py', 'a/./b.py', 'path::other.py', "x\ny.py"]
  Reject('pytest', 'file', path)
endfor
Reject('pytest', 'project')
Reject('other', 'file')
Reject('go', 'file')
g:simpleremote_status = 'connecting remote'
Reject('pytest', 'file')
unlet g:simpleremote_status

for [index, quote] in items(['"""', "'''"])
  var file = printf('tests/test_doc%d.py', index)
  Source(file, ['def test_other(): pass', '', 'def test_with_doc():', '    ' .. quote,
    'def test_other(): pass', '    ' .. quote, '    assert False',
    '    text = r' .. quote .. 'one line' .. quote .. '  # ' .. quote,
    '    text = ' .. quote, 'class TestFake:', '    def test_other(): pass', quote,
    '    assert text', 'def test_after(): pass'], 7)
  for row in [5, 7, 13]
    cursor(row, 1)
    Check('pytest', 'nearest', [file .. '::test_with_doc'])
  endfor
  cursor(14, 1)
  Check('pytest', 'nearest', [file .. '::test_after'])
endfor

Source('pkg/run_test.go', ['package pkg', 'import "testing"', '// func TestFake() {}',
  'func TestOne(t *testing.T) {', '  if true { t.Log("}") }', '}',
  'func TestTwo(t *testing.T) {}', 'func TestMain(m *testing.M) {}',
  'func Testhelper() {}'], 5)
Check('go', 'nearest', ['-run', '^TestOne$', './pkg'])
Check('go', 'file', ['-run', '^(TestOne|TestTwo)$', './pkg'])
cursor(9, 1)
Reject('go')
Source('root_test.go', ['func TestFoo(t *testing.T) {}'], 1)
Check('go', 'file', ['-run', '^TestFoo$', '.'])

Source('src/net/mod.rs', ['#[cfg(test)]', 'mod tests {', '  mod nested {',
  '    #[tokio::test]', '    async fn fetch() {', '      assert_eq!("}", "}");', '    }',
  '  }', '  #[test] fn parse() {}', '  fn helper() {}', '}'], 6)
Check('cargo', 'nearest', ['--lib', '--', '--exact', 'net::tests::nested::fetch'])
Check('cargo', 'file', ['--lib', '--', '--exact', 'net::tests::nested::fetch', 'net::tests::parse'])
cursor(10, 1)
Reject('cargo')
Source('tests/login.rs', ['#[test] fn valid() {}'], 1)
Check('cargo', 'nearest', ['--test', 'login', '--', '--exact', 'valid'])
Reject('cargo', 'file', 'tests/--help.rs')
Reject('cargo', 'file', 'src/bin/--help.rs')
Source('src/lib.rs', ['// #[test] fn nope() {}', '/*', '#[test] fn blocked() {}', '*/'], 3)
Reject('cargo', 'file')
Reject('cargo')

Source('ui/spec.test.ts', ["describe('api(v1)', () => {",
  '  it.only("price $5 + [x]?", async () => {', '    expect(2).toBe(2)', '  })',
  '  test("other", () => {})', '})'], 3)
var exact = '^api\(v1\) price \$5 \+ \[x\]\?$'
Check('jest', 'nearest', ['--runTestsByPath', bufname(), '-t', exact])
var vitest = ['--dir', 'ui', '--exclude', '**/*/*', bufname()]
Check('vitest', 'nearest', vitest + ['-t', '^api\(v1\) (?:> )?price \$5 \+ \[x\]\?$'])
Check('jest', 'file', ['--runTestsByPath', bufname()])
Check('vitest', 'file', vitest)
cursor(6, 1)
Reject('jest')
Source('math.test.js', ["test(variable, () => {})", "it(`test ${x}`, () => {})"], 1)
Reject('vitest')
cursor(2, 1)
Reject('jest')

# Vitest's substring filter can select a sibling even for a full path.
var dir = tempname()
mkdir(dir .. '/child', 'p')
try
  const file = 'price test.spec.js'
  writefile(["it('price', () => {})"], dir .. '/' .. file)
  writefile([], dir .. '/child/' .. file)
  execute 'edit! ' .. fnameescape(dir .. '/' .. file)
  for scope in ['nearest', 'file']
    assert_true(has_key(Tests.Discover('vitest', file, scope), 'args'))
    writefile([], dir .. '/extra-PRICE TEST.spec.js')
    var denied = Tests.Discover('vitest', file, scope)
    assert_match('Vitest.*同目录', get(denied, 'error', ''))
    assert_false(has_key(denied, 'args'))
    assert_true(has_key(Tests.Discover('jest', file, scope), 'args'))
    delete(dir .. '/extra-PRICE TEST.spec.js')
  endfor
finally
  delete(dir, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
