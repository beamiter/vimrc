vim9script

set nomore hidden
unlet! $GIT_DIR $GIT_WORK_TREE $GIT_INDEX_FILE $GIT_COMMON_DIR $GIT_OBJECT_DIRECTORY $GIT_ALTERNATE_OBJECT_DIRECTORIES
$GIT_CONFIG_NOSYSTEM = '1'
$GIT_CONFIG_GLOBAL = '/dev/null'
const BASE = tempname()
const ROOT = BASE .. '/项目 [x] # %'
const PATH = ROOT .. '/a "测试" # % 😀.txt'
const ALT = ROOT .. '/z.txt'
const GAP = ['a', 'b', 'c', 'd', 'e', 'f']
mkdir(ROOT, 'p')

def Git(args: string, code: number = 0)
  var out = system('git -c user.name=Tester -c user.email=test@example.invalid '
    .. '-c core.hooksPath=/dev/null -c commit.gpgSign=false -c merge.conflictStyle=diff3 '
    .. '-C ' .. shellescape(ROOT) .. ' ' .. args)
  assert_equal(code, v:shell_error, out)
enddef

def Commit(name: string)
  writefile(['start', name] + GAP + [name .. '2', 'end'], PATH)
  writefile([name .. ' alt'], ALT)
  Git('add .')
  Git('commit -qm ' .. name)
enddef

Git('init -q -b main')
Commit('base')
Git('switch -q -c other')
Commit('theirs')
Git('switch -q main')
Commit('ours')
Git('merge other', 1)
const INDEX = readblob(ROOT .. '/.git/index')
const DISK = readfile(PATH)
const MARKERS = g:VimrcMergeBlocks(DISK)
assert_equal(2, len(MARKERS))
assert_true(MARKERS[0].has_base)
execute 'silent edit ' .. fnameescape(PATH)
cursor(1, 1)
const SOURCE = bufnr()
const WIN = win_getid()
const DIR = getcwd()
setqflist([{bufnr: SOURCE, lnum: 2, text: 'search history'}])
setloclist(0, [{bufnr: SOURCE, lnum: 3, text: 'compiler'}])
const QF = getqflist({changedtick: 0, id: 0})
const LOC = getloclist(0, {changedtick: 0, id: 0})
setreg('"', 'intact')
@/ = 'preserved'

def CheckSource(expected: list<string>, dirty: bool)
  assert_equal(WIN, win_getid())
  assert_equal(SOURCE, bufnr())
  assert_equal(1, tabpagenr('$'))
  assert_equal(dirty, !!&modified)
  assert_equal(expected, getline(1, '$'))
  assert_equal(INDEX, readblob(ROOT .. '/.git/index'))
  assert_equal(DISK, readfile(PATH))
  assert_equal('preserved', @/)
  assert_equal('intact', getreg('"'))
  assert_equal(QF, getqflist({changedtick: 0, id: 0}))
  assert_equal(LOC, getloclist(WIN, {changedtick: 0, id: 0}))
  assert_equal(DIR, getcwd())
  assert_false(g:VimrcDocumentActive() || &diff)
enddef

def WaitDiff(key: string, lhs: string, rhs: string)
  feedkeys(key, 'xt')
  for i in range(500)
    if &filetype ==# 'vimrcdiskdiff'
      break
    endif
    sleep 10m
  endfor
  assert_equal('vimrcdiskdiff', &filetype)
  assert_true(&diff && &readonly && !&modifiable)
  assert_true(index(getline(1, '$'), rhs) >= 0)
  wincmd h
  assert_true(index(getline(1, '$'), lhs) >= 0)
enddef

def MergePage(i: number, done: number)
  assert_true(g:VimrcMergeActive() && g:VimrcDocumentActive())
  assert_equal('vimrcmerge', &filetype)
  assert_equal('result', b:vimrc_merge_role)
  assert_equal([i, done, 2], [b:vimrc_merge_index, b:vimrc_merge_done, b:vimrc_merge_total])
  assert_equal([g:VimrcMergeDiffActive() ? 3 : 2, 3], [tabpagenr('$'), winnr('$')])
  for w in range(1, 3)
    var buf = winbufnr(w)
    assert_true(getbufvar(buf, '&readonly') && !getbufvar(buf, '&modifiable'))
    assert_false(buflisted(buf) || getbufvar(buf, '&swapfile') || getbufvar(buf, '&modeline'))
    assert_equal('nofile', getbufvar(buf, '&buftype'))
    assert_equal(w < 3, !!getwinvar(w, '&diff'))
  endfor
enddef

assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_merge') >= 0)
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_conflicts') >= 0)
VimrcAction simple_conflicts
for i in range(500)
  if get(b:, 'vimrc_git_review_phase', '') !=# 'running'
    break
  endif
  sleep 10m
endfor
assert_equal('done', get(b:, 'vimrc_git_review_phase', ''))
assert_match('\[冲突\]', getline(1))
assert_true(g:VimrcConflictSelected())
assert_equal(PATH, g:VimrcGitReviewPath())
const REVIEW = bufnr()
WaitDiff('g2', 'base', 'ours')
WaitDiff(']f', 'base alt', 'ours alt')
WaitDiff('[f', 'base', 'ours')
feedkeys('q', 'xt')
WaitDiff('g3', 'base', 'theirs')
feedkeys('q', 'xt')
WaitDiff('d', 'ours', 'theirs')
feedkeys('qm', 'xt')
MergePage(1, 0)
assert_match('基线', getline(4))
feedkeys('a', 'xt')
MergePage(1, 0)
feedkeys('o]xt', 'xt')
MergePage(2, 2)
feedkeys('a', 'xt')
const MERGED = ['start', 'ours'] + GAP + ['theirs2', 'end']
assert_equal(MERGED, getline(1, '$'))
assert_equal(DISK, getbufline(SOURCE, 1, '$'))
normal! gT
feedkeys('x', 'xt')
MergePage(2, 2)
normal! gt
feedkeys("\<CR>", 'xt')
CheckSource(MERGED, true)
assert_match('编辑区无冲突标记', getbufline(REVIEW, 4)[0])
assert_equal('', g:VimrcMergeStatusline())
assert_equal('merge', g:VimrcLastEditKind())
assert_equal('合并冲突', g:VimrcLastEditName())
g:VimrcCheckReplacement(ROOT, SOURCE)
feedkeys(' gC', 'xt')
assert_match('编辑区无冲突标记', getline('.'))
win_gotoid(WIN)
feedkeys(' su', 'xt')
CheckSource(DISK, false)
assert_match('编辑区未决 2', getbufline(REVIEW, 4)[0])
assert_equal('冲突 2', g:VimrcMergeStatusline())
feedkeys(' gC', 'xt')
assert_equal('vimrcgitreview', &filetype)
assert_match('编辑区未决 2', getline('.'))
assert_true(g:VimrcConflictSelected())
VimrcAction simple_merge
MergePage(1, 0)
feedkeys('q', 'xt')
g:VimrcCloseGitReview()
CheckSource(DISK, false)

# A partial operation must never become eligible for batch save.
cursor(2, 1)
const HISTORY = getjumplist()
feedkeys(' gMoa', 'xt')
assert_match('未决 1', b:vimrc_diff_status)
feedkeys("\<CR>", 'xt')
const PART = ['start', 'ours'] + DISK[MARKERS[0].last :]
CheckSource(PART, true)
assert_equal('冲突 1', g:VimrcMergeStatusline())
assert_match('^<<<<<<<', getline('.'))
assert_equal(1, g:VimrcReplacementFiles(ROOT)[0].remaining)
try
  g:VimrcCheckReplacement(ROOT, SOURCE)
  assert_report('partial batch should be blocked')
catch
  assert_match('冲突', v:exception)
endtry
feedkeys(' scAs', 'xt')
assert_match('0/1', getline(1))
assert_match('^\[-\].*仍有 1 处冲突', getline(4))
feedkeys('q su', 'xt')
CheckSource(DISK, false)
assert_equal(HISTORY, getjumplist())

# Manual drafts stay private. Cancelling or editing markers cannot apply.
setline(1, 'dirty')
assert_equal('', g:VimrcMergeStatusline())
setline(3, 'mine')
const DIRTY = getline(1, '$')
cursor(3, 1)
normal! ma
cursor(10, 1)
normal! mb
cursor(3, 1)
VimrcMerge
assert_equal(['mine'], getbufline(winbufnr(1), 1, '$'))
feedkeys('e', 'xt')
assert_equal('vimrcmergeedit', &filetype)
assert_false(&swapfile || &modeline || &buflisted)
setline(1, '<<<<<<< nope')
feedkeys("\<CR>", 'xt')
assert_equal('vimrcmergeedit', &filetype)
feedkeys('q', 'xt')
MergePage(1, 0)
feedkeys('e', 'xt')
setline(1, ['手工', '结果'])
feedkeys("\<CR>On", 'xt')
MergePage(1, 2)
feedkeys("a\<CR>", 'xt')
CheckSource(['dirty', '手工', '结果'] + GAP + ['ours2', 'end'], true)
assert_equal('b', getline(line("'b")))
assert_true(g:VimrcReplacementFiles(ROOT)[0].dirty)
feedkeys(' su', 'xt')
CheckSource(DIRTY, true)
assert_equal(10, line("'b"))

# Tampering with a pane, a review snapshot, or the document invalidates it.
cursor(3, 1)
feedkeys(' gMoa', 'xt')
setlocal noreadonly modifiable
setline(1, 'changed')
setlocal readonly nomodifiable
feedkeys("\<CR>", 'xt')
assert_equal('vimrcdiskdiff', &filetype)
feedkeys('q', 'xt')
MergePage(1, 1)
setlocal noreadonly modifiable
setline(1, 'changed')
setlocal readonly nomodifiable
feedkeys('a', 'xt')
assert_equal('vimrcmerge', &filetype)
VimrcMergeCancel
CheckSource(DIRTY, true)
feedkeys(' gMOa', 'xt')
setbufvar(SOURCE, '&tabstop', &tabstop + 1)
feedkeys("\<CR>", 'xt')
assert_true(g:VimrcMergeActive())
VimrcMergeCancel
CheckSource(DIRTY, true)
feedkeys(' gMTa', 'xt')
setbufline(SOURCE, 1, 'other edit')
feedkeys("\<CR>", 'xt')
assert_true(g:VimrcMergeActive())
VimrcMergeCancel
assert_equal('other edit', getline(1))
setline(1, 'dirty')
feedkeys(' gMTa', 'xt')
writefile(['START'] + DISK[1 :], PATH)
feedkeys("\<CR>", 'xt')
assert_true(g:VimrcMergeActive())
VimrcMergeCancel
writefile(DISK, PATH)
CheckSource(DIRTY, true)

# Manual window closes, added windows and reloads must not leak callbacks
# or take user buffers with them.
VimrcMerge
close
sleep 50m
CheckSource(DIRTY, true)
VimrcMerge
new
setline(1, 'keep this user buffer')
const USER = bufnr()
wincmd p
VimrcMergeCancel
assert_equal(['keep this user buffer'], getbufline(USER, 1, '$'))
assert_true(getbufvar(USER, '&modified'))
execute 'bwipeout! ' .. USER
CheckSource(DIRTY, true)
feedkeys(' gMOa', 'xt')
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
CheckSource(DIRTY, true)
feedkeys(' gMe', 'xt')
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
CheckSource(DIRTY, true)
setlocal readonly
assert_false(g:VimrcMerge())
setlocal noreadonly
g:vimrc_remote_workspace = {name: 'other'}
assert_false(g:VimrcMerge())
unlet g:vimrc_remote_workspace
setline(4, '<<<<<<< nested')
assert_false(g:VimrcMerge())
assert_false(g:VimrcDocumentActive())
assert_equal(DISK, readfile(PATH))
assert_equal(INDEX, readblob(ROOT .. '/.git/index'))
nnoremap <leader>gM <Cmd>echo 'mine'<CR>
nnoremap <leader>gC <Cmd>echo 'mine'<CR>
nnoremap ]x <Cmd>echo 'mine'<CR>
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
for key in [' gM', ' gC', ']x']
  assert_match('mine', maparg(key, 'n'))
endfor
assert_equal(1, len(filter(copy(g:simpleline_custom_right),
  (_, value) => get(value, 'fn', '') ==# 'g:VimrcMergeStatusline')))
delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
