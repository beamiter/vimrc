vim9script

set nomore hidden
const ROOT = tempname()
const FILE = ROOT .. '/多项.py'
const OTHER = ROOT .. '/second.py'
mkdir(ROOT .. '/.git', 'p')
mkdir(ROOT .. '/autoload')
writefile(['pass', '中文 = 10 + 22', '# last'], FILE)
writefile(['other'], OTHER)
execute 'edit ' .. fnameescape(OTHER)
const TARGET = bufnr()
execute 'edit ' .. fnameescape(FILE)
const SOURCE = bufnr()
const ORIGIN = win_getid()
setline(3, '# unsaved')
cursor(1, 2)
const TEXT = getline(1, '$')
const TICK = b:changedtick
const PROGRAM = $PATH
const OUT = ROOT .. '/fix.json'
const DIAG = {kind: 'warning', source: 'Ruff', code: 'T102', line: 2,
  column: 15, end_line: 2, end_column: 17, text: 'second operand', fresh: true, diagnostic_id: [2]}
const FIRST = extend(copy(DIAG), {column: 10, end_column: 12, code: 'T101', text: 'first operand', diagnostic_id: [1]})
const EXTERNAL = extend(copy(DIAG), {line: 1, end_line: 1, column: 1, end_column: 6,
  kind: 'error', code: 'E7', source: 'pyright', text: 'external'})
g:samples = {}
g:samples[SOURCE] = [FIRST, DIAG]
g:samples[TARGET] = [EXTERNAL]
g:reads = []
var fixture =<< trim END
  vim9script
  export def DiagnosticSnapshot(buf: number, detailed: bool = false): dict<any>
    add(g:reads, [buf, detailed])
    return {items: deepcopy(get(g:samples, buf, []))}
  enddef
  export def DiagnosticCurrent(item: dict<any>, buf: number): bool
    return item.fresh && index(get(g:samples, buf, []), item) >= 0
  enddef
  export def CodeActionForDiagnostic(item: dict<any>): bool
    g:requested = [bufnr(), item]
    return true
  enddef
END
writefile(fixture, ROOT .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(ROOT .. '/autoload/simplecc.vim')
writefile(['vim9script',
  'export def CopyDiagnostic(buf: number, item: dict<any>, tick: number): bool',
  '  g:copied = [buf, item, tick]', '  return true', 'enddef'], ROOT .. '/autoload/simpleclipboard.vim')
execute 'source ' .. fnameescape(ROOT .. '/autoload/simpleclipboard.vim')
command! SimpleCCAction throw 'unexpected generic action'
writefile(['#!/bin/sh', '/bin/cat >/dev/null', '/bin/cat ' .. shellescape(OUT), 'exit 1'], ROOT .. '/ruff')
setfperm(ROOT .. '/ruff', 'rwx------')
$PATH = ROOT
g:VimrcConfigureFixRequest()
$PATH = PROGRAM

def Panel(): number
  return get(filter(popup_list(), (_, win) => getwinvar(win, 'vimrc_problems', false)), 0, 0)
enddef

def Lines(): list<string>
  return getbufline(winbufnr(Panel()), 1, '$')
enddef

def Fix(column: number, code: string, replacement: string): dict<any>
  var point = {row: 2, column: column}
  return {filename: FILE, code: code, message: 'Test ' .. code, location: point,
    fix: {applicability: 'safe', edits: [{location: point,
      end_location: {row: 2, column: column + 2}, content: replacement}]}}
enddef

def Wait()
  for i in range(400)
    if !g:VimrcDocumentActive() || &filetype ==# 'vimrcdiskdiff'
      return
    endif
    sleep 10m
  endfor
  throw 'diagnostic action timed out'
enddef

setqflist([{bufnr: SOURCE, lnum: 1, text: 'keep'}])
setloclist(0, [{bufnr: SOURCE, lnum: 1, text: 'keep'}])
const QF = getqflist({id: 0}).id
const LL = getloclist(0, {id: 0}).id
VimrcGo =@pyright #e7
assert_equal(1, len(Lines()))
assert_match('pyright E7', Lines()[0])
feedkeys("\<C-Y>", 'xt')
assert_equal([TARGET, EXTERNAL, getbufvar(TARGET, 'changedtick')], get(g:, 'copied', []))
assert_equal([ORIGIN, SOURCE, 1, 2], [win_getid(), bufnr(), line('.'), col('.')])
feedkeys("\<C-U>% @ruff\<End>", 'xt')
assert_equal(2, len(Lines()))
assert_equal(2, line('.', Panel()))
g:reads = []
feedkeys("\<C-Q>", 'xt')
assert_equal([[SOURCE, true]], g:reads, 'only one provider read per exported buffer')
assert_equal([], popup_list())
assert_equal('keep', getqflist({id: QF, items: 0}).items[0].text)
assert_equal(LL, getloclist(0, {id: 0}).id)
var exported = getqflist({items: 0, idx: 0, context: 0})
assert_equal(2, exported.idx)
assert_equal('% @ruff', exported.context.query)
assert_equal([10, 15], mapnew(exported.items, (_, row) => row.col))
assert_equal(17, exported.items[1].end_col)
assert_equal({vimrc_diagnostic: true, tick: TICK, line: TEXT[1], matches: [[14, 16]]},
  exported.items[1].user_data)
assert_equal([ORIGIN, SOURCE], [win_getid(), bufnr()])
VimrcProblems
feedkeys("\<End>\<PageUp>", 'xt')
assert_equal(1, line('.', Panel()))
feedkeys("\<PageDown>", 'xt')
assert_equal(3, line('.', Panel()))
g:samples[TARGET] = []
feedkeys("\<C-L>", 'xt')
assert_equal(LL, getloclist(0, {id: 0}).id, 'no partial export before delayed refresh')
assert_true(Panel() > 0)
feedkeys("\<C-R>\<Home>\<C-L>", 'xt')
assert_equal(2, len(getloclist(0)))
assert_equal('keep', getloclist(0, {id: LL, items: 0}).items[0].text)
VimrcGo =#T102
feedkeys("\<C-A>", 'xt')
assert_equal([SOURCE, DIAG], get(g:, 'requested', []))
assert_equal(15, col('.'))
unlet g:requested
g:vimrc_workbench_disabled_actions = ['simple_code_action']
VimrcGo =#T102
feedkeys("\<C-A>", 'xt')
assert_false(exists('g:requested'))
g:vimrc_workbench_disabled_actions = []

# Two suggestions share an exact position. Only the matching rule is valid.
var fixes = [Fix(6, 'T101', '11'), Fix(11, 'OTHER', '99'), Fix(11, 'T102', '33')]
writefile([json_encode(fixes)], OUT)
# Native result actions must retain the exact diagnostic, including its rule.
cursor(1, 2)
var native = filter(g:VimrcWorkbenchFileItems(), (_, row) => row.kind ==# 'diagnostic' && row.label =~# 'T102')[0]
assert_true(index(get(native, 'actions', []), 'code') >= 0)
assert_true(index(get(native, 'actions', []), 'fix') >= 0)
assert_false(g:VimrcWorkbenchFileAction('[warning T101', native.fingerprint, 'code'))
assert_false(exists('g:requested'))
assert_true(g:VimrcWorkbenchFileAction('[warning T102', native.fingerprint, 'code'))
assert_equal([SOURCE, DIAG], get(g:, 'requested', []))
unlet g:requested
g:samples[SOURCE] = [FIRST]
for action in ['fix', 'code']
  assert_false(g:VimrcWorkbenchFileAction('[warning T102', native.fingerprint, action))
endfor
assert_false(exists('g:requested'))
assert_false(g:VimrcDocumentActive())
g:samples[SOURCE] = [FIRST, DIAG]
assert_false(g:VimrcWorkbenchFileAction('[warning T101', native.fingerprint, 'fix'))
assert_true(g:VimrcWorkbenchFileAction('[warning T102', native.fingerprint, 'fix'))
Wait()
assert_equal('vimrcdiskdiff', &filetype)
assert_equal('中文 = 10 + 33', getline(2))
feedkeys('q', 'xt')
assert_equal(TEXT, getline(1, '$'))
assert_equal([ORIGIN, SOURCE, 1, 2], [win_getid(), bufnr(), line('.'), col('.')])
# Pick a diagnostic away from the cursor. Previewing, requesting an
# action or cancelling a review must leave the source untouched.
cursor(1, 2)
JVideFile warning T102
feedkeys("\<C-A>", 'xt')
assert_equal([SOURCE, DIAG], get(g:, 'requested', []))
assert_equal([ORIGIN, SOURCE, 1, 2], [win_getid(), bufnr(), line('.'), col('.')])
unlet g:requested
JVideFile warning T102
g:samples[SOURCE] = [FIRST]
feedkeys("\<C-A>", 'xt')
assert_false(exists('g:requested'))
assert_equal([], popup_list())
g:samples[SOURCE] = [FIRST, DIAG]
VimrcGo [warning T102
feedkeys("\<C-X>", 'xt')
Wait()
assert_equal('vimrcdiskdiff', &filetype)
assert_equal('中文 = 10 + 33', getline(2))
feedkeys('q', 'xt')
assert_equal([ORIGIN, SOURCE, 1, 2], [win_getid(), bufnr(), line('.'), col('.')])
assert_equal(TEXT, getline(1, '$'))
assert_equal(TICK, b:changedtick)
VimrcGo =#T102
feedkeys("\<C-X>", 'xt')
Wait()
assert_equal('vimrcdiskdiff', &filetype)
assert_equal('中文 = 10 + 33', getline(2))
assert_equal(TEXT, getbufline(SOURCE, 1, '$'))
g:samples[SOURCE] = [FIRST]
feedkeys("a\<CR>", 'xt')
assert_equal(TEXT, getline(1, '$'), 'republished diagnostics invalidate the review')
assert_false(g:VimrcDocumentActive())
g:samples[SOURCE] = [FIRST, DIAG]
for candidates in [fixes[: 1], fixes + [fixes[-1]]]
  writefile([json_encode(candidates)], OUT)
  VimrcGo =#T102
  feedkeys("\<C-X>", 'xt')
  Wait()
  assert_false(g:VimrcDocumentActive(), 'ambiguous or missing suggestion must not pick a neighbour')
  assert_equal(TEXT, getline(1, '$'))
endfor
writefile([json_encode(fixes)], OUT)
VimrcGo =#T102
feedkeys("\<C-X>", 'xt')
Wait()
feedkeys("a\<CR>", 'xt')
assert_equal('中文 = 10 + 33', getline(2))
assert_equal('中文 = 10 + 22', readfile(FILE)[1])
VimrcReplaceUndo
assert_equal(TEXT, getline(1, '$'))
delete(ROOT, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
