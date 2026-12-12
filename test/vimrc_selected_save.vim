vim9script

set nomore hidden
const BASE = tempname()
const ROOT = BASE .. '/项目 with spaces'
mkdir(ROOT .. '/.git', 'p')
mkdir(BASE .. '/autoload/simplecc', 'p')
const FIRST = ROOT .. '/a [1] 中文:#.txt'
const SECOND = ROOT .. '/b.txt'
const THIRD = ROOT .. '/c.txt'
const SOURCE = ROOT .. '/origin.txt'
const OUTSIDE = ROOT .. '-other/file.txt'
mkdir(fnamemodify(OUTSIDE, ':h'), 'p')

def Open(path: string): number
  writefile(['old'], path)
  execute 'edit ' .. fnameescape(path)
  setline(1, 'new')
  return bufnr()
enddef

def Pick(buf: number): dict<any>
  return g:VimrcSaveCandidate(ROOT, buf)
enddef

def Reject(buf: number)
  try
    Pick(buf)
    assert_report('Unexpected save candidate ' .. bufname(buf))
  catch
    assert_false(empty(v:exception))
  endtry
enddef

def CheckFailed(rows: list<dict<any>>, saved: list<number> = [])
  var result = g:VimrcSaveSelected(ROOT, rows)
  assert_equal('error', result.status)
  assert_equal(saved, result.saved)
  assert_false(empty(result.message))
enddef

const OTHER = Open(OUTSIDE)
const A = Open(FIRST)
const B = Open(SECOND)
const C = Open(THIRD)
const ORIGIN = Open(SOURCE)
setline(1, ['keep unsaved', 'two', 'three'])
split
vsplit
cursor(2, 2)
setqflist([{bufnr: A, lnum: 1, text: 'search'}])
setloclist(0, [{bufnr: B, lnum: 1, text: 'local'}])
redraw
const WIN = win_getid()
const LAYOUT = winlayout()
const HISTORY = getjumplist()
const ALT = bufnr('#')
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})

# Candidate capture works from the review split, not just the target buffer.
botright new
setlocal buftype=nofile bufhidden=wipe
var first = Pick(A)
assert_equal(FIRST, first.path)
assert_equal(A, first.buf)
assert_equal(getbufvar(A, 'changedtick'), first.tick)
CheckFailed([first])
close
win_gotoid(WIN)
const VIEW = winsaveview()

# Preflight every target before the first write, including later changedticks,
# format changes and external writes with the same size as the original.
CheckFailed([])
CheckFailed([first, first])
var second = Pick(B)
setbufline(B, 1, 'later edits')
CheckFailed([first, second])
second = Pick(B)
setbufvar(B, '&fileformat', 'dos')
CheckFailed([first, second])
setbufvar(B, '&fileformat', 'unix')
second = Pick(B)
writefile(['ext'], SECOND)
CheckFailed([first, second])
assert_equal(['ext'], readfile(SECOND))
assert_equal(['old'], readfile(FIRST))
assert_true(getbufvar(A, '&modified'))
Reject(OTHER)
setbufvar(B, '&readonly', 1)
Reject(B)
setbufvar(B, '&readonly', 0)
setbufvar(B, 'vimrc_large_file', 1)
Reject(B)
setbufvar(B, 'vimrc_large_file', 0)
setbufvar(B, '&modifiable', 0)
Reject(B)
setbufvar(B, '&modifiable', 1)
setbufvar(B, '&bufhidden', 'delete')
Reject(B)
setbufvar(B, '&bufhidden', '')
setbufvar(B, '&fileencoding', 'latin1')
Reject(B)
setbufvar(B, '&fileencoding', 'utf-8')
g:simpleremote_workspace = {kind: 'ssh', target: 'other', root: ROOT}
CheckFailed([first])
Reject(A)
unlet g:simpleremote_workspace
assert_equal('pending', g:VimrcSaveSelected(ROOT, [first], 0).status)
assert_equal(['old'], readfile(FIRST))

# Switching to a selected buffer must not implicitly save the dirty source.
set autowriteall
assert_equal({status: 'success', message: '', saved: [A]}, g:VimrcSaveSelected(ROOT, [first]))
set noautowriteall
assert_equal(['new'], readfile(FIRST))
assert_equal(['ext'], readfile(SECOND))
assert_equal(['old'], readfile(THIRD))
assert_equal(['old'], readfile(OUTSIDE))
assert_equal(['old'], readfile(SOURCE))
assert_true(&modified)
assert_equal(ORIGIN, bufnr())
assert_equal(WIN, win_getid())
assert_equal(LAYOUT, winlayout())
assert_equal(VIEW, winsaveview())
assert_equal(HISTORY, getjumplist())
assert_equal(ALT, bufnr('#'))
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))
Reject(A)

# A write hook in one file can invalidate a previously validated target.
# Report the confirmed prefix, do not overwrite the next file or save others.
augroup SelectedFixture
  autocmd!
augroup END
setbufline(A, 1, 'save first')
execute 'autocmd SelectedFixture BufWritePost <buffer=' .. A .. '> call setbufline(' .. B .. ", 1, 'hook')"
CheckFailed([Pick(A), Pick(B), Pick(C)], [A])
assert_equal(['save first'], readfile(FIRST))
assert_equal(['ext'], readfile(SECOND))
assert_equal(['old'], readfile(THIRD))
assert_equal(['hook'], getbufline(B, 1))
assert_equal(ORIGIN, bufnr())
autocmd! SelectedFixture
execute 'autocmd SelectedFixture BufEnter <buffer=' .. C .. "> call setline(1, 'changed on entering')"
CheckFailed([Pick(C)])
assert_equal(['old'], readfile(THIRD))
autocmd! SelectedFixture
execute 'autocmd SelectedFixture BufWritePre <buffer=' .. C .. "> call writefile(['racing'], expand('%:p'))"
CheckFailed([Pick(C)])
assert_equal(['racing'], readfile(THIRD))
autocmd! SelectedFixture
execute 'autocmd SelectedFixture BufWriteCmd <buffer=' .. C .. '> setlocal nomodified'
CheckFailed([Pick(C)])
assert_true(getbufvar(C, '&modified'), 'a bogus write acknowledgement must not lose local edits')
autocmd! SelectedFixture
assert_true(empty(autocmd_get({group: 'vimrc_selected_save'})))

# Verify actual disk bytes for BOM/CRLF and a file lacking the final newline.
for buf in [B, C]
  execute 'hide buffer ' .. buf
  edit!
endfor
execute 'hide buffer ' .. ORIGIN
setbufvar(B, '&fileformat', 'dos')
setbufvar(B, '&bomb', true)
setbufline(B, 1, '你好😀')
setbufvar(C, '&fixendofline', false)
setbufvar(C, '&endofline', false)
setbufline(C, 1, 'no end of line')
assert_equal('success', g:VimrcSaveSelected(ROOT, [Pick(B), Pick(C)]).status)
assert_equal(["\ufeff你好😀\r", ''], readfile(SECOND, 'b'))
assert_equal(['no end of line'], readfile(THIRD, 'b'))

# Save policy is mandatory; the engine waits for its result rather than
# issuing a second write after failure or timeout.
writefile([
  'vim9script',
  'def Delayed(win: number)',
  '  g:late_called = true',
  '  if win_getid() == win',
  "    setline(1, 'late overwrite')",
  '    write',
  '  endif',
  'enddef',
  'export def Start(policy: dict<any>): number',
  '  add(g:policy_calls, bufnr())',
  '  if policy.token == 1',
  "    setline(1, 'formatted')",
  '    write',
  '  elseif policy.token == 3',
  '    var win = win_getid()',
  '    timer_start(160, (_) => Delayed(win))',
  '  endif',
  '  return policy.token',
  'enddef',
  'export def Status(buf: number, token: number): dict<any>',
  "  return {status: ['', 'success', 'error', 'pending'][token], message: 'policy result'}",
  'enddef',
], BASE .. '/autoload/simplecc/save.vim')
execute 'set runtimepath^=' .. fnameescape(BASE)
g:policy_calls = []
g:late_called = false
var other_popup = popup_create('preserve', {})
setbufline(A, 1, 'format me')
setbufvar(A, 'vimrc_save_pipeline', {token: 2})
CheckFailed([Pick(A)])
execute 'hide buffer ' .. A
setbufvar(A, 'vimrc_save_pipeline', {token: 3, format: true, imports: true, timeout_ms: 30000})
var pending = g:VimrcSaveSelected(ROOT, [Pick(A)], 80)
assert_equal('pending', pending.status)
assert_match('尚未确认', pending.message)
assert_equal([], pending.saved)
assert_true(empty(autocmd_get({group: 'vimrc_selected_save'})))
sleep 180m
assert_true(g:late_called)
assert_equal('format me', getline(1))
assert_equal([other_popup], popup_list())
execute 'hide buffer ' .. ORIGIN
assert_true(getbufvar(A, '&modified'))
assert_equal(['save first'], readfile(FIRST))
setbufvar(A, 'vimrc_save_pipeline', {token: 1, timeout_ms: 30000})
assert_equal('success', g:VimrcSaveSelected(ROOT, [Pick(A)], 500).status)
assert_equal([A, A, A], g:policy_calls)
assert_equal(['formatted'], readfile(FIRST))
assert_equal([other_popup], popup_list())
popup_close(other_popup)
assert_equal(ORIGIN, bufnr())
assert_equal(['old'], readfile(SOURCE))

# Missing files are eligible only until something else creates them. Replacing
# a reviewed file with a symlink can never redirect this write to a sibling.
const NEW = ROOT .. '/new.txt'
execute 'edit ' .. fnameescape(NEW)
setline(1, 'draft')
var draft = Pick(bufnr())
assert_equal(-1, draft.disk.size)
writefile(['someone else'], NEW)
CheckFailed([draft])
assert_equal(['someone else'], readfile(NEW))
execute 'edit ' .. fnameescape(ROOT .. '/fresh.txt')
setline(1, 'fresh')
assert_equal('success', g:VimrcSaveSelected(ROOT, [Pick(bufnr())]).status)
assert_equal(['fresh'], readfile(ROOT .. '/fresh.txt'))
setbufline(B, 1, 'not redirected')
second = Pick(B)
delete(SECOND)
system('ln -s ' .. shellescape(OUTSIDE) .. ' ' .. shellescape(SECOND))
assert_equal(0, v:shell_error)
CheckFailed([second])
Reject(B)
assert_equal(['old'], readfile(OUTSIDE))
delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
