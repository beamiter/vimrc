vim9script

# A shared tree buffer must keep the active file and destination editor
# independent in each tab, including a tab restored with focus in the tree.
set nocompatible nomore hidden
const RUNTIME = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
g:simpletree_daemon_path = g:jvide_daemon_path
g:simpletree_persist_width = 0
g:simpletree_state_file = tempname() .. '/state.json'
g:simpletree_use_nerdfont = 0
g:simpletree_choose_window = 0
runtime plugin/simpletree.vim

const PROJECT = tempname()
mkdir(PROJECT, 'p')
for name in ['alpha.txt', 'beta.txt', 'gamma.txt', 'delta.txt']
  writefile([name], PROJECT .. '/' .. name)
endfor

def TreeWin(): number
  for info in getwininfo()
    if info.tabnr == tabpagenr() && getbufvar(info.bufnr, '&filetype') ==# 'simpletree'
      return info.winid
    endif
  endfor
  return 0
enddef

def FindLine(winid: number, name: string): number
  var lines = getbufline(winbufnr(winid), 1, '$')
  for i in range(len(lines))
    if lines[i] =~# '\V ' .. escape(name, '\') .. '\m$'
      return i + 1
    endif
  endfor
  return 0
enddef

def AwaitTree(winid: number)
  var elapsed = 0
  while FindLine(winid, 'delta.txt') == 0 && elapsed < 4000
    sleep 20m
    elapsed += 20
  endwhile
  assert_true(FindLine(winid, 'delta.txt') > 0, 'fixture directory should be listed')
enddef

def ActiveName(winid: number): string
  var matches = filter(getmatches(winid), (_, item) => item.group ==# 'SimpleTreeActiveFile')
  if len(matches) != 1
    assert_equal(1, len(matches), 'one active file match per tree window')
    return ''
  endif
  return get(getbufline(winbufnr(winid), matches[0].pos1[0]), 0, '')
enddef

execute 'edit ' .. fnameescape(PROJECT .. '/alpha.txt')
var alpha = win_getid()
execute 'vsplit ' .. fnameescape(PROJECT .. '/gamma.txt')
var peer = win_getid()
win_gotoid(alpha)
execute 'SimpleTree ' .. fnameescape(PROJECT)
var firstTree = TreeWin()
AwaitTree(firstTree)
assert_match('alpha.txt$', ActiveName(firstTree))

# Leave tab one with tree focus. Returning to it cannot trigger BufEnter
# on alpha.txt, so a global last-file value used to retain beta.txt here.
execute 'tabnew ' .. fnameescape(PROJECT .. '/beta.txt')
var beta = win_getid()
# A refresh can complete while the current tab has no tree. Rendering
# must leave that tab alone and show new entries when we return.
writefile(['fresh'], PROJECT .. '/added.txt')
simpletree#Refresh()
assert_equal([beta, 1, 0], [win_getid(), winnr('$'), TreeWin()])
tabprevious
for _ in range(200)
  if FindLine(firstTree, 'added.txt') > 0
    break
  endif
  sleep 20m
endfor
assert_true(FindLine(firstTree, 'added.txt') > 0)
assert_equal(firstTree, win_getid())
tabnext
assert_equal([beta, 1, 0], [win_getid(), winnr('$'), TreeWin()])
execute 'SimpleTree ' .. fnameescape(PROJECT)
var secondTree = TreeWin()
AwaitTree(secondTree)
assert_equal(winbufnr(firstTree), winbufnr(secondTree), 'retain the shared tree buffer')
assert_match('alpha.txt$', ActiveName(firstTree))
assert_match('beta.txt$', ActiveName(secondTree))
tabprevious
assert_equal(firstTree, win_getid())
simpletree#OnRevealActive()
assert_match('alpha.txt$', getline('.'), 'reveal this tab editor from its tree')

cursor(FindLine(firstTree, 'delta.txt'), 1)
simpletree#OnEnter()
assert_equal(alpha, win_getid(), 'reuse the remembered editor after another tab was active')
assert_equal('delta.txt', expand('%:t'))
assert_equal('gamma.txt', fnamemodify(bufname(winbufnr(peer)), ':t'))
assert_match('delta.txt$', ActiveName(firstTree))
assert_match('beta.txt$', ActiveName(secondTree))

# Both editor windows now show the same file. Only WinEnter distinguishes
# which editor group should receive the next file selected in the tree.
var same = bufnr()
win_gotoid(peer)
execute 'buffer ' .. same
win_gotoid(alpha)
win_gotoid(peer)
win_gotoid(firstTree)
cursor(FindLine(firstTree, 'alpha.txt'), 1)
simpletree#OnEnter()
assert_equal(peer, win_getid(), 'same-buffer window switches update the destination')
assert_equal('alpha.txt', expand('%:t'))
assert_equal('delta.txt', fnamemodify(bufname(winbufnr(alpha)), ':t'))
tabnext
assert_equal(secondTree, win_getid())
simpletree#OnRevealActive()
assert_match('beta.txt$', getline('.'))
assert_equal('beta.txt', fnamemodify(bufname(winbufnr(beta)), ':t'))

if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/tab-editors-errors.log')
  cquit 1
endif
qa!
