vim9script

set nomore hidden
const ROOT = tempname()
const FILE = ROOT .. '/项目.py'
const ORIGINAL = mapnew(range(1, 21), (_, n) => printf('v%d = 10 + 22', n))
const PATH = $PATH
mkdir(ROOT .. '/.git', 'p')
writefile(ORIGINAL, FILE)
execute 'silent edit ' .. fnameescape(FILE)
setlocal filetype=python
cursor(19, 12)
const BUF = bufnr()
const TICK = b:changedtick
const WIN = win_getid()
const FIX = 'simple_fix_preview'
const OUT = ROOT .. '/response'
writefile(['#!/bin/sh', '/bin/cat >/dev/null', '/bin/cat ' .. shellescape(OUT), 'exit 1'], ROOT .. '/ruff')
setfperm(ROOT .. '/ruff', 'rwx------')
$PATH = ROOT
g:VimrcConfigureFixRequest()
$PATH = PATH

def Issue(row: number, col: number, code: string): dict<any>
  return {filename: FILE, code: code, message: 'Test ' .. code, location: {row: row, column: col},
    fix: {applicability: 'safe', edits: [{location: {row: row, column: col},
      end_location: {row: row, column: col + 2}, content: '33'}]}}
enddef

def Window(name: string): number
  var ids = filter(popup_list(), (_, id) => getwinvar(id, name, false))
  return get(ids, 0, 0)
enddef

def Menu(): number
  for i in range(250)
    if Window('vimrc_document_preview') > 0
      return Window('vimrc_document')
    endif
    sleep 10m
  endfor
  throw 'No quick fix menu'
enddef

def Closed()
  assert_equal([WIN, BUF], [win_getid(), bufnr()])
  assert_equal([], popup_list())
  assert_equal(1, tabpagenr('$'))
  assert_false(g:VimrcDocumentActive())
  assert_equal(ORIGINAL, readfile(FILE))
enddef

var issues = mapnew(range(1, 21), (_, n) => Issue(n, n < 10 ? 6 : 7, 'T101'))
insert(issues, Issue(19, 12, 'T102'), 19)
add(issues, Issue(19, 12, 'T103'))
writefile([json_encode(issues)], OUT)
assert_true(index(g:VimrcWorkbenchCapabilities(), FIX) >= 0)
VimrcAction simple_fix_preview
var id = Menu()
assert_equal(20, line('.', id))
redraw!
var pos = popup_getpos(id)
assert_true(pos.firstline <= 20 && pos.firstline + pos.core_height > 20, string(pos))
var preview = Window('vimrc_document_preview')
var hit = getmatches(preview)[0].pos1
assert_match('▶.*v19', getbufline(winbufnr(preview), hit[0])[0])
assert_match('22$', strpart(getbufline(winbufnr(preview), hit[0])[0], hit[1] - 1))
feedkeys("A\<CR>", 'xt')
assert_match('冲突', execute('messages')->split("\n")[-1])
assert_equal(id, Menu())
assert_equal(TICK, getbufvar(BUF, 'changedtick'))
feedkeys("A\<Home>f", 'xt')
assert_match('已选 21/23', popup_getoptions(id).title)
feedkeys("\<End>", 'xt')
assert_equal(23, line('.', id))
feedkeys("\<CR>", 'xt')
sleep 20m
assert_equal('vimrcdiskdiff', &filetype)
assert_equal('v19 = 33 + 22', getline(19))
assert_equal(TICK, getbufvar(BUF, 'changedtick'))
feedkeys('q', 'xt')
id = Menu()
assert_match('已选 21/23', popup_getoptions(id).title)
assert_equal(23, line('.', id))
feedkeys("AA\<CR>", 'xt')
sleep 20m
assert_equal('v19 = 10 + 33', getline(19))
feedkeys("a\<CR>", 'xt')
Closed()
assert_equal('fix', g:VimrcLastEditKind())
assert_equal('v19 = 10 + 33', getline(19))
VimrcReplaceChanges
assert_match('快速修复结果.*1/1', getline(1))
assert_match('快速修复 1 处', getline(4))
feedkeys('q', 'xt')
VimrcReplaceUndo
assert_equal(ORIGINAL, getline(1, '$'))
assert_false(&modified)

VimrcFixPreview
id = Menu()
setline(1, 'user edit')
feedkeys("\<CR>", 'xt')
Closed()
assert_equal('user edit', getline(1))
VimrcFixPreview
id = Menu()
VimrcDocumentCancel
Closed()
assert_equal('user edit', getline(1))

delete(ROOT, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
