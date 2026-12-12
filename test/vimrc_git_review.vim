vim9script

set nomore hidden
unlet! $GIT_DIR $GIT_WORK_TREE $GIT_INDEX_FILE $GIT_COMMON_DIR $GIT_OBJECT_DIRECTORY
$GIT_CONFIG_NOSYSTEM = '1'
$GIT_CONFIG_GLOBAL = '/dev/null'
const BASE = tempname()
const ROOT = BASE .. '/项目 [a] % #'
const REL = 'sub/中文 a.txt'
const PATH = ROOT .. '/' .. REL
const NEW = 'x [new].txt'
const BEFORE = 'before.txt'
const AFTER = 'after.txt'
const DELETED = 'removed.txt'
mkdir(ROOT .. '/sub', 'p')
mkdir(ROOT .. '-other', 'p')

def Git(args: string)
  var out = system('git -c user.name=Tester -c user.email=test@example.invalid '
    .. '-c core.hooksPath=/dev/null -c commit.gpgSign=false -C ' .. shellescape(ROOT) .. ' ' .. args)
  assert_equal(0, v:shell_error, out)
enddef

def Open(path: string): number
  execute 'silent edit ' .. fnameescape(path)
  return bufnr()
enddef

def Wait()
  for i in range(500)
    if get(b:, 'vimrc_git_review_phase', '') !=# 'running'
      break
    endif
    sleep 10m
  endfor
  assert_equal('done', get(b:, 'vimrc_git_review_phase', ''), string(getline(1, '$')))
  assert_equal('vimrcgitreview', &filetype)
  assert_false(&modified || &modifiable || &buflisted || &swapfile || &modeline)
enddef

def Find(layer: string, name: string)
  var n = indexof(getline(1, '$'), (_, text) => stridx(text, '[' .. layer .. '] ') == 0
    && stridx(text, name) >= 0)
  assert_true(n >= 3, name .. ' ' .. string(getline(1, '$')))
  cursor(n + 1, 1)
enddef

def Flip(key: string, expected: string)
  feedkeys(key, 'xt')
  for i in range(400)
    if tabpagenr('$') > 1
      break
    endif
    sleep 10m
  endfor
  assert_equal(2, tabpagenr('$'), string(getline(1, '$')))
  assert_equal('vimrcdiskdiff', &filetype)
  assert_true(&readonly && &diff)
  assert_equal(expected, getline(1))
enddef

def Compare(left: string, right: string, key: string = 'd')
  var win = win_getid()
  var pos = line('.')
  Flip(key, right)
  wincmd h
  assert_equal(left, getline(1))
  feedkeys('q', 'xt')
  assert_equal(1, tabpagenr('$'))
  assert_equal(win, win_getid())
  assert_equal(pos, line('.'))
enddef

Git('init -q')
writefile(['# nested project'], ROOT .. '/sub/Cargo.toml')
writefile(['HEAD'], PATH)
writefile(['before'], ROOT .. '/' .. BEFORE)
writefile(['remove me'], ROOT .. '/' .. DELETED)
Git('add .')
Git('commit -qm base')
Git('mv ' .. BEFORE .. ' ' .. AFTER)
writefile(['INDEX'], PATH)
Git('add -- ' .. shellescape(REL))
writefile(['DISK'], PATH)
delete(ROOT .. '/' .. DELETED)
writefile(['untracked'], ROOT .. '/' .. NEW)
const INDEX = readblob(ROOT .. '/.git/index')
const OUT = Open(ROOT .. '-other/other.txt')
setline(1, 'elsewhere')
assert_false(g:VimrcGitReview())
assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), 'simple_git_review'))
mkdir(ROOT .. '/nested/.git', 'p')
const NESTED = Open(ROOT .. '/nested/dirty')
setline(1, 'another repository')
const BUF = Open(PATH)
setline(1, 'BUFFER')
cursor(1, 3)
setqflist([{bufnr: BUF, lnum: 1, text: 'search history'}])
setloclist(0, [{bufnr: OUT, lnum: 1, text: 'compiler'}])
const QF = getqflist({changedtick: 0, id: 0})
const LOC = getloclist(0, {changedtick: 0, id: 0})
const WIN = win_getid()
const DIR = getcwd()
setreg('"', 'intact')
@/ = 'preserved'
redraw
const VIEW = winsaveview()
const HISTORY = getjumplist()

def Untouched()
  assert_equal('BUFFER', getbufline(BUF, 1)[0])
  assert_true(getbufvar(BUF, '&modified'))
  assert_equal(['DISK'], readfile(PATH))
  assert_equal(INDEX, readblob(ROOT .. '/.git/index'))
  assert_equal(QF, getqflist({changedtick: 0, id: 0}))
  assert_equal(LOC, getloclist(WIN, {changedtick: 0, id: 0}))
  assert_equal(DIR, getcwd())
  assert_equal('intact', getreg('"'))
  assert_equal('preserved', @/)
  assert_true(getbufvar(NESTED, '&modified') && getbufvar(OUT, '&modified'))
enddef

assert_equal(ROOT .. '/sub', g:VimrcCachedRoot())
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_git_review_staged') >= 0)
assert_equal(['staged'], getcompletion('VimrcGitReview s', 'cmdline'))
assert_false(g:VimrcGitReview('bad'))
assert_equal('<Cmd>VimrcGitReview<CR>', maparg(g:mapleader .. 'gR', 'n'))
assert_equal('<Cmd>VimrcGitReview staged<CR>', maparg(g:mapleader .. 'gS', 'n'))
feedkeys(g:mapleader .. 'gR', 'xt')
Wait()
assert_match('6/6', getline(1))
assert_match('已暂存.*中文', getline('.'))
assert_notmatch('nested\|other.txt', join(getline(1, '$')))
Compare('HEAD', 'INDEX', "\<CR>")
# Cycle only within the path filter. The unchanged status and real edit
# buffers stay in the original tab while each temporary diff is retired.
feedkeys("/中文\<CR>", 'xt')
assert_match('3/6', getline(1))
Flip('d', 'INDEX')
assert_match('1/3', &l:statusline)
Flip('[f', 'INDEX')
wincmd h
Flip(']f', 'DISK')
assert_match('2/3', &l:statusline)
Flip(']f', 'BUFFER')
assert_match('3/3', &l:statusline)
Flip(']f', 'BUFFER')
Flip('[f', 'DISK')
feedkeys('q', 'xt')
assert_match('工作区.*中文', getline('.'))
assert_match('3/6', getline(1))
feedkeys("\<C-U>", 'xt')
Find('工作区', REL)
Compare('INDEX', 'DISK')
Find('未保存', REL)
Compare('DISK', 'BUFFER')
Find('未跟踪', NEW)
Compare('', 'untracked')
Find('工作区', DELETED)
Compare('remove me', '')
feedkeys('o', 'xt')
assert_equal('vimrcgitreview', &filetype)
assert_false(bufexists(ROOT .. '/' .. DELETED))
Find('已暂存', AFTER)
assert_match(BEFORE, getline('.'))
Compare('before', 'before')
feedkeys("/BEFORE\<CR>", 'xt')
assert_match('1/6', getline(1))
assert_match(AFTER, getline('.'))
feedkeys("\<C-U>\<Tab>", 'xt')
assert_match('已暂存.*2/6', getline(1))
feedkeys("\<Tab>", 'xt')
assert_match('工作区.*2/6', getline(1))
Find('工作区', REL)
feedkeys('r', 'xt')
Wait()
assert_match('工作区.*中文', getline('.'))
feedkeys("\<S-Tab>q", 'xt')
assert_equal(WIN, win_getid())
assert_equal(VIEW, winsaveview())
assert_equal(HISTORY, getjumplist())
Untouched()

VimrcActions review staged
feedkeys("\<CR>", 'xt')
Wait()
assert_match('已暂存.*2/6', getline(1))
VimrcGitReview untracked
assert_match('未跟踪.*1/6', getline(1))
const PANEL = win_getid()
set autowriteall
feedkeys('o', 'xt')
set noautowriteall
assert_equal(WIN, win_getid())
assert_equal(ROOT .. '/' .. NEW, expand('%:p'))
feedkeys(g:mapleader .. 'gR', 'xt')
assert_equal(PANEL, win_getid())
assert_match(NEW->escape('[]'), getline('.'))
feedkeys('q', 'xt')
Untouched()
execute 'buffer ' .. BUF

# A SimpleGit status row is identified by its raw path table. Rendered
# text is untrusted; closing the review returns to the original status row.
botright :7new
execute 'file ' .. fnameescape('simplegit://status')
setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted
setline(1, repeat(['ignore me'], 7))
setlocal nomodifiable nomodified
b:simplegit_root = ROOT
b:simplegit_remote = false
b:simplegit_paths = ['', REL, NEW, REL, AFTER, REL, DELETED]
cursor(5, 1)
const STATUS = win_getid()
VimrcAction simple_git_review
Wait()
assert_match(AFTER, getline('.'))
Compare('before', 'before')
feedkeys('q', 'xt')
assert_equal(STATUS, win_getid())
assert_equal(5, line('.'))
b:simplegit_remote = true
assert_false(g:VimrcGitReview())
close
Untouched()

# No stale scan can claim focus or reopen a panel after cancellation.
VimrcGitReview
feedkeys('q', 'xt')
sleep 100m
assert_equal(WIN, win_getid())
assert_equal(1, winnr('$'))
VimrcGitReview
doautocmd User SimpleRemoteWorkspaceChanged
assert_equal(1, winnr('$'))
g:simpleremote_workspace = {kind: 'ssh', target: 'host', root: ROOT}
assert_false(g:VimrcGitReview())
assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), 'simple_git_review'))
unlet g:simpleremote_workspace
VimrcGitReview
nnoremap <leader>gR <Cmd>echo 'mine'<CR>
nnoremap <leader>gS <Cmd>echo 'mine'<CR>
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
sleep 100m
assert_equal(WIN, win_getid())
assert_equal(1, winnr('$'))
assert_match('mine', maparg(g:mapleader .. 'gR', 'n'))
assert_match('mine', maparg(g:mapleader .. 'gS', 'n'))
Untouched()
delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
