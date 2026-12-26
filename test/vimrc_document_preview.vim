vim9script

import './fixtures/format-provider.vim' as format

set nomore hidden
const BASE = tempname()
const ROOT = BASE .. '/项目 [one]'
const FILE = ROOT .. '/doc 甲.py'
const ORIGINAL = ['import os', 'import sys', 'print( "😀" )']
const FORMATTED = ['import os', 'import sys', 'print("😀")']
const IMPORTED = ['import sys', 'print( "😀" )']
const FORMAT = {type: 'formatting', edits: [
  {line: 2, character: 0, end_line: 3, end_character: 0, new_text: FORMATTED[2] .. "\n"},
]}
const IMPORTS = {type: 'organizeImports', edits: [
  {line: 0, character: 0, end_line: 1, end_character: 0, new_text: ''},
]}
mkdir(BASE .. '/autoload/simplecc', 'p')
mkdir(ROOT .. '/.git', 'p')
writefile(ORIGINAL, FILE)
execute 'silent edit ' .. fnameescape(FILE)
setlocal filetype=python
cursor(3, 5)
const WIN = win_getid()
const BUF = bufnr()
const TICK = b:changedtick
setqflist([{bufnr: BUF, lnum: 2, text: 'search history'}])
setloclist(0, [{bufnr: BUF, lnum: 1, text: 'prior diagnostics'}])
const QF = getqflist({changedtick: 0, id: 0})
const LOC = getloclist(0, {changedtick: 0, id: 0})
setreg('"', 'intact')
@/ = 'prior search'

def Reply(event: dict<any>, n: number = -1)
  call(remove(g:requests, n).cb, [event])
enddef

def CheckSource()
  assert_equal([WIN, BUF], [win_getid(), bufnr()])
  assert_false(g:VimrcDocumentActive())
  assert_equal([], popup_list())
  assert_equal([1, 1], [tabpagenr('$'), winnr('$')])
  assert_equal(QF, getqflist({changedtick: 0, id: 0}))
  assert_equal(LOC, getloclist(0, {changedtick: 0, id: 0}))
  assert_equal('prior search', @/)
  assert_equal('intact', getreg('"'))
  assert_equal(ORIGINAL, readfile(FILE))
enddef

def CheckDiff(title: string, lines: list<string>)
  sleep 20m
  assert_equal('vimrcdiskdiff', &filetype)
  assert_equal([2, 2], [tabpagenr('$'), winnr('$')])
  assert_true(g:VimrcDocumentActive())
  assert_equal(lines, getline(1, '$'))
  assert_match(title, b:vimrc_diff_label)
  assert_match('a 应用', &l:statusline)
  assert_true(&readonly && !&modifiable && &diff)
  assert_equal('doc 甲.py', b:vimrc_diff_name)
  assert_equal(ORIGINAL, readfile(FILE))
enddef

def Has(id: string): bool
  return index(g:VimrcWorkbenchCapabilities(), id) >= 0
enddef

format.Create(BASE)
assert_false(Has('simple_format_preview'))
assert_false(Has('simple_imports_preview'))
execute 'source ' .. fnameescape(BASE .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(BASE .. '/autoload/simplecc/core.vim')
g:running = true
g:ready = true
assert_true(Has('simple_format_preview'))
assert_true(Has('simple_imports_preview'))
assert_equal(0, g:polls)
g:simpleremote_workspace = {kind: 'ssh'}
assert_false(Has('simple_format_preview'))
unlet g:simpleremote_workspace
setlocal readonly
assert_false(g:VimrcDocumentPreview('imports'))
setlocal noreadonly
assert_false(g:VimrcDocumentPreview('bogus'))
assert_equal([], g:requests)

VimrcAction simple_format_preview
assert_equal('formatting', g:requests[0].kind)
assert_false(Has('simple_rename_preview'))
assert_false(Has('simple_replace'))
assert_false(Has('simple_imports_preview'))
Reply(FORMAT)
CheckDiff('格式化', FORMATTED)
assert_equal(TICK, getbufvar(BUF, 'changedtick'))
feedkeys("\<CR>", 'xt')
assert_equal('vimrcdiskdiff', &filetype)
wincmd h
assert_equal(ORIGINAL, getline(1, '$'))
feedkeys('a', 'xt')
assert_match('Enter.*不写盘', &l:statusline)
wincmd l
assert_match('Enter.*不写盘', &l:statusline)
feedkeys("\<Esc>q", 'xt')
CheckSource()
assert_equal(TICK, b:changedtick)

# A reversed visual range is sent as complete rows. The last column is UTF16.
feedkeys('Vk' .. g:mapleader .. 'l=', 'xt')
var req = g:requests[-1].req
assert_equal([1, 0, 2, 13], [req.line, req.character, req.end_line, req.end_character])
Reply(FORMAT)
CheckDiff('选区格式化', FORMATTED)
feedkeys("a\<CR>", 'xt')
CheckSource()
assert_equal('format', g:VimrcLastEditKind())
assert_equal(FORMATTED, getline(1, '$'))
assert_true(&modified)
feedkeys(g:mapleader .. 'sc', 'xt')
assert_match('格式化结果.*1/1', getline(1))
assert_match('格式化 1 处', getline(4))
feedkeys('q', 'xt')
VimrcReplaceUndo
CheckSource()
assert_equal(ORIGINAL, getline(1, '$'))
assert_false(&modified)

# A real command range (including a single row) must not format the whole file.
:2VimrcFormatPreview
assert_equal([1, 1], [g:requests[-1].req.line, g:requests[-1].req.end_line])
Reply({type: 'formatting', edits: []})
CheckSource()

# One server-supplied whole-document replacement can be reviewed and
# applied as several independent line hunks.
VimrcFormatPreview
const FULL = ['import os  # formatted'] + FORMATTED[1 :]
Reply({type: 'formatting', edits: [{line: 0, character: 0, end_line: 3, end_character: 0,
  new_text: join(FULL, "\n") .. "\n"}]})
CheckDiff('格式化', FULL)
feedkeys(']hxa', 'xt')
assert_equal(FORMATTED, getline(1, '$'))
feedkeys("\<CR>", 'xt')
CheckSource()
assert_equal(FORMATTED, getline(1, '$'))
assert_equal('format', g:VimrcLastEditKind())
VimrcReplaceUndo
assert_equal(ORIGINAL, getline(1, '$'))

VimrcImportsPreview
assert_equal('organizeImports', g:requests[-1].kind)
Reply(IMPORTS)
CheckDiff('整理导入', IMPORTED)
assert_equal('', maparg('x', 'n'))
wincmd h
feedkeys("a\<CR>", 'xt')
CheckSource()
assert_equal('imports', g:VimrcLastEditKind())
assert_equal(IMPORTED, getline(1, '$'))
VimrcReplaceUndo
assert_equal(ORIGINAL, getline(1, '$'))

# Ignore retired callbacks, including when a fresh request is already in flight.
VimrcFormatPreview
feedkeys("\<Esc>", 'xt')
VimrcAction simple_imports_preview
Reply(FORMAT, 0)
assert_true(g:VimrcDocumentActive())
Reply(IMPORTS)
VimrcDocumentCancel
sleep 15m
CheckSource()
g:vimrc_preview_timeout = 10
VimrcFormatPreview
# Wait for the actual timer callback before delivering the late reply.
# A busy renderer can delay timer dispatch beyond one fixed sleep.
const WAIT_START = reltime()
while g:VimrcDocumentActive() && reltimefloat(reltime(WAIT_START)) < 2.0
  sleep 10m
endwhile
assert_false(g:VimrcDocumentActive(), 'format preview timer did not expire')
assert_match('请求超时', execute('messages')->split("\n")[-1])
Reply(FORMAT)
unlet g:vimrc_preview_timeout
CheckSource()

# A plugin may catch its own exception during popup teardown. Preserve the
# original error even if v:exception changes inside the nested autocommand.
def Cleanup()
  try
    throw 'unrelated cleanup exception'
  catch
  endtry
enddef

VimrcFormatPreview
autocmd BufUnload * ++once call Cleanup()
Reply({type: 'error', message: '-32601 Unhandled method'})
assert_match('不支持', execute('messages')->split("\n")[-1])
CheckSource()
VimrcFormatPreview
Reply(FORMAT)
CheckDiff('格式化', FORMATTED)
setlocal noreadonly modifiable
setline(1, 'tampered snapshot')
setlocal nomodified readonly nomodifiable
feedkeys("a\<CR>q", 'xt')
CheckSource()
assert_equal(ORIGINAL, getline(1, '$'))
VimrcFormatPreview
Reply(FORMAT)
CheckDiff('格式化', FORMATTED)
setbufline(BUF, 1, '# unsaved')
feedkeys("a\<CR>", 'xt')
CheckSource()
assert_equal('# unsaved', getline(1))
assert_true(&modified)
VimrcFormatPreview
Reply(FORMAT)
CheckDiff('格式化', ['# unsaved'] + FORMATTED[1 :])
writefile(['# external'] + ORIGINAL[1 :], FILE)
feedkeys("a\<CR>", 'xt')
assert_equal('# external', readfile(FILE)[0])
assert_equal(['# unsaved'] + ORIGINAL[1 :], getline(1, '$'))
writefile(ORIGINAL, FILE)
CheckSource()

# Reload while waiting, then again with the two snapshots open.
VimrcFormatPreview
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
Reply(FORMAT)
CheckSource()
VimrcFormatPreview
Reply(FORMAT)
CheckDiff('格式化', ['# unsaved'] + FORMATTED[1 :])
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
CheckSource()
assert_equal('# unsaved', getline(1))
assert_equal([], g:requests)
delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
