vim9script

set hidden nomore
const TMP = tempname()
const ROOT = TMP .. '/代码 [1]: test'
const ORIGIN = ROOT .. '/app.py'
const LIVE = ROOT .. '/未保存.txt'
const DISK = ROOT .. '/src/a [x]| % #.txt'
const NEW = ROOT .. '/not yet created.txt'
const WORD = 'A.b'
mkdir(ROOT .. '/.git', 'p')
mkdir(ROOT .. '/src')
mkdir(ROOT .. '/src/target')
writefile(['exclude.txt'], ROOT .. '/.gitignore')
writefile([WORD], ROOT .. '/exclude.txt')
writefile([WORD], ROOT .. '/src/target/generated.txt')
writefile([WORD], TMP .. '/external.txt')
writefile(['Axb', 'a.b', 'A.bA.b', "😀e\u0301 A.b"], DISK)
writefile(["\ufeffA.b\r", 'other'], ROOT .. '/.dot', 'b')
writefile(['A.b', repeat('a', 50000), "A.b\nbinary"], ROOT .. '/binary.dat')
writefile(0z412e62FF0A, ROOT .. '/invalid.txt')
writefile(['gone A.b', 'old'], LIVE)
writefile(['A.b'], ORIGIN)
writefile(['--glob', '!**'], TMP .. '/ripgreprc')
$RIPGREP_CONFIG_PATH = TMP .. '/ripgreprc'
execute 'edit ' .. fnameescape(LIVE)
const LIVE_BUF = bufnr()
setline(1, ['gone', '新 A.b A.b'])
execute 'edit ' .. fnameescape(NEW)
setline(1, ['unsaved A.b', '🙂目标🙂'])
execute 'edit ' .. fnameescape(ROOT .. '/src/target/generated.txt')
setline(1, 'A.b too')
execute 'edit ' .. fnameescape(ORIGIN)
setlocal readonly
cursor(1, 2)
redraw
const VIEW = winsaveview()
const SOURCE = bufnr()
const WIN = win_getid()
const CWD = getcwd()
const BEFORE = mapnew(getbufinfo(), (_, info) => info.bufnr)
setqflist([{bufnr: SOURCE, text: 'build', lnum: 1}])
setloclist(0, [{bufnr: SOURCE, text: 'local', lnum: 1}])
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})
var results: list<dict<any>> = []

def Done(response: dict<any>)
  add(results, response)
enddef

def Wait(): dict<any>
  for i in range(500)
    if !empty(results)
      return remove(results, 0)
    endif
    sleep 10m
  endfor
  throw 'timed out waiting for Peek text results'
enddef

def Query(term: string): dict<any>
  g:VimrcPeekTextRequest(term, ROOT, Done)
  return Wait()
enddef

def Positions(result: dict<any>, path: string): list<any>
  return mapnew(filter(copy(result.rows), (_, row) => row.path ==# path),
    (_, row) => [row.lnum, row.character, row.end_character])
enddef

var data = Query(WORD)
assert_equal('', data.message)
assert_false(data.limited)
assert_equal(8, len(data.rows), string(data.rows))
assert_true(data.skipped > 0)
assert_equal([[2, 2, 5], [2, 6, 9]], Positions(data, LIVE))
assert_equal([[1, 8, 11]], Positions(data, NEW))
assert_equal([[1, 0, 3]], Positions(data, ORIGIN))
assert_equal([[1, 0, 3]], Positions(data, ROOT .. '/.dot'))
assert_equal([[3, 0, 3], [3, 3, 6], [4, 5, 8]], Positions(data, DISK))
for row in data.rows
  assert_equal(WORD, row.needle)
  assert_equal(WORD, strpart(row.text, row.text_col - 1, strlen(WORD)))
  assert_equal(row.path, ROOT .. '/' .. row.label)
  var target = g:VimrcPeekTarget(row)
  assert_equal(3, target.length)
endfor
assert_equal([1, 4, 9], mapnew(filter(copy(data.rows), (_, row) => row.path ==# DISK), (_, row) => row.text_col))
assert_equal([[2, 2, 6]], Positions(Query('目标🙂'), NEW))
assert_equal([], Query('absent').rows)
assert_equal(BEFORE, mapnew(getbufinfo(), (_, info) => info.bufnr))
assert_equal(['gone A.b', 'old'], readfile(LIVE))
assert_equal(0, filereadable(NEW))
assert_equal(CWD, getcwd())
assert_equal(WIN, win_getid())
assert_equal(VIEW, winsaveview())

const UNSAFE = '-- $(touch NEVER) | echo % \.*'
writefile([UNSAFE], ROOT .. '/literal.txt')
assert_equal(1, len(Query(UNSAFE).rows))
assert_false(filereadable(ROOT .. '/NEVER'))
for bad in ['', "A\nb", "A\rb", repeat('x', 513)]
  try
    Query(bad)
    assert_report('invalid needle accepted')
  catch
    assert_match('单行', v:exception)
  endtry
endfor

writefile([repeat('GO', 600)], ROOT .. '/many.txt')
data = Query('GO')
assert_true(data.limited)
assert_equal(512, len(data.rows))
assert_equal(1022, data.rows[-1].character)
assert_true(strchars(data.rows[-1].text) <= 120)
assert_match('^…GO.*…$', data.rows[-1].text)
writefile(['from cart import price', '  return sum(price(item))'], ROOT .. '/cart.py')
assert_equal(['from cart import price', 'return sum(price(item))'],
  mapnew(Query('price').rows, (_, row) => row.text))
writefile(['GO'], ROOT .. '/many.txt')
assert_false(Query('GO').limited)

# A missing ripgrep still leaves unsaved text and loaded files searchable.
const PATH = $PATH
mkdir(TMP .. '/bin')
$PATH = TMP .. '/bin'
data = Query(WORD)
assert_match('已加载', data.message)
assert_equal(4, len(data.rows))
assert_equal([], Positions(data, DISK))
assert_equal([[1, 0, 3]], Positions(data, ORIGIN))
setbufline(LIVE_BUF, 1, repeat(['memory'], 1100) + ['A.b'])
assert_equal([[1101, 0, 3]], Positions(Query(WORD), LIVE))
g:VimrcPeekTextRequest(WORD, ROOT, Done)
setbufline(LIVE_BUF, 1, 'edited since request')
assert_match('变化', Wait().message)
setbufline(LIVE_BUF, 2, "A.b\nNUL")
assert_equal([], Positions(Query(WORD), LIVE))

# A superseded search must never deliver rows to its successor.
writefile(['#!/bin/sh',
  'case "$TEXT_TEST" in',
  '  broken) echo "not json" ;;',
  '  overflow) head -c 1100000 /dev/zero | tr "\000" x ;;',
  '  event) cat "$TEXT_RECORDS" ;;',
  '  failed) exit 2 ;;',
  '  *) exec sleep 30 ;;',
  'esac'], TMP .. '/bin/rg')
setfperm(TMP .. '/bin/rg', 'rwx------')
$PATH = TMP .. '/bin:' .. PATH
$TEXT_RECORDS = TMP .. '/events'
$TEXT_TEST = 'event'
var events: list<string> = []
for path in [TMP .. '/external.txt', ROOT .. '/../external.txt', ROOT .. '/src/target/generated.txt', DISK]
  for kind in ['begin', 'match', 'end']
    add(events, json_encode({type: kind, data: {path: {text: path}, lines: {text: 'A.b'}, line_number: 3}}))
  endfor
endfor
writefile(events, $TEXT_RECORDS, 'b')
data = Query(WORD)
assert_equal([[3, 0, 3]], Positions(data, DISK))
assert_equal([], Positions(data, TMP .. '/external.txt'))
assert_equal([], Positions(data, ROOT .. '/../external.txt'))
assert_equal([], Positions(data, ROOT .. '/src/target/generated.txt'))
$TEXT_TEST = 'overflow'
assert_true(Query(WORD).limited)
$TEXT_TEST = 'broken'
assert_match('解析', Query(WORD).message)
$TEXT_TEST = 'failed'
assert_match('失败', Query(WORD).message)
$TEXT_TEST = 'slow'
g:vimrc_peek_timeout = 60
assert_match('超时', Query(WORD).message)
g:vimrc_peek_timeout = 8000
g:VimrcPeekTextRequest('x', ROOT, Done)
sleep 60m
g:VimrcPeekTextCancel()
g:VimrcPeekTextRequest('y', ROOT, Done)
sleep 60m
$PATH = PATH
assert_equal([[1, 0, 3]], Positions(Query(WORD), ORIGIN))
sleep 100m
assert_equal([], results)
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
