vim9script

set nomore hidden
const TMP = tempname()
const FILE = TMP .. '/版本 | let g:injected=1 | [x] # %.txt'
const BASE = ["😀e\u0301文", '', 'tail']
mkdir(TMP .. '/undo', 'p')
&undodir = TMP .. '/undo'
writefile(["\uFEFF" .. BASE[0] .. "\r", "\r", 'tail'], FILE, 'b')
execute 'silent edit ' .. fnameescape(FILE)
setlocal undofile nofixeol
const SRC = bufnr()
const WIN = win_getid()

def Edit(text: string)
  setline(1, text)
  # Finish this change as Vim does while waiting for the next command.
  &l:undolevels = &l:undolevels
enddef

def Reject(Request: func)
  try
    Request()
    assert_report('should have rejected a timeline read')
  catch
    assert_notmatch('^Vim', v:exception, v:throwpoint)
  endtry
enddef

assert_equal([], g:VimrcTimelineUndoRows(SRC, 10).rows)
assert_equal(BASE, g:VimrcTimelineUndoText(SRC, b:changedtick, 0))
Edit('saved')
silent write
const DISK = readblob(FILE)
const UNDO = undofile(FILE)
const PERSISTED = readblob(UNDO)
Edit('older branch')
append(1, 'extra')
&l:undolevels = &l:undolevels
silent undo 1
Edit('alternate')
silent undo 1
Edit('active')
Edit('redo')
silent undo
cursor(3, 2)
normal! ma
normal! mA
setqflist([{bufnr: SRC, lnum: 2, text: 'search'}])
setloclist(0, [{bufnr: SRC, lnum: 3, text: 'diagnostic'}])
const TICK = b:changedtick
const TREE = undotree()
const VIEW = winsaveview()
const ROWS = g:VimrcTimelineUndoRows(SRC, 10)
assert_equal([TICK, 5, 7, false], [ROWS.tick, ROWS.current, ROWS.total, ROWS.limited])
assert_equal([6, 5, 4, 3, 2, 1, 0], mapnew(ROWS.rows, (_, r) => r.seq))
assert_equal([5, 1, 1, 2, 1, 0, -1], mapnew(ROWS.rows, (_, r) => r.prev))
assert_equal([false, false, true, true, true, false, false], mapnew(ROWS.rows, (_, r) => r.branch))
assert_equal([false, true, false, false, false, false, false], mapnew(ROWS.rows, (_, r) => r.current))
assert_equal([0, 0, 0, 0, 0, 1, 0], mapnew(ROWS.rows, (_, r) => r.save))
assert_true(ROWS.rows[0].time > 0)
assert_equal(0, ROWS.rows[-1].time)
assert_equal(TREE, undotree())
assert_equal(VIEW, winsaveview())

# Read from a separate review split while its own edit is still in progress.
botright new
setlocal buftype=nofile bufhidden=wipe nobuflisted noswapfile
setline(1, ['review', 'selected'])
cursor(2, 1)
@/ = 'match'
setreg('"', 'intact')
const OTHER = popup_create(['user popup'], {hidden: true})
const TEMP_ROOT = fnamemodify(tempname(), ':h')
def State(): dict<any>
  return {tree: undotree(SRC), text: getbufline(SRC, 1, '$'), tick: getbufvar(SRC, 'changedtick'),
    modified: getbufvar(SRC, '&modified'), cwd: getcwd(), layout: winlayout(), win: win_getid(),
    view: winsaveview(), origin: getcurpos(WIN), alt: bufnr('#'), jumps: getjumplist(WIN),
    marks: getmarklist(SRC), global_marks: getmarklist(), changes: getchangelist(SRC),
    qf: getqflist({id: 0, changedtick: 0}), loc: getloclist(WIN, {id: 0, changedtick: 0}),
    register: getreg('"'), search: @/, current: [bufnr(), undotree(), getline(1, '$')],
    buffers: mapnew(getbufinfo(), (_, info) => info.bufnr), popups: popup_list(),
    files: readdir(TEMP_ROOT), ignore: &eventignore, status: v:statusmsg}
enddef

const BEFORE = State()
g:timeline_events = []
augroup TimelineUndoWatch
  autocmd!
  autocmd BufNew,BufAdd,BufReadPost,BufWritePre,BufEnter,BufLeave,BufUnload,BufWipeout,OptionSet * add(g:timeline_events, 'buffer')
  autocmd WinNew,WinClosed,WinEnter,WinLeave * add(g:timeline_events, 'window')
augroup END
const SHORT = g:VimrcTimelineUndoRows(SRC, 2)
assert_equal(ROWS.rows[: 1], SHORT.rows)
assert_true(SHORT.limited)
assert_equal(ROWS.total, SHORT.total)
var versions: list<list<string>> = []
for [seq, first] in items([BASE[0], 'saved', 'older branch', 'older branch', 'alternate', 'active', 'redo'])
  var expect = seq == 3 ? [first, 'extra', '', 'tail'] : [first, '', 'tail']
  add(versions, expect)
  assert_equal(expect, g:VimrcTimelineUndoText(SRC, TICK, seq), string(seq))
endfor
# Include the editor as -1. Exercise both directions through every branch,
# the retained start, the current position and the redo tail.
add(versions, versions[ROWS.current])
for left in range(-1, 6)
  for right in range(-1, 6)
    var pair = g:VimrcTimelineUndoPair(SRC, TICK, left, right)
    assert_equal([versions[left], versions[right]], pair, string([left, right]))
    assert_true(pair[0] isnot pair[1])
  endfor
endfor
Reject(() => g:VimrcTimelineUndoPair(SRC, TICK - 1, -1, -1))
Reject(() => g:VimrcTimelineUndoPair(SRC, TICK, 1, -2))
Reject(() => g:VimrcTimelineUndoText(SRC, TICK - 1, 0))
Reject(() => g:VimrcTimelineUndoText(SRC, TICK, -1))
Reject(() => g:VimrcTimelineUndoText(SRC, TICK, 7))
Reject(() => g:VimrcTimelineUndoRows(SRC, 0))
Reject(() => g:VimrcTimelineUndoRows(bufnr(), 10))
augroup TimelineUndoWatch
  autocmd!
augroup END
assert_equal([], g:timeline_events)
assert_equal(BEFORE, State())
assert_equal(DISK, readblob(FILE))
assert_equal(PERSISTED, readblob(UNDO))
assert_false(exists('g:injected'))
popup_close(OTHER)
close!
assert_equal(WIN, win_getid())
assert_equal(TREE, undotree())
silent redo
assert_equal('redo', getline(1))

# :wundo would close an active block. Refuse before touching it.
setline(1, 'in progress')
const ACTIVE = undotree()
assert_false(ACTIVE.synced)
assert_equal([getline(1, '$'), getline(1, '$')], g:VimrcTimelineUndoPair(SRC, b:changedtick, -1, ACTIVE.seq_cur))
Reject(() => g:VimrcTimelineUndoText(SRC, b:changedtick, 0))
assert_equal(ACTIVE, undotree())
&l:undolevels = &l:undolevels
setlocal readonly nomodifiable
assert_equal(BASE, g:VimrcTimelineUndoText(SRC, b:changedtick, 0))
setlocal noreadonly modifiable
g:vimrc_remote_workspace = {kind: 'docker'}
Reject(() => g:VimrcTimelineUndoRows(SRC, 10))
unlet g:vimrc_remote_workspace
b:vimrc_remote = {path: FILE}
Reject(() => g:VimrcTimelineUndoText(SRC, b:changedtick, 0))
unlet b:vimrc_remote
b:vimrc_large_file = 1
Reject(() => g:VimrcTimelineUndoRows(SRC, 10))
unlet b:vimrc_large_file
if has('cryptv')
  &l:key = 'fixture'
  Reject(() => g:VimrcTimelineUndoText(SRC, b:changedtick, 0))
  &l:key = ''
endif
setlocal binary
Reject(() => g:VimrcTimelineUndoRows(SRC, 10))
setlocal nobinary
setlocal fileencoding=latin1
Reject(() => g:VimrcTimelineUndoRows(SRC, 10))
setlocal fileencoding=utf-8
for bad in ["NUL\nbyte", "\xff", "\xed\xa0\x80", repeat('x', 20000)]
  Edit(bad)
  Reject(() => g:VimrcTimelineUndoRows(SRC, 10))
endfor
const BAD = undotree().seq_cur
Edit('ok')
const CLEAN = State()
Reject(() => g:VimrcTimelineUndoText(SRC, b:changedtick, BAD))
assert_equal(CLEAN, State())

# A truncated tree's sequence zero means the oldest retained state.
execute 'silent edit ' .. fnameescape(TMP .. '/new.txt')
Reject(() => g:VimrcTimelineUndoRows(SRC, 10))
setlocal undolevels=2
for i in range(1, 9)
  Edit('revision ' .. i)
endfor
const TRUNCATED = g:VimrcTimelineUndoRows(bufnr(), 10)
assert_equal([9, 8, 7, 0], mapnew(TRUNCATED.rows, (_, row) => row.seq))
assert_equal(0, TRUNCATED.rows[2].prev)
assert_equal(['revision 6'], g:VimrcTimelineUndoText(bufnr(), b:changedtick, 0))
const TRUNCATED_STATE = State()
Reject(() => g:VimrcTimelineUndoText(bufnr(), b:changedtick, 6))
Reject(() => g:VimrcTimelineUndoPair(bufnr(), b:changedtick, 7, 6))
assert_equal(TRUNCATED_STATE, State())
setlocal undolevels=-1
Reject(() => g:VimrcTimelineUndoRows(bufnr(), 10))
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
