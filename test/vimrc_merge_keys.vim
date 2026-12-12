vim9script

import './keyboard.vim' as keyboard

set nomore
if empty($VIMRC_TEST_MERGE_KEYS)
  keyboard.Check('merge_keys', 'VIMRC_TEST_MERGE_KEYS', [
    ['', '^edit 1 start|<<<<<<<'],
    ['2]x', '^edit 10 '],
    ['[x', '^edit 2 '],
    [' gM', '^result 1 0 .*待定'],
    ['d', '^result 1 0 base|mine '],
    ['d', '^result 1 0 base|other '],
    ['d', '^result 1 0 mine|other '],
    ['b', '^result 1 1 .*mine|other|mid$'],
    ['B', '^result 1 1 .*other|mine|mid$'],
    ['c', '^result 1 1 .*start|base|mid$'],
    ['n', '^result 2 1 .*待定'],
    ['o', '^result 2 2 .*mid|left|end$'],
    ['x', '^result 2 1 .*待定'],
    ['T', '^result 2 2 .*mid|right|end$'],
    ['u', '^result 2 1 .*待定'],
    ["\<C-R>", '^result 2 2 .*mid|right|end$'],
    ['e', '^manual right$'],
    ["cccustom\<Esc>\<CR>", '^result 2 2 .*手工.*mid|custom|end$'],
    ['u', '^result 2 2 .*mid|right|end$'],
    ["\<C-R>", '^result 2 2 .*mid|custom|end$'],
    ['a', '^preview start|base|mid|custom|end$'],
    ["\<Esc>", '^result 2 2 .*mid|custom|end$'],
    ['[x', '^result 1 2 .*start|base|mid$'],
    ['e', '^manual base$'],
    ['q', '^result 1 2 .*start|base|mid$'],
    ['o]xa', '^preview start|mine|mid|custom|end$'],
    ["\<CR>", '^edit .*start|mine|mid|custom|end$'],
    [' su', '^edit .*start|<<<<<<<'],
    ['gg gMta', '^preview start|other|mid|<<<<<<<'],
    ["\<CR>", '^edit 4 start|other|mid|<<<<<<<'],
    [' su', '^edit .*start|<<<<<<<'],
    [' gM', '^result '],
    ['q', '^edit .*start|<<<<<<<'],
  ])
endif

const ROOT = tempname()
const FILE = ROOT .. '/file.txt'
const BEFORE = ['start', '<<<<<<< HEAD', 'mine', '||||||| common', 'base', '=======', 'other',
  '>>>>>>> other', 'mid', '<<<<<<< HEAD', 'left', '=======', 'right', '>>>>>>> other', 'end']
mkdir(ROOT .. '/.git', 'p')
writefile(BEFORE, FILE)
execute 'silent edit ' .. fnameescape(FILE)
const BUF = bufnr()
cursor(1, 1)
@/ = 'retain'

def State(): string
  var text = join(getline(1, '$'), '|')
  if &filetype ==# 'vimrcdiskdiff'
    return 'preview ' .. text
  elseif &filetype ==# 'vimrcmergeedit'
    return 'manual ' .. text
  elseif &filetype ==# 'vimrcmerge'
    var pair = join(mapnew(tabpagebuflist()[: 1], (_, b) => getbufline(b, 1)[0]), '|')
    return printf('%s %d %d %s %s', b:vimrc_merge_role, b:vimrc_merge_index, b:vimrc_merge_done, pair, text)
  endif
  return 'edit ' .. line('.') .. ' ' .. text
enddef

var previous = ''
def Tick(timer: number)
  var state = State()
  if state !=# previous
    previous = state
    writefile([state], $VIMRC_TEST_MERGE_KEYS, 'a')
    if g:VimrcMergeActive()
      assert_equal(BEFORE, getbufline(BUF, 1, '$'))
    endif
  endif
  if filereadable($VIMRC_TEST_MERGE_KEYS .. '.done')
    timer_stop(timer)
    assert_equal('', reg_recording())
    assert_equal('retain', @/)
    assert_equal(BUF, bufnr())
    assert_equal(BEFORE, getline(1, '$'))
    assert_false(&modified || g:VimrcDocumentActive())
    assert_equal(BEFORE, readfile(FILE))
    assert_equal([1, 1], [tabpagenr('$'), winnr('$')])
    delete(ROOT, 'rf')
    if !empty(v:errors)
      writefile(v:errors, $VIMRC_TEST_MERGE_KEYS, 'a')
      cquit 1
    endif
    qall!
  endif
enddef
autocmd VimEnter * ++once ++nested call timer_start(20, Tick, {repeat: -1})
