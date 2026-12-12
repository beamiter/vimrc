vim9script

set nomore
const TMP = tempname()
const PROJECT = TMP .. '/代码 project'
const FILE1 = PROJECT .. '/a.txt'
const FILE2 = PROJECT .. '/b 中文[2]:#.txt'
mkdir(PROJECT .. '/.git', 'p')
writefile(['old', 'old old', 'tail'], FILE1)
writefile(['😀中 old', 'two old'], FILE2)
execute 'edit ' .. fnameescape(FILE1)
setline(1, 'unsaved')
setline(3, 'local old')
cursor(2, 1)
const BUF = bufnr()
const ORIGIN = win_getid()
const CWD = getcwd()
setqflist([{bufnr: BUF, lnum: 2, text: 'search'}])
setloclist(0, [{bufnr: BUF, lnum: 3, text: 'compiler'}])
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})
setreg('"', 'intact')
@/ = 'original'
redraw
const VIEW = winsaveview()
const HISTORY = getjumplist()

def Wait()
  for i in range(500)
    if get(b:, 'vimrc_replace_phase', '') !=# 'running'
      break
    endif
    sleep 10m
  endfor
  assert_equal('vimrcreplace', &filetype)
  assert_equal('done', get(b:, 'vimrc_replace_phase', 'missing'), getline(1))
  assert_false(&modifiable)
  assert_false(&modified)
  assert_false(&buflisted)
  assert_equal('wipe', &bufhidden)
enddef

def Actions(): list<string>
  return filter(g:VimrcWorkbenchCapabilities(), (_, id) => id =~# '^simple_replace')
enddef

def CheckLists()
  assert_equal(QF, getqflist({id: 0, changedtick: 0}))
  assert_equal(LOC, getloclist(ORIGIN, {id: 0, changedtick: 0}))
  assert_equal('intact', getreg('"'))
  assert_equal('original', @/)
  assert_equal(CWD, getcwd())
enddef

assert_equal(['simple_replace'], Actions())
assert_equal('<Cmd>VimrcReplace<CR>', maparg(g:mapleader .. 'sr', 'n'))
assert_equal('<Cmd>call g:VimrcReplaceVisual()<CR>', maparg(g:mapleader .. 'sr', 'x'))
assert_false(g:VimrcReplace('', 'new'))
assert_false(g:VimrcReplace('old', 'old'))
assert_false(g:VimrcReplace("a\nb", 'new'))
assert_equal(1, winnr('$'))

# A literal search is reviewed in a scratch split with no file-load side effect.
feedkeys(g:mapleader .. "srold\<CR>new\<CR>", 'xt')
Wait()
assert_match('5/5 处.*2/2 文件', getline(1))
assert_match('未保存', getline(4))
assert_match('old old', getline(5))
assert_match('new new', getline(6))
assert_equal(5, line('.'))
assert_equal(0, len(filter(getbufinfo(), (_, info) => info.name ==# FILE2)))
assert_equal([], Actions())
feedkeys('xjjx', 'xt')
assert_match('2/5 处', getline(1))
feedkeys('xkkx', 'xt')
assert_match('5/5 处', getline(1))
feedkeys(' ', 'xt')
assert_match('^\[ \]', getline(5))
assert_match('3/5 处', getline(1))
feedkeys('f', 'xt')
assert_match('5/5 处', getline(1))
feedkeys("]ff", 'xt')
assert_match('😀中', getline('.'))
assert_match('3/5 处.*1/2 文件', getline(1))
feedkeys("AAa", 'xt')
assert_match('0/5 处', getline(1))
assert_equal(['unsaved', 'old old', 'local old'], getbufline(BUF, 1, '$'))
feedkeys('q', 'xt')
assert_equal(ORIGIN, win_getid())
assert_equal(VIEW, winsaveview())
assert_equal(HISTORY, getjumplist())
CheckLists()

# Editing the replacement and refreshing preserve explicit exclusions.
feedkeys(g:mapleader .. "sRnew\<CR>", 'xt')
Wait()
feedkeys("je\<C-U>改&~\<CR>", 'xt')
Wait()
assert_equal('           + 改&~ 改&~', getline(6))
feedkeys("j ]f\<CR>", 'xt')
assert_equal(ORIGIN, win_getid())
assert_equal(FILE2, expand('%:p'))
assert_equal([1, 9], [line('.'), col('.')])
assert_true(&buflisted)
var other = bufnr()
assert_equal(['simple_replace_review'], Actions())
setline(2, 'changed old')
feedkeys(g:mapleader .. 'sp', 'xt')
assert_equal('vimrcreplace', &filetype)
feedkeys('a', 'xt')
assert_equal('vimrcreplace', &filetype, 'stale preview cannot be applied')
assert_equal(['unsaved', 'old old', 'local old'], getbufline(BUF, 1, '$'))
feedkeys('r', 'xt')
Wait()
assert_match('3/5 处', getline(1))
assert_match('^\[ \].*local old', getline(7))
assert_match('^\[ \].*changed old', getline(12))
feedkeys('a', 'xt')
assert_equal(ORIGIN, win_getid())
assert_equal(1, winnr('$'))
assert_equal(['unsaved', '改&~ 改&~', 'local old'], getbufline(BUF, 1, '$'))
assert_equal(['😀中 改&~', 'changed old'], getline(1, '$'))
assert_equal(['old', 'old old', 'tail'], readfile(FILE1))
assert_equal(['😀中 old', 'two old'], readfile(FILE2))
assert_equal(['simple_replace', 'simple_replace_undo'], Actions())
feedkeys(g:mapleader .. 'su', 'xt')
assert_equal(['unsaved', 'old old', 'local old'], getbufline(BUF, 1, '$'))
assert_equal(['😀中 old', 'changed old'], getline(1, '$'))
assert_true(&modified)
assert_true(getbufvar(BUF, '&modified'))
assert_equal(['simple_replace'], Actions())
CheckLists()

# A single-line Visual selection uses byte positions without yanking. Empty
# replacement is an explicit deletion preview, never an immediate edit.
cursor(1, 1)
feedkeys("vl" .. g:mapleader .. "sr\<CR>", 'xt')
Wait()
assert_match('😀中', getline(2))
assert_equal('           +  old', getline(6))
feedkeys("\<Esc>", 'xt')
assert_equal(other, bufnr())
assert_equal('😀中 old', getline(1))
CheckLists()

# A real command-palette invocation, then a later edit blocks grouped undo.
VimrcActions simple_replace
feedkeys("\<CR>changed\<CR>new\<CR>", 'xt')
Wait()
feedkeys('a', 'xt')
assert_equal('new old', getline(2))
setline(2, 'follow-up edit')
assert_equal(['simple_replace'], Actions())
VimrcReplaceUndo
assert_equal('follow-up edit', getline(2))

# Refreshing an initially empty preview must never preselect new changes.
g:VimrcReplace('later', 'now')
Wait()
assert_match('没有可替换', getline(1))
writefile(['later'], PROJECT .. '/later.txt')
feedkeys('r', 'xt')
Wait()
assert_match('0/1 处', getline(1))
feedkeys('q', 'xt')

# Scanning never switches back to the panel after the user leaves it.
assert_true(g:VimrcReplace('old', 'new'))
var preview = win_getid()
win_gotoid(ORIGIN)
for i in range(500)
  if getbufvar(winbufnr(preview), 'vimrc_replace_phase', '') !=# 'running'
    break
  endif
  sleep 10m
endfor
assert_equal(ORIGIN, win_getid())
VimrcAction simple_replace_review
assert_equal(preview, win_getid())
Wait()
close
assert_equal(['simple_replace'], Actions())
g:VimrcReplace('old', 'new')
VimrcReplaceCancel
sleep 50m
assert_equal(1, winnr('$'))
g:VimrcReplace('old', 'new')
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
sleep 100m
assert_equal(1, winnr('$'))
assert_equal(['simple_replace'], Actions())
assert_equal('follow-up edit', getline(2))
g:simpleremote_workspace = {kind: 'ssh', target: 'test', root: PROJECT}
assert_false(g:VimrcReplace('old', 'new'))
assert_equal([], Actions())
unlet g:simpleremote_workspace
b:vimrc_large_file = 1
assert_false(g:VimrcReplace('old', 'new'))
assert_equal([], Actions())
b:vimrc_large_file = 0

nnoremap <leader>sr <Cmd>echo 'personal'<CR>
xnoremap <leader>sr <Cmd>echo 'visual'<CR>
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
assert_match('personal', maparg(g:mapleader .. 'sr', 'n'))
assert_match('visual', maparg(g:mapleader .. 'sr', 'x'))

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
