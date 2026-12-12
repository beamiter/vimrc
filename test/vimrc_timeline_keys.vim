vim9script

import './keyboard.vim' as keyboard

set nomore
if empty($VIMRC_TEST_TIMELINE_KEYS)
  keyboard.Check('timeline_keys', 'VIMRC_TEST_TIMELINE_KEYS', [
    ['', '^edit mine'],
    [' fU', '^list 4 .*撤销.*3/3'],
    ['j', '^list 5 '],
    ['m', '^list 5 .*基准 #1'],
    ['k', '^list 4 .*基准 #1'],
    ["\<CR>", '^readonly first → mine'],
    ['q', '^list 4 .*基准 #1'],
    ['M', '^list 4 .*编辑区'],
    ['p', '^readonly first → mine'],
    [']f', '^readonly disk → first'],
    ['q', '^list 5 '],
    ['d', '^diff mine → first'],
    [']f', '^diff mine → disk'],
    ['[f', '^diff mine → first'],
    ['a', '^armed mine → first'],
    ["\<Esc>", '^diff mine → first'],
    ['a', '^armed mine → first'],
    ["\<CR>", '^edit first'],
    [' su', '^edit mine'],
    [' gT', '^list 4 .*撤销'],
    ['q', '^edit mine'],
  ])
endif

const BASE = tempname()
const FILE = BASE .. '/file.txt'
mkdir(BASE)
writefile(['disk'], FILE)
execute 'silent edit ' .. fnameescape(FILE)
const BUF = bufnr()
setline(1, 'first')
&l:undolevels = &l:undolevels
setline(1, 'mine')
&l:undolevels = &l:undolevels

def State(): string
  if &filetype ==# 'vimrctimeline'
    return 'list ' .. line('.') .. ' ' .. getline(1)
  elseif &filetype ==# 'vimrcdiskdiff'
    var phase = !g:VimrcDocumentActive() ? 'readonly'
      : b:vimrc_diff_status =~# 'Enter' ? 'armed' : 'diff'
    return phase .. ' ' .. getbufline(winbufnr(b:vimrc_diff_pair), 1)[0] .. ' → ' .. getline(1)
  endif
  return 'edit ' .. getline(1)
enddef

var previous = ''
def Tick(timer: number)
  var state = State()
  if state !=# previous
    previous = state
    writefile([state], $VIMRC_TEST_TIMELINE_KEYS, 'a')
  endif
  if filereadable($VIMRC_TEST_TIMELINE_KEYS .. '.done')
    timer_stop(timer)
    assert_equal(BUF, bufnr())
    assert_equal(['mine'], getline(1, '$'))
    assert_true(&modified)
    assert_false(g:VimrcDocumentActive())
    assert_equal(['disk'], readfile(FILE))
    assert_equal(1, tabpagenr('$'))
    assert_equal(1, winnr('$'))
    assert_equal([], popup_list())
    delete(BASE, 'rf')
    if !empty(v:errors)
      writefile(v:errors, $VIMRC_TEST_TIMELINE_KEYS, 'a')
      cquit 1
    endif
    qall!
  endif
enddef
autocmd VimEnter * ++once ++nested call timer_start(20, Tick, {repeat: -1})
