vim9script

import './keyboard.vim' as keyboard

set nomore
if empty($VIMRC_TEST_FIX_KEYS)
  keyboard.Check('fix_keys', 'VIMRC_TEST_FIX_KEYS', [
    ['', '^idle .*echo \$one|echo \$two'],
    [' lA', '^menu 1 .*已选 0/2'],
    ['f', '^menu 1 .*已选 2/2'],
    ['f', '^menu 1 .*已选 0/2'],
    ['x', '^menu 1 .*已选 1/2'],
    ['j', '^menu 2 .*已选 1/2'],
    ["\<CR>", '^diff .\+echo "\$one"|echo \$two'],
    ['q', '^menu 2 .*已选 1/2'],
    ['x', '^menu 2 .*已选 2/2'],
    ["\<CR>", '^diff .\+echo "\$one"|echo "\$two"'],
    ['a', '^armed .\+echo "\$one"|echo "\$two"'],
    ["\<CR>", '^idle .*echo "\$one"|echo "\$two"'],
    [' su', '^idle .*echo \$one|echo \$two'],
    [":VimrcProblems\<CR>", '^problems'],
    ["\<C-X>", '^menu 2 .*已选 0/2'],
    ["\<CR>", '^diff .\+echo \$one|echo "\$two"'],
    ['a', '^armed '],
    ["\<Esc>", '^diff '],
    ['q', '^menu 2 .*已选 0/2'],
    ['q', '^idle .*echo \$one|echo \$two'],
  ])
endif

const BASE = tempname()
const FILE = BASE .. '/file.sh'
const ORIGINAL = ['#!/bin/sh', 'echo $one', 'echo $two', '# saved']
mkdir(BASE .. '/.git', 'p')
mkdir(BASE .. '/autoload')
writefile(ORIGINAL, FILE)
execute 'silent edit ' .. fnameescape(FILE)
setlocal filetype=sh
setline(4, '# unsaved')
cursor(2, 6)
const BUF = bufnr()
const BEFORE = getline(1, '$')

var provider =<< trim END
  vim9script
  export def DiagnosticSnapshot(buf: number): dict<any>
    return {items: [{line: 3, column: 6, kind: 'warning', text: 'Quote this variable'}]}
  enddef
END
writefile(provider, BASE .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(BASE .. '/autoload/simplecc.vim')
var data = {comments: []}
for n in [2, 3]
  var edits = mapnew([6, 10], (_, col) => ({line: n, endLine: n, column: col,
    endColumn: col, replacement: '"'}))
  add(data.comments, {file: '-', code: 2086, line: n, column: 6, message: 'Quote this variable',
    fix: {replacements: edits}})
endfor
writefile(['#!/bin/sh', '/bin/cat >/dev/null', 'echo ' .. shellescape(json_encode(data)), 'exit 1'],
  BASE .. '/shellcheck')
setfperm(BASE .. '/shellcheck', 'rwx------')
$PATH = BASE
g:VimrcConfigureFixRequest()

def State(): string
  for id in popup_list()
    if getwinvar(id, 'vimrc_document', false)
      return 'menu ' .. line('.', id) .. ' ' .. popup_getoptions(id).title
    elseif getwinvar(id, 'vimrc_problems', false)
      return 'problems'
    endif
  endfor
  var label = &filetype ==# 'vimrcdiskdiff'
    ? (b:vimrc_diff_status =~# 'Enter' ? 'armed' : 'diff') : 'idle'
  return label .. ' ' .. mode(1) .. ' ' .. join(getline(2, 3), '|')
enddef

var previous = ''
def Tick(timer: number)
  var state = State()
  if state !=# previous
    previous = state
    if g:VimrcDocumentActive()
      assert_equal(BEFORE, getbufline(BUF, 1, '$'))
    endif
    writefile([state], $VIMRC_TEST_FIX_KEYS, 'a')
  endif
  if filereadable($VIMRC_TEST_FIX_KEYS .. '.done')
    timer_stop(timer)
    assert_equal(BUF, bufnr())
    assert_equal(BEFORE, getline(1, '$'))
    assert_true(&modified)
    assert_false(g:VimrcDocumentActive())
    assert_equal(ORIGINAL, readfile(FILE))
    assert_equal(1, tabpagenr('$'))
    assert_equal([], popup_list())
    delete(BASE, 'rf')
    if !empty(v:errors)
      writefile(v:errors, $VIMRC_TEST_FIX_KEYS, 'a')
      cquit 1
    endif
    qall!
  endif
enddef
autocmd VimEnter * ++once ++nested call timer_start(20, Tick, {repeat: -1})
