vim9script

set nomore hidden
unlet! $GIT_DIR $GIT_WORK_TREE $GIT_INDEX_FILE $GIT_COMMON_DIR $GIT_OBJECT_DIRECTORY $GIT_ALTERNATE_OBJECT_DIRECTORIES
$GIT_CONFIG_NOSYSTEM = '1'
$GIT_CONFIG_GLOBAL = '/dev/null'
const BASE = tempname()
const ROOT = BASE .. '/项目 [a] % #'
const OLD = '原名 %.txt'
const REL = 'sub/新 文件.txt'
const PATH = ROOT .. '/' .. REL
const HEAD = ['old', 'anchor', 'old 中', 'footer', 'old end']
const INDEX = ['index', 'anchor', 'index 中', 'footer', 'index end']
const DISK = ['disk', 'anchor', 'disk 中', 'footer', 'disk end']
const MINE = ['mine', 'anchor', 'mine 😀', 'footer', 'mine end']
mkdir(ROOT .. '/sub', 'p')

def Git(args: string)
  var out = system('git -c user.name=Tester -c user.email=test@example.invalid '
    .. '-c core.hooksPath=/dev/null -c commit.gpgSign=false -C ' .. shellescape(ROOT) .. ' ' .. args)
  assert_equal(0, v:shell_error, out)
enddef

Git('init -q')
writefile(HEAD, ROOT .. '/' .. OLD)
Git('add .')
Git('commit -qm base')
Git('mv ' .. shellescape(OLD) .. ' ' .. shellescape(REL))
# Pure staged rename first. A small file with a different staged version
# would no longer be recognised as a rename by Git.
writefile(['# nested project'], ROOT .. '/sub/Cargo.toml')
writefile(DISK, PATH)
execute 'silent edit ' .. fnameescape(PATH)
const BUF = bufnr()
const WIN = win_getid()
const DIR = getcwd()
setqflist([{bufnr: BUF, lnum: 2, text: 'search history'}])
setloclist(0, [{bufnr: BUF, lnum: 1, text: 'compiler'}])
const QF = getqflist({changedtick: 0, id: 0})
const LOC = getloclist(0, {changedtick: 0, id: 0})
setreg('"', 'intact')
@/ = 'preserved'
var indexBytes = readblob(ROOT .. '/.git/index')

def Wait(expected: list<string>, before: list<string> = MINE, source: number = BUF)
  for n in range(500)
    if &filetype ==# 'vimrcdiskdiff'
      break
    endif
    sleep 10m
  endfor
  if &filetype !=# 'vimrcdiskdiff'
    writefile(v:errors + [execute('messages'), string(popup_list()), 'missing diff'], '/dev/stderr')
    cquit 1
  endif
  assert_true(g:VimrcDocumentActive())
  assert_equal([], popup_list())
  assert_equal(expected, getline(1, '$'))
  assert_equal(before, getbufline(winbufnr(b:vimrc_diff_pair), 1, '$'))
  assert_equal(before, getbufline(source, 1, '$'))
  assert_true(&readonly && !&modifiable && &diff)
  assert_false(empty(maparg('x', 'n')))
enddef

def Check(text: list<string> = MINE, dirty: bool = true)
  assert_equal(WIN, win_getid())
  assert_equal(BUF, bufnr())
  assert_equal([1, 1], [winnr('$'), tabpagenr('$')])
  assert_equal(PATH, expand('%:p'))
  assert_equal(DIR, getcwd())
  assert_equal([], popup_list())
  assert_false(g:VimrcDocumentActive())
  assert_equal(text, getline(1, '$'))
  assert_equal(dirty, &modified)
  assert_equal(DISK, readfile(PATH))
  assert_equal(indexBytes, readblob(ROOT .. '/.git/index'))
  assert_equal(QF, getqflist({changedtick: 0, id: 0}))
  assert_equal(LOC, getloclist(0, {changedtick: 0, id: 0}))
  assert_equal('intact', getreg('"'))
  assert_equal('preserved', @/)
enddef

def Picked(n: number, total: number = 3)
  assert_match(printf('已选 %d/%d', n, total), &l:statusline, &l:statusline)
  if has('signs')
    for buf in tabpagebuflist()
      var signs = sign_getplaced(buf, {group: 'VimrcHunkReview'})[0].signs
      assert_equal(total, len(signs))
      assert_equal(n, len(filter(signs, (_, sign) => sign.name ==# 'VimrcHunkOn')))
    endfor
  endif
enddef

assert_equal(['head'], getcompletion('VimrcRestore h', 'cmdline'))
assert_false(g:VimrcRestore('bad'))
assert_false(g:VimrcCanRestore('disk'))
assert_false(g:VimrcRestore())
assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), 'simple_restore_disk'))
assert_true(g:VimrcWorkbenchAction('simple_restore_head'))
Wait(HEAD, DISK)
assert_equal(OLD, b:vimrc_diff_name)
feedkeys("]hxa\<CR>", 'xt')
Check(['disk', 'anchor', 'old 中', 'footer', 'disk end'])
assert_true(g:VimrcCanUndoReplacements(ROOT .. '/sub'))
feedkeys(' su', 'xt')
Check(DISK, false)

# Test distinct index, disk and unsaved content, with an unchanged HEAD path.
Git('commit -qm renamed')
writefile(INDEX, PATH)
Git('add .')
indexBytes = readblob(ROOT .. '/.git/index')
writefile(DISK, PATH)
setline(1, MINE)
&l:undolevels = &l:undolevels
cursor(3, 2)
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_restore_disk') >= 0)
assert_true(g:VimrcWorkbenchAction('simple_restore_index'))
Wait(INDEX)
assert_match('暂存区', b:vimrc_diff_label)
feedkeys('x]h]hx', 'xt')
Picked(2)
var partial = ['index', 'anchor', 'mine 😀', 'footer', 'index end']
feedkeys('a', 'xt')
Wait(partial)
assert_match('Enter.*2 块', &l:statusline)
wincmd h
feedkeys("\<Esc>", 'xt')
Picked(2)
wincmd l
Wait(INDEX)
feedkeys("a\<CR>", 'xt')
Check(partial)
assert_equal(2, g:VimrcReplacementFiles(ROOT .. '/sub')[0].count)
feedkeys(' su', 'xt')
Check()

# Preselect source lines, including a reverse visual range. The right
# confirmation buffer changes in place, never the left or real document.
cursor(3, 1)
feedkeys('Vkk fH', 'xt')
Wait(DISK)
Picked(2)
feedkeys('a', 'xt')
Wait(['disk', 'anchor', 'disk 中', 'footer', 'mine end'])
feedkeys("\<Esc>XX", 'xt')
Picked(0)
feedkeys("a\<CR>", 'xt')
Picked(0)
feedkeys('ggVjjx', 'xt')
Picked(2)
feedkeys('X', 'xt')
Picked(3)
feedkeys('q', 'xt')
Check()
:2,2VimrcRestore index
Wait(INDEX)
Picked(0)
feedkeys("a\<CR>q", 'xt')
Check()
:3VimrcRestore HEAD
Wait(HEAD)
Picked(1)
wincmd h
feedkeys("a\<CR>", 'xt')
Check(['mine', 'anchor', 'old 中', 'footer', 'mine end'])
silent undo
Check()

# A restore reached through the undo tree has the same selection behavior.
VimrcTimeline undo
feedkeys('Gd', 'xt')
Wait(DISK)
feedkeys(']hxa', 'xt')
Wait(['mine', 'anchor', 'disk 中', 'footer', 'mine end'])
feedkeys("\<CR>", 'xt')
Check(['mine', 'anchor', 'disk 中', 'footer', 'mine end'])
feedkeys(' su', 'xt')
Check()

# Stale disk and source checks must use the initial fingerprint, even after
# repeatedly entering and leaving the reduced preview.
feedkeys(' fHxa', 'xt')
writefile(['DISK'] + DISK[1 :], PATH)
feedkeys("\<Esc>a\<CR>", 'xt')
assert_equal(MINE, getbufline(BUF, 1, '$'))
writefile(DISK, PATH)
Check()
feedkeys(' fHxa', 'xt')
setbufline(BUF, 1, 'newer')
feedkeys("\<CR>", 'xt')
Check(['newer'] + MINE[1 :])
setline(1, MINE)
&l:undolevels = &l:undolevels
feedkeys(' fHxa', 'xt')
setlocal modifiable noreadonly
setline(1, 'forged')
setlocal nomodified nomodifiable readonly
feedkeys("\<CR>", 'xt')
assert_equal('vimrcdiskdiff', &filetype)
feedkeys('q', 'xt')
Check()

# An unrelated list comparison cannot grant write permission.
VimrcDiff
assert_true(empty(maparg('x', 'n')))
assert_false(g:VimrcDocumentActive())
feedkeys('q', 'xt')
Check()
for key in [' gIq', " gB\<Esc>", " gI\<C-C>"]
  feedkeys(key, 'xt')
  assert_equal('', reg_recording())
  Check()
endfor
VimrcRestore head
cursor(1, 1)
cursor(2, 1)
sleep 200m
Check()
VimrcRestore index
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
sleep 100m
Check()
g:vimrc_remote_workspace = {kind: 'ssh'}
assert_false(g:VimrcRestore('head'))
assert_false(g:VimrcRestore('disk'))
unlet g:vimrc_remote_workspace
setlocal readonly
assert_false(g:VimrcRestore())
setlocal noreadonly
Check()

# Both gaps can share one physical anchor in the shorter snapshot.
const SHORT = ROOT .. '/short'
writefile(['new top', 'only', 'new bottom'], SHORT)
execute 'silent edit ' .. fnameescape(SHORT)
silent :1delete _
silent :2delete _
&l:undolevels = &l:undolevels
const SHORT_BUF = bufnr()
VimrcRestore
wincmd h
feedkeys('x]h', 'xt')
Picked(1, 2)
feedkeys('a', 'xt')
wincmd l
Wait(['new top', 'only'], ['only'], SHORT_BUF)
feedkeys("\<Esc>q", 'xt')
assert_equal(['only'], getline(1, '$'))

# Returning from a partial result must restore the full, longer candidate.
feedkeys(' fHx]hxa', 'xt')
assert_match('Enter', &l:statusline)
feedkeys("\<Esc>[hxa", 'xt')
assert_equal(['only', 'new bottom'], getline(1, '$'))
feedkeys("\<CR>", 'xt')
assert_equal(['only', 'new bottom'], getline(1, '$'))
feedkeys(' su', 'xt')
assert_equal(['only'], getline(1, '$'))

# Insertions above a preserved line and a deletion below it should move
# its mark and text properties, not replace the anchored line in place.
const EDITOR = ['keep mine', 'start', 'one', 'marked', 'two', 'remove', 'end']
const TARGET = ['skip', 'start', 'insert 1', 'insert 2', 'one', 'marked', 'two', 'end']
const RESULT = ['keep mine'] + TARGET[1 :]
writefile(TARGET, ROOT .. '/marks')
execute 'silent edit ' .. fnameescape(ROOT .. '/marks')
setline(1, EDITOR)
deletebufline(bufnr(), 8)
&l:undolevels = &l:undolevels
cursor(4, 1)
normal! ma
prop_type_add('RestoreAnchor', {bufnr: bufnr(), highlight: 'Title'})
prop_add(4, 1, {type: 'RestoreAnchor', length: 4})
feedkeys(' fH]hx]hxa', 'xt')
assert_equal(RESULT, getline(1, '$'))
feedkeys("\<CR>", 'xt')
assert_equal(RESULT, getline(1, '$'))
assert_equal(6, line("'a"))
assert_equal('RestoreAnchor', prop_list(6)[0].type)
feedkeys(' su', 'xt')
assert_equal(EDITOR, getline(1, '$'))
assert_equal(4, line("'a"))
assert_equal('RestoreAnchor', prop_list(4)[0].type)

# Ignored changes remain visible and selectable without changing user options.
writefile(['same', 'b', '  test', 'd', 'E'], ROOT .. '/white')
execute 'silent edit ' .. fnameescape(ROOT .. '/white')
setline(1, ['SAME', 'b', 'test', 'd', 'e'])
const OPTIONS = &diffopt
set diffopt+=icase,iwhiteall
const IGNORE = &diffopt
VimrcRestore
assert_false(&foldenable)
assert_equal(IGNORE, &diffopt)
assert_true(indexof(getmatches(), (_, m) => m.group ==# 'DiffChange') >= 0)
feedkeys('3Gxa', 'xt')
assert_equal(['SAME', 'b', '  test', 'd', 'e'], getline(1, '$'))
feedkeys("\<Esc>a\<CR>", 'xt')
assert_equal(['SAME', 'b', '  test', 'd', 'e'], getline(1, '$'))
assert_equal(IGNORE, &diffopt)
&diffopt = OPTIONS

# A failed or empty selection must never silently become whole-file approval.
writefile(repeat(['same', 'before'], 2001), ROOT .. '/large.txt')
execute 'silent edit ' .. fnameescape(ROOT .. '/large.txt')
setline(1, repeat(['same', 'after'], 2001))
const LARGE = bufnr()
const TICK = b:changedtick
feedkeys(" fHxa\<CR>", 'xt')
assert_match('无法拆分', &l:statusline)
assert_equal(TICK, getbufvar(LARGE, 'changedtick'))
feedkeys('q', 'xt')
assert_equal(TICK, b:changedtick)

nnoremap <leader>fH <Cmd>echo 'mine'<CR>
xnoremap <leader>gB <Cmd>echo 'mine'<CR>
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
assert_match('mine', maparg(g:mapleader .. 'fH', 'n'))
assert_match('mine', maparg(g:mapleader .. 'gB', 'x'))
delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
