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
const ORIGINAL = ['before', 'é😀', '', 'tail']
const DISK = ["\ufeffafter\r", "tail\r", '']
mkdir(ROOT .. '/sub', 'p')

def Git(args: string): string
  var out = system('git -c user.name=Tester -c user.email=test@example.invalid '
    .. '-c core.hooksPath=/dev/null -c commit.gpgSign=false -C ' .. shellescape(ROOT) .. ' ' .. args)
  assert_equal(0, v:shell_error, out)
  return trim(out)
enddef

def Wait()
  for i in range(500)
    if get(b:, 'vimrc_timeline_phase', '') !=# 'running'
      break
    endif
    sleep 10m
  endfor
  assert_equal('done', get(b:, 'vimrc_timeline_phase', ''), string(getline(1, '$')))
  assert_equal('vimrctimeline', &filetype)
  assert_false(&modified || &modifiable || &buflisted || &swapfile || &modeline)
enddef

def Flip(keys: string, left: list<string>, right: list<string>, writable: bool = false)
  feedkeys(keys, 'xt')
  for i in range(400)
    if tabpagenr('$') > 1
      break
    endif
    sleep 10m
  endfor
  if &filetype !=# 'vimrcdiskdiff'
    writefile(v:errors + [execute('messages'), string(getline(1, '$')), 'failed ' .. keytrans(keys)], '/dev/stderr')
    cquit 1
  endif
  assert_true(&readonly && &diff && !&modifiable)
  assert_equal(writable, g:VimrcDocumentActive())
  assert_equal(writable, &l:statusline =~# 'a 恢复')
  assert_equal(left, getbufline(winbufnr(b:vimrc_diff_pair), 1, '$'))
  assert_equal(right, getline(1, '$'))
enddef

def Back()
  feedkeys('q', 'xt')
  assert_equal(1, tabpagenr('$'))
  assert_false(g:VimrcDocumentActive())
  assert_equal('vimrctimeline', &filetype)
enddef

Git('init -q')
writefile(ORIGINAL, ROOT .. '/' .. OLD)
Git('add .')
Git('commit -qm initial')
const FIRST = Git('rev-parse HEAD')
Git('mv ' .. shellescape(OLD) .. ' ' .. shellescape(REL))
Git('commit -qm rename')
writefile(DISK, PATH, 'b')
Git('add .')
Git('commit -qm updated')
const INDEX = readblob(ROOT .. '/.git/index')
writefile(['# nested project'], ROOT .. '/sub/Cargo.toml')
execute 'edit ' .. fnameescape(PATH)
const BUF = bufnr()
const WIN = win_getid()
const FORMAT = [&fileformat, &bomb, &endofline, &fixendofline]
setline(1, 'draft')
&l:undolevels = &l:undolevels
setline(1, 'discarded')
&l:undolevels = &l:undolevels
silent undo
setline(1, 'unsaved')
&l:undolevels = &l:undolevels
const TREE = undotree()
const CURRENT = ['unsaved', 'tail']
const HEAD = ['after', 'tail']
setqflist([{bufnr: BUF, lnum: 1, text: 'search history'}])
setloclist(0, [{bufnr: BUF, lnum: 1, text: 'compiler'}])
const QF = getqflist({changedtick: 0, id: 0})
const LOC = getloclist(0, {changedtick: 0, id: 0})
setreg('"', 'intact')
@/ = 'preserved'
cursor(1, 4)
redraw
const VIEW = winsaveview()

def Unchanged()
  assert_equal(WIN, win_getid())
  assert_equal(BUF, bufnr())
  assert_equal(1, winnr('$'))
  assert_equal(CURRENT, getline(1, '$'))
  assert_true(&modified)
  assert_equal(FORMAT, [&fileformat, &bomb, &endofline, &fixendofline])
  assert_equal(DISK, readfile(PATH, 'b'))
  assert_equal(INDEX, readblob(ROOT .. '/.git/index'))
  assert_equal(QF, getqflist({changedtick: 0, id: 0}))
  assert_equal(LOC, getloclist(WIN, {changedtick: 0, id: 0}))
  assert_equal('intact', getreg('"'))
  assert_equal('preserved', @/)
enddef

assert_equal(['undo'], getcompletion('VimrcTimeline u', 'cmdline'))
assert_equal('<Cmd>VimrcTimeline<CR>', maparg(g:mapleader .. 'gT', 'n'))
assert_equal('<Cmd>VimrcTimeline undo<CR>', maparg(g:mapleader .. 'fU', 'n'))
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_timeline_undo') >= 0)
feedkeys(g:mapleader .. 'gT', 'xt')
Wait()
assert_match('Git.*3/3', getline(1))
assert_match('updated', getline('.'))
assert_match('原名.*新 文件', getline(5))
assert_false(g:VimrcCanTimeline())
Flip("\<CR>", CURRENT, HEAD, true)
Flip(']f', CURRENT, ORIGINAL, true)
Flip('[f', CURRENT, HEAD, true)
feedkeys("a\<Esc>", 'xt')
assert_match('a 恢复', &l:statusline)
Back()
Flip('p', ORIGINAL, HEAD)
Flip(']f', ORIGINAL, ORIGINAL)
assert_equal(OLD, getbufvar(winbufnr(b:vimrc_diff_pair), 'vimrc_diff_name'))
assert_equal(REL, b:vimrc_diff_name)
Flip(']f', [''], ORIGINAL)
Back()
feedkeys("m/Tester UPD\<CR>", 'xt')
assert_match('1/3.*基准', getline(1))
Flip('d', ORIGINAL, HEAD)
Back()
feedkeys("\<C-U>\<Tab>", 'xt')
Wait()
assert_match('撤销.*基准', getline(1))
assert_match('当前', getline(4))
assert_match('分支', getline(5))
Flip('jd', ORIGINAL, ['discarded', 'tail'])
Back()
Flip('p', ['draft', 'tail'], ['discarded', 'tail'])
Back()
Flip('Md', CURRENT, ['discarded', 'tail'], true)
Back()
feedkeys('q', 'xt')
Unchanged()
assert_equal(TREE, undotree())
assert_equal(VIEW, winsaveview())

# An immutable historical blob may supply text, never its original filename,
# executable bit, line-ending policy, or BOM.
assert_true(g:VimrcWorkbenchAction('simple_timeline'))
Wait()
Flip('Gd', CURRENT, ORIGINAL, true)
feedkeys("a\<CR>", 'xt')
assert_equal(WIN, win_getid())
assert_equal(PATH, expand('%:p'))
assert_equal(ORIGINAL, getline(1, '$'))
assert_equal(FORMAT, [&fileformat, &bomb, &endofline, &fixendofline])
assert_equal(DISK, readfile(PATH, 'b'))
assert_equal('restore', g:VimrcLastEditKind())
assert_true(g:VimrcCanUndoReplacements(ROOT .. '/sub'))
feedkeys(g:mapleader .. 'sc', 'xt')
assert_match('恢复正文结果.*0/1', getline(1))
assert_match('恢复正文前已有修改', getline(4))
feedkeys('Aq', 'xt')
feedkeys(g:mapleader .. 'su', 'xt')
Unchanged()

# An altered snapshot or source buffer revokes permission to restore.
assert_true(g:VimrcWorkbenchAction('simple_timeline_undo'))
Wait()
Flip('Gd', CURRENT, HEAD, true)
setlocal modifiable noreadonly
setline(1, 'tampered')
setlocal nomodified nomodifiable readonly
feedkeys("a\<CR>", 'xt')
assert_equal('vimrcdiskdiff', &filetype)
Back()
Flip('d', CURRENT, HEAD, true)
setbufline(BUF, 1, 'newer')
setbufvar(BUF, '&undolevels', getbufvar(BUF, '&l:undolevels'))
feedkeys("a\<CR>", 'xt')
assert_equal('vimrctimeline', &filetype)
assert_equal(['newer', 'tail'], getbufline(BUF, 1, '$'))
feedkeys('d', 'xt')
assert_equal('vimrctimeline', &filetype)
feedkeys('r', 'xt')
Wait()
Flip('Gd', ['newer', 'tail'], HEAD, true)
writefile(["\ufeffalter\r", "tail\r", ''], PATH, 'b')
feedkeys("a\<CR>", 'xt')
assert_equal(['newer', 'tail'], getbufline(BUF, 1, '$'))
g:VimrcCloseTimeline()
writefile(DISK, PATH, 'b')
setline(1, 'unsaved')
&l:undolevels = &l:undolevels
Unchanged()
setlocal readonly
feedkeys(g:mapleader .. 'fU', 'xt')
Wait()
Flip('Gd', CURRENT, HEAD)
Back()
feedkeys('q', 'xt')
setlocal noreadonly
Unchanged()

# A SimpleGit row supplies a path and optional SHA. Never treat a scratch
# buffer as a source of mutable text, even when the real file is loaded.
new
setlocal buftype=nofile bufhidden=wipe noswapfile
file simplegit://history/demo
b:simplegit_shas = [FIRST]
b:simplegit_src_path = PATH
assert_false(g:VimrcCanTimeline(true))
assert_true(g:VimrcTimeline())
Wait()
assert_match('initial', getline('.'))
Flip('d', HEAD, ORIGINAL)
Back()
feedkeys('q', 'xt')
assert_equal('simplegit://history/demo', bufname())
bwipeout!
VimrcGitReview unsaved
for i in range(500)
  if b:vimrc_git_review_phase !=# 'running'
    break
  endif
  sleep 10m
endfor
assert_equal(PATH, g:VimrcGitReviewPath())
feedkeys('t', 'xt')
Wait()
Flip('Gd', HEAD, ORIGINAL)
Back()
feedkeys('q', 'xt')
assert_equal('vimrcgitreview', &filetype)
feedkeys('q', 'xt')
Unchanged()
g:vimrc_timeline_limit = 2
VimrcTimeline
feedkeys('rr', 'xt')
Wait()
assert_match('2/2+', getline(1))
unlet g:vimrc_timeline_limit
feedkeys('rq', 'xt')
sleep 100m
Unchanged()

g:vimrc_remote_workspace = {kind: 'ssh'}
assert_false(g:VimrcTimeline())
assert_false(g:VimrcCanTimeline())
unlet g:vimrc_remote_workspace
VimrcTimeline undo
doautocmd User SimpleRemoteWorkspaceChanged
Unchanged()
VimrcTimeline undo
Flip('Gd', CURRENT, HEAD, true)
nnoremap <leader>gT <Cmd>echo 'mine'<CR>
nnoremap <leader>fU <Cmd>echo 'mine'<CR>
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
assert_false(g:VimrcDocumentActive())
assert_match('mine', maparg(g:mapleader .. 'gT', 'n'))
assert_match('mine', maparg(g:mapleader .. 'fU', 'n'))
Unchanged()

execute 'edit ' .. fnameescape(BASE .. '/other')
assert_false(g:VimrcTimeline('git'))
assert_true(g:VimrcTimeline())
Wait()
assert_match('撤销', getline(1))
assert_match('没有可浏览', getline(4))
feedkeys('q', 'xt')
delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
