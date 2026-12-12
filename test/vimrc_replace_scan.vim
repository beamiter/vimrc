vim9script

set nomore
const TMP = tempname()
const PROJECT = TMP .. '/项目 [x]: spaces'
const DIRTY = PROJECT .. '/modified.txt'
const CLEAN = PROJECT .. '/unchanged.txt'
const DISC = PROJECT .. '/中文 [1].txt'
const EXTRA = PROJECT .. '/only in memory.txt'
const NEEDLE = 'A.b'
const REPLACEMENT = '中文 & ~ \= \1 $(echo untrusted) | %'
mkdir(PROJECT .. '/.git', 'p')
writefile(['ignored.txt'], PROJECT .. '/.gitignore')
writefile(['A.b disk only', 'on disk'], DIRTY)
writefile(['abc'], EXTRA)
writefile(['😀 A.b'], CLEAN)
writefile(['Axb', 'A.bA.b', 'a.b low', 'café A.b'], DISC)
writefile(['A.b'], PROJECT .. '/ignored.txt')
writefile(['A.b'], PROJECT .. '/.hidden')
writefile(['A.b'], TMP .. '/outside.txt')
writefile(["\ufeffA.b\r", 'second'], PROJECT .. '/bom.txt', 'b')
writefile(["A.b\r", "A.b\r"], PROJECT .. '/dos.txt')
writefile(['A.b', repeat('x', 50000), "A.b\nbinary"], PROJECT .. '/bin.dat')
writefile(0z412e62FF0A, PROJECT .. '/bad.txt')
for dir in ['.git', '.hg', '.svn', 'node_modules', 'target', 'sub/target']
  mkdir(PROJECT .. '/' .. dir, 'p')
  writefile(['A.b'], PROJECT .. '/' .. dir .. '/excluded.txt')
endfor
writefile(['--glob', '!**'], TMP .. '/ripgreprc')
$RIPGREP_CONFIG_PATH = TMP .. '/ripgreprc'
execute 'edit ' .. fnameescape(DIRTY)
const LOADED = bufnr()
setline(1, ['gone', '新 A.b A.b'])
const TICK = b:changedtick
execute 'edit ' .. fnameescape(EXTRA)
setline(1, 'A.b memory only')
execute 'edit ' .. fnameescape(PROJECT .. '/sub/target/excluded.txt')
setline(1, 'exclude A.b')
execute 'edit ' .. fnameescape(CLEAN)
const SOURCE = bufnr()
const CWD = getcwd()
const WIN = win_getid()
cursor(1, 6)
redraw
const VIEW = winsaveview()
setqflist([{bufnr: SOURCE, text: 'search history', lnum: 1}])
setloclist(0, [{bufnr: SOURCE, text: 'local', lnum: 1}])
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})
const BEFORE = mapnew(getbufinfo({bufloaded: 1}), (_, info) => info.bufnr)
var results: list<dict<any>> = []

def Done(result: dict<any>)
  add(results, result)
enddef

def Wait(): dict<any>
  for n in range(500)
    if !empty(results)
      return remove(results, 0)
    endif
    sleep 10m
  endfor
  throw 'timed out waiting for replace scan'
enddef

def Scan(needle: string, replacement: string = REPLACEMENT): dict<any>
  g:VimrcScanReplacements(PROJECT, needle, replacement, Done)
  return Wait()
enddef

def Rows(response: dict<any>, path: string): list<dict<any>>
  return filter(copy(response.rows), (_, row) => row.path ==# path)
enddef

var result = Scan(NEEDLE)
assert_equal('done', result.phase, result.reason)
assert_equal(9, len(result.rows), string(result.rows))
assert_true(result.skipped > 0)
assert_equal(1, len(Rows(result, DIRTY)))
assert_equal({
  buf: LOADED, path: DIRTY, tick: TICK, lnum: 2, col: 5, count: 2,
  before: '新 A.b A.b', after: '新 ' .. REPLACEMENT .. ' ' .. REPLACEMENT,
  mtime: getftime(DIRTY), size: getfsize(DIRTY),
}, Rows(result, DIRTY)[0])
assert_equal('A.b memory only', Rows(result, EXTRA)[0].before)
assert_equal(SOURCE, Rows(result, CLEAN)[0].buf)
assert_equal(6, Rows(result, CLEAN)[0].col)
assert_equal([2, 4], mapnew(Rows(result, DISC), (_, row) => row.lnum))
assert_equal(0, Rows(result, DISC)[0].buf)
assert_equal(-1, Rows(result, DISC)[0].tick)
assert_equal(REPLACEMENT .. REPLACEMENT, Rows(result, DISC)[0].after)
assert_equal(strlen('café ') + 1, Rows(result, DISC)[1].col)
assert_equal(REPLACEMENT, Rows(result, PROJECT .. '/bom.txt')[0].after)
assert_equal([REPLACEMENT, REPLACEMENT], mapnew(Rows(result, PROJECT .. '/dos.txt'), (_, row) => row.after))
assert_equal([], Rows(result, PROJECT .. '/bin.dat'))
assert_equal([], Rows(result, PROJECT .. '/bad.txt'))
assert_equal(BEFORE, mapnew(getbufinfo({bufloaded: 1}), (_, info) => info.bufnr))
assert_equal(['A.b disk only', 'on disk'], readfile(DIRTY))
assert_equal(['gone', '新 A.b A.b'], getbufline(LOADED, 1, '$'))
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))
assert_equal(WIN, win_getid())
assert_equal(VIEW, winsaveview())
assert_equal(CWD, getcwd())
assert_equal('', Rows(Scan(NEEDLE, ''), DISC)[0].after)
assert_equal('done', Scan('absent').phase)
assert_equal([], Scan('absent').rows)
for bad in ['', "multi\nline", "a\rb", REPLACEMENT]
  assert_equal('failed', Scan(bad).phase)
endfor
assert_equal('failed', Scan(NEEDLE, "multi\nline").phase)

# An explicit Vim buffer edit shadows disk results. Process long buffers in
# several slices, including an unsaved row beyond the very first slice.
const SLICED = PROJECT .. '/many unsaved.txt'
writefile(['sliced disk'], SLICED)
execute 'edit ' .. fnameescape(SLICED)
setline(1, repeat([repeat('a', 128)], 2100) + ['sliced memory'])
result = Scan('sliced')
assert_equal('done', result.phase)
assert_equal(1, len(result.rows))
assert_equal(2101, result.rows[0].lnum)
assert_equal('sliced memory', result.rows[0].before)
setlocal readonly
assert_equal([], Scan('sliced').rows)
setlocal noreadonly
setline(2, 'sliced first')
setline(1900, "binary\nnul")
assert_equal([], Scan('sliced').rows, 'a later binary row must invalidate earlier matches')
execute 'bwipeout! ' .. bufnr()
delete(SLICED)
execute 'buffer ' .. SOURCE

# Expansion is bounded before constructing the new line.
writefile([repeat('a', 1000)], PROJECT .. '/expand.txt')
result = Scan('a', repeat('foo', 4000))
assert_true(result.skipped > 0)
assert_equal([], Rows(result, PROJECT .. '/expand.txt'))
writefile(repeat(['many-lines'], 1050), PROJECT .. '/many.txt')
result = Scan('many-lines')
assert_equal('limited', result.phase)
assert_equal(1000, len(result.rows))
assert_equal(1000, result.rows[-1].lnum)
delete(PROJECT .. '/many.txt')
for i in range(101)
  writefile(['many-files'], PROJECT .. '/file' .. i)
endfor
result = Scan('many-files')
assert_equal('limited', result.phase)
assert_equal(100, len(result.rows))

# Control process lifetime and error delivery independently of rg's speed.
const PATH = $PATH
mkdir(TMP .. '/bin')
writefile(['#!/bin/sh',
      'case "$SCAN_FIXTURE" in',
      '  malformed) echo "not json" ;;',
      '  failed) echo failed >&2; exit 2 ;;',
      '  *) exec sleep 30 ;;',
      'esac'], TMP .. '/bin/rg')
setfperm(TMP .. '/bin/rg', 'rwx------')
$PATH = TMP .. '/bin:' .. PATH
$SCAN_FIXTURE = 'malformed'
assert_equal('failed', Scan(NEEDLE).phase)
$SCAN_FIXTURE = 'failed'
assert_match('failed', Scan(NEEDLE).reason)
$SCAN_FIXTURE = 'slow'
g:vimrc_replace_timeout = 60
assert_match('超时', Scan(NEEDLE).reason)
g:vimrc_replace_timeout = 10000
g:VimrcScanReplacements(PROJECT, NEEDLE, '', Done)
sleep 60m
g:VimrcStopReplaceScan()
assert_equal('cancelled', Wait().phase)
g:VimrcScanReplacements(PROJECT, NEEDLE, '', Done)
sleep 60m
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
assert_equal('cancelled', Wait().phase)
assert_equal(1, len(autocmd_get({group: 'vimrc_replace_scan', event: 'VimLeavePre'})))
$PATH = PATH
g:VimrcScanReplacements(PROJECT, NEEDLE, '', Done)
g:VimrcScanReplacements(PROJECT, 'absent', '', Done)
assert_equal('cancelled', Wait().phase)
assert_equal('done', Wait().phase)
sleep 100m
assert_equal([], results, 'a stale callback was delivered twice')
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
