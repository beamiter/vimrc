vim9script

set nomore
const TMP = tempname()
mkdir(TMP, 'p')
const PATH = TMP .. '/比较 | let g:injected=1 | [x] # %{bad}.txt'
const TEXT = mapnew(range(1, 120), (_, n) => 'disk ' .. n)
writefile(TEXT, PATH)
execute 'silent edit ' .. fnameescape(PATH)
setlocal tabstop=3
setline(30, '中文 😀 changed')
setline(80, 'more')
cursor(90, 3)
normal! zt
redraw
setreg('"', 'intact')
@/ = 'match'
setqflist([{bufnr: bufnr(), lnum: 2, text: 'search'}])
setloclist(0, [{bufnr: bufnr(), lnum: 3, text: 'compiler'}])
const SOURCE = bufnr()
const ORIGIN = win_getid()
const BEFORE = winsaveview()
const HISTORY = getjumplist()
const TICK = b:changedtick
const ALT = bufnr('#')
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})
const CWD = getcwd()

def Snapshot(side: string)
  assert_equal('vimrcdiskdiff', &filetype)
  assert_equal('nofile', &buftype)
  assert_equal('wipe', &bufhidden)
  assert_false(&modifiable)
  assert_false(&modified)
  assert_false(&buflisted)
  assert_false(&swapfile)
  assert_true(&readonly)
  assert_true(&diff)
  assert_equal(3, &tabstop)
  assert_match('^' .. side, b:vimrc_diff_label)
  assert_equal(b:vimrc_diff_status, &l:statusline)
  assert_notequal(SOURCE, bufnr())
enddef

def CheckOrigin()
  assert_equal(ORIGIN, win_getid())
  assert_equal(SOURCE, bufnr())
  assert_equal(1, tabpagenr('$'))
  assert_equal(1, winnr('$'))
  assert_equal(ALT, bufnr('#'))
  assert_equal(TICK, b:changedtick)
  assert_equal(CWD, getcwd())
  assert_equal(BEFORE, winsaveview())
  assert_equal(HISTORY, getjumplist())
  assert_equal(QF, getqflist({id: 0, changedtick: 0}))
  assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))
  assert_equal('intact', getreg('"'))
  assert_equal('match', @/)
  assert_false(&diff)
  assert_true(&modified)
  assert_equal('中文 😀 changed', getline(30))
  assert_equal(TEXT, readfile(PATH))
  assert_false(exists('g:injected'))
enddef

assert_equal(2, exists(':VimrcDiff'))
VimrcDiff
assert_equal(2, tabpagenr('$'))
assert_equal(2, winnr('$'))
assert_equal(2, winnr())
Snapshot('编辑区')
const RIGHT = bufnr()
assert_equal(fnamemodify(PATH, ':t'), b:vimrc_diff_name)
assert_equal('中文 😀 changed', getline(30))
assert_equal(30, line('.'))
normal! ]c
assert_equal(80, line('.'))
normal! [c
assert_equal(30, line('.'))
assert_notequal(0, diff_hlID(30, 1))
wincmd h
Snapshot('磁盘')
const LEFT = bufnr()
assert_equal(TEXT, getline(1, '$'))
normal q
assert_false(bufexists(LEFT))
assert_false(bufexists(RIGHT))
CheckOrigin()

# The review panel may be a scratch split with bufhidden=wipe. Returning
# from the separate comparison tab must not discard that split.
botright new
setlocal buftype=nofile bufhidden=wipe nobuflisted noswapfile
setline(1, ['review', 'selected'])
setlocal nomodified nomodifiable
cursor(2, 1)
var panel = win_getid()
var layout = winlayout()
assert_true(g:VimrcDiskDiff(SOURCE))
Snapshot('编辑区')
feedkeys("\<Esc>", 'xt')
assert_equal(panel, win_getid())
assert_equal(layout, winlayout())
assert_equal('selected', getline('.'))
assert_false(g:VimrcDiskDiff())
close

# Closing a review must not close unrelated splits added to its tab later.
assert_true(g:VimrcDiskDiff())
var review = win_getid()
new
setline(1, 'user edit')
var added = win_getid()
win_gotoid(review)
normal q
assert_equal(ORIGIN, win_getid())
assert_true(win_gotoid(added))
assert_equal('user edit', getline(1))
assert_true(&modified)
assert_equal(1, winnr('$'))
tabclose!

# A comparison never joins an existing diff, even when the caller uses one.
vertical new
setlocal buftype=nofile bufhidden=wipe nobuflisted
setline(1, TEXT)
diffthis
wincmd p
diffthis
layout = winlayout()
var previous = tabpagebuflist()
assert_true(g:VimrcDiskDiff())
assert_equal(2, len(tabpagebuflist()))
normal q
assert_equal(layout, winlayout())
assert_equal(previous, tabpagebuflist())
assert_true(&diff)
diffoff!
wincmd p
close

# Preserve end-of-line information separately from the native line diff.
const DOS = TMP .. '/dos.txt'
writefile(["\ufeffα\r", "中文\r", 'last'], DOS, 'b')
execute 'edit ' .. fnameescape(DOS)
setlocal fileformat=unix endofline nobomb
assert_true(g:VimrcDiskDiff())
assert_equal('编辑区  LF', b:vimrc_diff_label)
wincmd h
assert_equal('磁盘  CRLF BOM 无末尾换行', b:vimrc_diff_label)
assert_equal(['α', '中文', 'last'], getline(1, '$'))
normal q
assert_equal(["\ufeffα\r", "中文\r", 'last'], readfile(DOS, 'b'))

const UNWRITTEN = TMP .. '/new.txt'
execute 'edit ' .. fnameescape(UNWRITTEN)
setline(1, 'draft')
assert_true(g:VimrcDiskDiff())
assert_equal('draft', getline(1))
wincmd h
assert_match('尚未创建', b:vimrc_diff_label)
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
normal q
assert_equal('draft', getline(1))
assert_true(&modified)
assert_false(filereadable(UNWRITTEN))

# No new tab for invalid input or files replaced by binary data.
b:vimrc_large_file = 1
assert_false(g:VimrcDiskDiff())
b:vimrc_large_file = 0
setlocal binary
assert_false(g:VimrcDiskDiff())
setlocal nobinary
g:simpleremote_workspace = {kind: 'ssh', target: 'test'}
assert_false(g:VimrcDiskDiff())
unlet g:simpleremote_workspace
b:vimrc_remote_read = {pending: true}
assert_false(g:VimrcDiskDiff())
assert_false(g:VimrcChangesState().diff)
unlet b:vimrc_remote_read
g:simpleremote_status = 'connecting project'
assert_false(g:VimrcDiskDiff())
unlet g:simpleremote_status
writefile(["binary\nNUL"], UNWRITTEN)
assert_false(g:VimrcDiskDiff())
writefile(["bad\xff"], UNWRITTEN)
assert_false(g:VimrcDiskDiff())
writefile([repeat('a', 20000)], UNWRITTEN)
assert_false(g:VimrcDiskDiff())
assert_equal(1, tabpagenr('$'))
assert_equal('draft', getline(1))

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
