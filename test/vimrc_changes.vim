vim9script

set nomore hidden
const BASE = tempname()
const PROJECT = BASE .. '/项目 [one]'
const ELSEWHERE = PROJECT .. '-other'
mkdir(PROJECT .. '/.git', 'p')
mkdir(ELSEWHERE .. '/.git', 'p')
const MIXED = PROJECT .. '/a-before.txt'
const CLEAN = PROJECT .. '/b 中文💡:#.txt'
const LATER = PROJECT .. '/c-after.txt'
const UNRELATED = PROJECT .. '/d.txt'
const OUTSIDE = ELSEWHERE .. '/e.txt'
const ORIGINAL = ['left', 'old', 'right']

def Open(path: string): number
  execute 'edit ' .. fnameescape(path)
  return bufnr()
enddef

def Has(id: string): bool
  return index(g:VimrcWorkbenchCapabilities(), id) >= 0
enddef

def CheckPanel()
  assert_equal('vimrcchanges', &filetype)
  assert_equal('nofile', &buftype)
  assert_false(&modifiable)
  assert_false(&modified)
  assert_false(&buflisted)
  assert_equal('wipe', &bufhidden)
enddef

for path in [MIXED, CLEAN, LATER]
  writefile(ORIGINAL, path)
endfor
writefile(['other work'], UNRELATED)
writefile(['outside'], OUTSIDE)
const OTHER_BUF = Open(OUTSIDE)
setline(1, 'dirty outside')
const UNRELATED_BUF = Open(UNRELATED)
setline(1, 'unrelated change')
const LATER_BUF = Open(LATER)
const SOURCE = Open(MIXED)
const ORIGIN = win_getid()
const DIR = getcwd()
setline(1, 'first edit')
cursor(2, 1)
setqflist([{bufnr: SOURCE, lnum: 2, text: 'search history'}])
setloclist(0, [{bufnr: LATER_BUF, lnum: 1, text: 'compiler'}])
const QF = getqflist({changedtick: 0, id: 0})
const LOC = getloclist(0, {changedtick: 0, id: 0})
setreg('"', 'intact')
@/ = 'prior search'

def CheckUnrelated()
  assert_equal(['other work'], readfile(UNRELATED))
  assert_equal(['outside'], readfile(OUTSIDE))
  assert_true(getbufvar(UNRELATED_BUF, '&modified'))
  assert_true(getbufvar(OTHER_BUF, '&modified'))
  assert_equal(QF, getqflist({changedtick: 0, id: 0}))
  assert_equal(LOC, getloclist(ORIGIN, {changedtick: 0, id: 0}))
  assert_equal('intact', getreg('"'))
  assert_equal('prior search', @/)
  assert_equal(DIR, getcwd())
enddef

assert_true(Has('simple_changes'))
assert_false(Has('simple_changes_replace'))
assert_true(Has('simple_disk_diff'))
assert_false(g:VimrcOpenChanges(true))
assert_equal(1, winnr('$'))
assert_equal('<Cmd>VimrcDiff<CR>', maparg(g:mapleader .. 'fD', 'n'))
assert_equal('<Cmd>VimrcChanges<CR>', maparg(g:mapleader .. 'fc', 'n'))
assert_equal('<Cmd>VimrcReplaceChanges<CR>', maparg(g:mapleader .. 'sc', 'n'))
g:VimrcReplace('old', 'new')
for i in range(500)
  if get(b:, 'vimrc_replace_phase', '') !=# 'running'
    break
  endif
  sleep 10m
endfor
assert_equal('done', get(b:, 'vimrc_replace_phase', ''))
feedkeys('a', 'xt')
assert_true(Has('simple_changes_replace'))
assert_true(Has('simple_replace_undo'))
var files = g:VimrcReplacementFiles(PROJECT)
assert_equal(3, len(files))
for file in files
  file.dirty = false
  file.path = OUTSIDE
endfor
assert_equal([], g:VimrcReplacementFiles(ELSEWHERE))
assert_equal(ORIGIN, win_getid())

# Already-dirty files stay blocked even for "all". Looking and cancelling
# must leave grouped undo intact as well as native lists, views and disk.
redraw
const VIEW = winsaveview()
const HISTORY = getjumplist()
feedkeys(g:mapleader .. 'sc', 'xt')
CheckPanel()
assert_match('2/3', getline(1))
assert_match('^\[-\].*a-before.*替换前', getline(4))
assert_match('^\[x\].*中文', getline(5))
assert_match('^\[x\].*c-after', getline(6))
assert_equal(6, line('$'))
feedkeys(' A', 'xt')
assert_match('0/3', getline(1))
feedkeys("Ajs", 'xt')
assert_match('确认保存', getline(2))
assert_equal(5, line('$'))
assert_match('中文', getline(4))
assert_match('c-after', getline(5))
feedkeys('d]f', 'xt')
assert_equal('vimrcdiskdiff', &filetype)
assert_equal('c-after.txt', b:vimrc_diff_name)
assert_match('2/2', &l:statusline)
feedkeys('[fq', 'xt')
assert_equal(4, line('.'))
assert_match('确认保存', getline(2))
feedkeys("\<Esc>q", 'xt')
assert_equal(ORIGIN, win_getid())
assert_equal(VIEW, winsaveview())
assert_equal(HISTORY, getjumplist())
assert_true(Has('simple_replace_undo'))
assert_equal(ORIGINAL, readfile(CLEAN))
CheckUnrelated()

# A later edit to one target restricts saving independently of grouped undo.
setbufline(LATER_BUF, 3, 'after review')
assert_false(Has('simple_replace_undo'))
VimrcAction simple_changes_replace
assert_match('1/3', getline(1))
assert_match('^\[-\].*替换后', getline(6))
var panel = win_getid()
feedkeys('jd', 'xt')
assert_equal(2, tabpagenr('$'))
assert_equal('vimrcdiskdiff', &filetype)
assert_equal('new', getline(2))
assert_true(&readonly && &diff)
wincmd h
assert_equal('old', getline(2))
feedkeys('q', 'xt')
assert_equal(panel, win_getid())
assert_equal(5, line('.'))
assert_match('1/3', getline(1))
feedkeys("s\<CR>", 'xt')
assert_equal(ORIGIN, win_getid())
assert_equal(SOURCE, bufnr())
assert_equal(['left', 'new', 'right'], readfile(CLEAN))
assert_equal(ORIGINAL, readfile(MIXED))
assert_equal(ORIGINAL, readfile(LATER))
assert_equal(['first edit', 'new', 'right'], getline(1, '$'))
assert_true(&modified)
CheckUnrelated()

# Full-project mode starts unselected, does not include similarly named roots,
# and explicitly permits reviewing the rest of a previously modified buffer.
VimrcActions simple_changes
feedkeys("\<CR>", 'xt')
CheckPanel()
assert_equal(6, line('$'))
assert_match('0/3', getline(1))
assert_match('^\[ \].*替换前', getline(4))
assert_match('^\[ \].*替换后', getline(5))
assert_match('d.txt', getline(6))
feedkeys("s", 'xt')
assert_notmatch('确认保存', getline(2))
setbufvar(SOURCE, '&bufhidden', 'wipe')
feedkeys("j\<CR>k", 'xt')
CheckPanel()
assert_true(bufloaded(SOURCE))
assert_equal('first edit', getbufline(SOURCE, 1)[0])
setbufvar(SOURCE, '&bufhidden', '')
feedkeys(" j\<CR>", 'xt')
assert_equal(LATER_BUF, bufnr())
feedkeys(g:mapleader .. 'fc', 'xt')
assert_match('1/3', getline(1))
feedkeys('s', 'xt')
assert_match('确认保存', getline(2))
assert_equal(4, line('$'))
assert_equal(ORIGINAL, readfile(MIXED))
feedkeys("\<CR>", 'xt')
assert_equal(LATER_BUF, bufnr())
assert_equal(['first edit', 'new', 'right'], readfile(MIXED))
assert_equal(ORIGINAL, readfile(LATER))
assert_false(getbufvar(SOURCE, '&modified'))
CheckUnrelated()

# All targets are revalidated before the first write. A subsequent select-all
# must not silently renew an older selection, even for equal-length disk edits.
VimrcChanges
feedkeys('j ', 'xt')
writefile(['other WORK'], UNRELATED)
feedkeys("As\<CR>", 'xt')
CheckPanel()
assert_match('0/2', getline(1))
assert_equal(['other WORK'], readfile(UNRELATED))
assert_equal(ORIGINAL, readfile(LATER))
feedkeys('q', 'xt')
writefile(['other work'], UNRELATED)
VimrcChanges
feedkeys('As', 'xt')
setbufline(UNRELATED_BUF, 1, 'newer edit')
feedkeys("\<CR>", 'xt')
CheckPanel()
assert_match('0/2', getline(1))
assert_equal(ORIGINAL, readfile(LATER))
CheckUnrelated()

# A manual reload must discard outstanding confirmation and selections.
feedkeys('As', 'xt')
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
assert_equal(1, winnr('$'))
assert_equal(ORIGINAL, readfile(LATER))
assert_equal(ORIGIN, win_getid())
CheckUnrelated()

g:simpleremote_workspace = {kind: 'ssh', target: 'host', root: PROJECT}
assert_false(Has('simple_changes'))
assert_false(Has('simple_disk_diff'))
assert_false(g:VimrcOpenChanges())
unlet g:simpleremote_workspace

# While confirmation is open, a newer set of replacements in other files
# can take the place of the reviewed batch without editing any selected row.
def ReplaceOne(path: string)
  writefile(['old'], path)
  assert_equal(1, g:VimrcApplyReplacements(PROJECT, [{path: path, buf: 0,
    lnum: 1, before: 'old', after: 'new', tick: -1, mtime: getftime(path), size: getfsize(path)}]))
enddef
ReplaceOne(PROJECT .. '/first.txt')
VimrcReplaceChanges
feedkeys('s', 'xt')
assert_match('确认保存', getline(2))
ReplaceOne(PROJECT .. '/second.txt')
feedkeys("\<CR>", 'xt')
CheckPanel()
assert_match('0/1', getline(1))
assert_match('second.txt', getline(4))
assert_equal(['old'], readfile(PROJECT .. '/first.txt'))
assert_equal(['old'], readfile(PROJECT .. '/second.txt'))
feedkeys('q', 'xt')

nnoremap <leader>fc <Cmd>echo 'mine'<CR>
nnoremap <leader>sc <Cmd>echo 'mine'<CR>
nnoremap <leader>fD <Cmd>echo 'mine'<CR>
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
for key in ['sc', 'fc', 'fD']
  assert_match('mine', maparg(g:mapleader .. key, 'n'))
endfor

delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
