vim9script
set nocompatible encoding=utf-8 nohidden nomore noswapfile
const PLUGIN = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(PLUGIN)
runtime plugin/simplemotion.vim
const TEMP = tempname()
mkdir(TEMP, 'p')
const REPO = resolve(TEMP) .. '/repo (中)'
const OTHER = REPO .. ' copy'
const A = REPO .. '/a # file.py'
const B = REPO .. '/src/中.txt'
const NESTED = REPO .. '/nested/hidden.py'
const OUTSIDE = OTHER .. '/other.py'
mkdir(REPO .. '/.git', 'p')
mkdir(REPO .. '/src', 'p')
mkdir(REPO .. '/nested', 'p')
writefile(['gitdir: elsewhere'], REPO .. '/nested/.git')
mkdir(OTHER .. '/.git', 'p')
for file in [A, B, NESTED, OUTSIDE]
  writefile(['first', 'second', 'third', 'last'], file)
endfor

def Open(path: string)
  execute 'hide edit ' .. fnameescape(path)
enddef

def Lines(buf: number): list<number>
  return mapnew(sign_getplaced(buf, {group: 'simplemotion_bookmarks'})[0].signs,
    (_, sign) => sign.lnum)
enddef

def ProjectRows(items: list<dict<any>>): list<any>
  return mapnew(items, (_, item) => [item.bufnr, item.lnum, item.col, item.text])
enddef

assert_equal(2, exists(':SimpleMotionBookmark'))
assert_false(simplemotion#bookmarks#Toggle(), 'unnamed')
assert_false(simplemotion#bookmarks#Move(false))
assert_false(simplemotion#bookmarks#Export(false))
Open(OUTSIDE)
SimpleMotionBookmark
Open(NESTED)
SimpleMotionBookmark
Open(B)
const SECOND = bufnr()
cursor(2, 1)
setline(2, "\t  例子")
SimpleMotionBookmark
append(0, 'unsaved')
assert_equal([3], Lines(SECOND))

Open(A)
const FIRST = bufnr()
const WIN = win_getid()
setreg('"', 'intact')
@/ = 'pattern'
sign_define('TestMarker', {text: 'X'})
sign_place(1, 'diagnostics', 'TestMarker', FIRST, {lnum: 2})
cursor(2, 1)
normal! ma
const MARK = getpos("'a")
const TICK = b:changedtick
SimpleMotionBookmark
SimpleMotionBookmark
assert_equal([], Lines(FIRST))
assert_equal(1, sign_getplaced(FIRST, {group: 'diagnostics'})[0].signs[0].id)
SimpleMotionBookmark
cursor(4, 1)
SimpleMotionBookmark
assert_equal([2, 4], Lines(FIRST))
assert_equal(MARK, getpos("'a"))
assert_equal(TICK, b:changedtick)
assert_false(&modified)

# Publish snapshots without moving the invoking window or clobbering a
# future list from the compiler. Ignore a throwing optional status widget.
setqflist([], ' ', {title: 'previous', items: []})
setqflist([], ' ', {title: 'later', items: []})
silent colder
setloclist(0, [], ' ', {title: 'original', items: []})
const LOCATION = getloclist(0, {id: 0}).id
g:events = 0
autocmd User SimpleResultsChanged g:events += 1
autocmd User SimpleResultsChanged throw 'failed redraw'
const VIEW = winsaveview()
SimpleMotionBookmarks
const EXPECTED = [[FIRST, 2, 1, 'second'], [FIRST, 4, 1, 'last'], [SECOND, 3, 4, "\t  例子"]]
assert_equal(EXPECTED, ProjectRows(getqflist()))
assert_equal(REPO, getqflist({context: 0}).context.root)
assert_equal('later', getqflist({nr: 2, title: 0}).title)
assert_equal(LOCATION, getloclist(0, {id: 0}).id)
const QF = getqflist({id: 0, changedtick: 0, idx: 0})
SimpleMotionBookmarks!
assert_equal(EXPECTED, ProjectRows(getloclist(0)))
assert_equal('original', getloclist(0, {id: LOCATION, title: 0}).title)
assert_equal(2, g:events)
assert_equal(VIEW, winsaveview())
assert_equal(WIN, win_getid())
autocmd! User SimpleResultsChanged

# No file read or write is necessary to follow a hidden, modified buffer.
set autowriteall
setline(1, 'live source')
SimpleMotionBookmarkNext
assert_equal([SECOND, 3, 4], [bufnr(), line('.'), col('.')])
SimpleMotionBookmarkNext
assert_equal([FIRST, 2], [bufnr(), line('.')])
SimpleMotionBookmarkNext
assert_equal([FIRST, 4], [bufnr(), line('.')])
SimpleMotionBookmarkPrev
assert_equal([FIRST, 2], [bufnr(), line('.')])
SimpleMotionBookmarkPrev
assert_equal([SECOND, 3], [bufnr(), line('.')])
assert_equal('first', readfile(A)[0])
assert_equal('first', readfile(B)[0])
assert_equal('live source', getbufline(FIRST, 1)[0])
assert_equal('unsaved', getline(1))
assert_equal(QF, getqflist({id: 0, changedtick: 0, idx: 0}))
assert_equal('intact', getreg('"'))
assert_equal('pattern', @/)
set noautowriteall

# A hidden target has its own last known position. Ctrl-O goes straight
# back to the invoking line instead of visiting that intermediate position.
set hidden
cursor(1, 1)
Open(A)
cursor(3, 1)
clearjumps
SimpleMotionBookmarkPrev
assert_equal([FIRST, 2], [bufnr(), line('.')])
execute "normal! \<C-O>"
assert_equal([FIRST, 3], [bufnr(), line('.')])
cursor(4, 1)
clearjumps
SimpleMotionBookmarkNext
assert_equal([SECOND, 3], [bufnr(), line('.')])
execute "normal! \<C-O>"
assert_equal([FIRST, 4], [bufnr(), line('.')])
SimpleMotionBookmarkNext
set nohidden
setlocal bufhidden=wipe
assert_false(simplemotion#bookmarks#Move(false))
assert_equal(SECOND, bufnr())
setlocal bufhidden=

# A target split takes priority over hiding the current buffer.
execute 'sbuffer ' .. FIRST
const OTHER_WIN = win_getid()
assert_notequal(WIN, OTHER_WIN)
setlocal foldmethod=manual
:2,4fold
win_gotoid(WIN)
SimpleMotionBookmarkNext
assert_equal([OTHER_WIN, FIRST, 2], [win_getid(), bufnr(), line('.')])
assert_equal(-1, foldclosed(2))
SimpleMotionBookmarkPrev
assert_equal([WIN, SECOND], [win_getid(), bufnr()])
# A callback can withdraw a sign without changing changedtick.
win_execute(OTHER_WIN, 'call cursor(1, 1)')
autocmd WinEnter * ++once sign_unplace('simplemotion_bookmarks', {buffer: bufnr()})
assert_false(simplemotion#bookmarks#Move(false))
assert_equal([FIRST, 1], [bufnr(), line('.')])
assert_equal(1, sign_getplaced(FIRST, {group: 'diagnostics'})[0].signs[0].id)
hide close
assert_equal(SECOND, bufnr())

# Filtering before publishing ensures a remote or protected source never
# replaces the list or discloses an unrelated project's text.
for opt in ['vimrc_large_file', 'vimrc_remote']
  setbufvar(SECOND, opt, 1)
  assert_false(simplemotion#bookmarks#Toggle())
  assert_false(simplemotion#bookmarks#Export())
  setbufvar(SECOND, opt, 0)
endfor
g:simpleremote_workspace = {id: 1, root: REPO}
assert_false(simplemotion#bookmarks#Toggle())
assert_false(simplemotion#bookmarks#Export())
unlet g:simpleremote_workspace
setlocal buftype=acwrite
assert_false(simplemotion#bookmarks#Toggle())
setlocal buftype=
setlocal binary
assert_false(simplemotion#bookmarks#Toggle())
setlocal nobinary
assert_equal(QF, getqflist({id: 0, changedtick: 0, idx: 0}))
assert_equal([3], Lines(SECOND))
Open(A)
execute 'bunload! ' .. SECOND
assert_false(bufloaded(SECOND))
assert_false(simplemotion#bookmarks#Export())
assert_false(simplemotion#bookmarks#Move(false))
assert_equal(QF, getqflist({id: 0, changedtick: 0, idx: 0}))
Open(B)
assert_equal([], Lines(SECOND))
Open(NESTED)
SimpleMotionBookmarks
assert_equal(1, len(getqflist()))
assert_equal(bufnr(), getqflist()[0].bufnr)

# A deletion can collapse two bookmarks onto a single surviving line.
cursor(3, 1)
SimpleMotionBookmark
deletebufline(bufnr(), 3)
assert_equal([3, 3], Lines(bufnr()))
SimpleMotionBookmarks
assert_equal(1, len(getqflist()))
cursor(3, 1)
SimpleMotionBookmark
assert_equal([], Lines(bufnr()))

delete(TEMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qa!
