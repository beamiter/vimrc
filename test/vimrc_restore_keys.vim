vim9script

import './keyboard.vim' as keyboard

set nomore
if empty($VIMRC_TEST_RESTORE_KEYS)
  keyboard.Check('restore_keys', 'VIMRC_TEST_RESTORE_KEYS', [
    ['', '^edit 1 A|mid|B|end|C'],
    [' gIqj', '^edit 2 A|mid|B|end|C'],
    [' gB', '^diff 1 all a|mid|b|end|c'],
    ['x', '^diff 1 1/3 '],
    [']h', '^diff 3 1/3 '],
    ['x', '^diff 3 2/3 '],
    ['a', '^armed 1 .*a|mid|b|end|C'],
    ["\<Esc>", '^diff 3 2/3 a|mid|b|end|c'],
    ['X', '^diff 3 3/3 '],
    ['X', '^diff 3 0/3 '],
    ['[h', '^diff 1 0/3 '],
    ['Vjjx', '^diff 1 2/3 '],
    ['a', '^armed 1 .*a|mid|b|end|C'],
    ["\<CR>", '^edit .*a|mid|b|end|C'],
    [' su', '^edit .*A|mid|B|end|C'],
    ['3GV gI', '^diff 3 1/3 '],
    ['a', '^armed 3 .*A|mid|b|end|C'],
    ["\<CR>", '^edit .*A|mid|b|end|C'],
    [' su', '^edit .*A|mid|B|end|C'],
    ['5GV fH', '^diff 5 1/3 '],
    ['a', '^armed 5 .*A|mid|B|end|c'],
    ['q', '^edit .*A|mid|B|end|C'],
  ])
endif

const BASE = tempname()
const FILE = BASE .. '/file.txt'
const ORIGINAL = ['a', 'mid', 'b', 'end', 'c']
const MINE = ['A', 'mid', 'B', 'end', 'C']
mkdir(BASE)
writefile(ORIGINAL, FILE)
unlet! $GIT_DIR $GIT_WORK_TREE $GIT_INDEX_FILE $GIT_COMMON_DIR $GIT_OBJECT_DIRECTORY $GIT_ALTERNATE_OBJECT_DIRECTORIES
$GIT_CONFIG_NOSYSTEM = '1'
$GIT_CONFIG_GLOBAL = '/dev/null'
for args in ['init -q', 'add .', 'commit -qm base']
  var out = system('git -c user.name=Tester -c user.email=test@example.invalid '
    .. '-c core.hooksPath=/dev/null -c commit.gpgSign=false -C ' .. shellescape(BASE) .. ' ' .. args)
  assert_equal(0, v:shell_error, out)
endfor
const INDEX = readblob(BASE .. '/.git/index')
execute 'silent edit ' .. fnameescape(FILE)
const BUF = bufnr()
setline(1, MINE)
&l:undolevels = &l:undolevels
cursor(1, 1)

def State(): string
  var text = join(getline(1, '$'), '|')
  if &filetype ==# 'vimrcdiskdiff'
    var phase = b:vimrc_diff_status =~# 'Enter' ? 'armed' : 'diff'
    var picked = matchstr(b:vimrc_diff_status, '已选 \zs\d\+/\d\+')
    return printf('%s %d %s %s', phase, line('.'), empty(picked) ? 'all' : picked, text)
  endif
  if !empty(popup_list())
    return 'waiting'
  endif
  return 'edit ' .. line('.') .. ' ' .. text
enddef

var previous = ''
def Tick(timer: number)
  var state = State()
  if state !=# previous
    previous = state
    writefile([state], $VIMRC_TEST_RESTORE_KEYS, 'a')
    if g:VimrcDocumentActive()
      assert_equal(MINE, getbufline(BUF, 1, '$'))
    endif
  endif
  if filereadable($VIMRC_TEST_RESTORE_KEYS .. '.done')
    timer_stop(timer)
    assert_equal('', reg_recording())
    assert_equal(BUF, bufnr())
    assert_equal(MINE, getline(1, '$'))
    assert_true(&modified)
    assert_false(g:VimrcDocumentActive())
    assert_equal(ORIGINAL, readfile(FILE))
    assert_equal(INDEX, readblob(BASE .. '/.git/index'))
    assert_equal([1, 1], [tabpagenr('$'), winnr('$')])
    assert_equal([], popup_list())
    delete(BASE, 'rf')
    if !empty(v:errors)
      writefile(v:errors, $VIMRC_TEST_RESTORE_KEYS, 'a')
      cquit 1
    endif
    qall!
  endif
enddef
autocmd VimEnter * ++once ++nested call timer_start(20, Tick, {repeat: -1})
