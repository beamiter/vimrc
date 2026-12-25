" Five-host terminal statusline, independent of the IDE and global palette.
set nocompatible nomore encoding=utf-8
let s:root = fnamemodify(expand('<sfile>'), ':p:h:h:h')
execute 'set runtimepath^=' . fnameescape(s:root)
let g:simpleline_terminal_ui = 1
let g:simpleline_nerdfont = 0
let g:simpleline_git_enabled = 0
let g:simpleline_auto_enable = 0
let g:simpleline_show_view = 1
let g:simpleline_tabline = 0
runtime plugin/simpleline.vim
call simpleline#Enable()

" A wide layout keeps its providers. Reserve the filename and coordinates
" even with a long branch, remote identity or multi-byte task label.
set columns=160 laststatus=3
setlocal filetype=python
let g:simpleremote_workspace = {'root': '/work'}
let b:vimrc_remote = {'path': '/work/src/价%{1}.py'}
let g:simpleremote_status = 'ssh:主机:50%@18ms'
let g:simplecc_status = repeat('后台', 80)
let b:coc_diagnostic_info = {'error': 2}
let s:line = simpleline#ActiveStatusline()
call assert_match('ssh:主机:50%%@18ms', s:line)
call assert_match('E:2 .*%<src/价%%{1}.py.*python | utf-8 | unix.*%l:%c %p%%', s:line)
call assert_notmatch('后台', s:line)
set columns=50 ambiwidth=double
let g:simpleremote_status = 'ssh:主机:' . repeat('远端', 200)
let s:line = simpleline#ActiveStatusline()
call assert_match('ssh:主机:.*\~ .*%<src/价%%{1}.py', s:line)
call assert_notmatch(repeat('远端', 5), s:line)
let g:simpleline_show_position = 0
call assert_notmatch('%l:%c', simpleline#ActiveStatusline())
call assert_notmatch('%l:%c', simpleline#InactiveStatusline())
let g:simpleline_show_position = 1

" Neither a custom layout nor an explicit opt-out takes the fitted path.
set columns=24 ambiwidth=single
let g:simpleline_sections_compact = {'left': ['mode'], 'right': ['position']}
call assert_match('# COMMAND .*%l:%c %p%%', simpleline#ActiveStatusline())
let g:simpleline_sections_filetype = {'python': {'left': [], 'right': []}}
call assert_equal('%=', simpleline#ActiveStatusline())
unlet g:simpleline_sections_filetype g:simpleline_sections_compact
let g:simpleline_terminal_ui = 0
call assert_match('# COMMAND .*%l:%c %p%%', simpleline#ActiveStatusline())
let g:simpleline_terminal_ui = 1
let g:simpleline_nerdfont = 1
call simpleline#Reload()
call assert_match(nr2char(0xe0b0), simpleline#ActiveStatusline())

" Ex mode always reports COMMAND, even inside :normal. Read the actual
" status row of an interactive Vim for mode, truncation and selection tests.
function! s:Check(keys, pattern) abort
  if a:keys !=# ''
    call term_sendkeys(s:tty, a:keys)
  endif
  let start = reltime()
  while reltimefloat(reltime(start)) < 3.0
    call term_wait(s:tty, 15)
    let row = term_getline(s:tty, 17)
    if row =~# a:pattern
      return
    endif
  endwhile
  call assert_match(a:pattern, row)
endfunction

if has('terminal')
  let s:init = tempname()
  call writefile(['set nocompatible encoding=utf-8 noswapfile nomore t_u7= t_RV= t_RF= t_RB=',
        \ 'set runtimepath^=' . fnameescape(s:root),
        \ 'let g:simpleline_git_enabled = 0', 'let g:simpleline_nerdfont = 0',
        \ 'let g:simpleline_terminal_ui = 1', 'let g:simpleline_show_view = 1',
        \ 'let g:simpleline_tabline = 0', 'runtime plugin/simpleline.vim',
        \ 'call simpleline#Enable()', 'file 商品明细.py',
        \ 'call setline(1, ["中文语言", "第二行", "abc"])',
        \ 'rightbelow vnew other.py', 'call setline(1, "peer")', 'setlocal nomodified',
        \ 'wincmd h'], s:init)
  let s:tty = term_start([v:progpath, '-Nu', 'NONE', '-n', '-i', 'NONE', '-S', s:init],
        \ {'hidden': 1, 'term_rows': 18, 'term_cols': 128})
  try
    call s:Check('', 'NORMAL  W1  商品明细.py \[+\].*1:1 .*W2  other.py .*1:1')
    call s:Check('v2l', 'VISUAL  3 chars .*1:7')
    call s:Check('j', 'VISUAL  2 lines')
    call s:Check('V', 'V-LINE  2 lines')
    call s:Check("\<Esc>gg0\<C-V>2l", 'V-BLOCK  1x6')
    call s:Check('$2j', 'V-BLOCK  3xEOL')
    call s:Check("\<Esc>:set selection=exclusive\<CR>gg0\<C-V>2l", 'V-BLOCK  1x4 .*1:7')
    call s:Check('o', 'V-BLOCK  1x4 .*1:1 ')
    " Vim excludes the bottom right endpoint, but includes the top right.
    " Swapping the active end with o keeps the same rectangle selected.
    call s:Check('j', 'V-BLOCK  2x6 .*2:1 ')
    call s:Check('o', 'V-BLOCK  2x6 .*1:7 ')
    call s:Check("\<Esc>gg0\<C-V>j2l", 'V-BLOCK  2x4 .*2:7 ')
    call s:Check('o', 'V-BLOCK  2x4 .*1:1 ')
    call s:Check("\<Esc>:vertical resize 24\<CR>gg0i文", '^ I 商品明细.py+ .*1:4 .*other.py')
    call s:Check("\<Esc>\<C-W>l", '商品明细.py \[+\].*NORMAL  W2  other.py')
    call s:Check(":set nowrap\<CR>:call setline(1, repeat('文', 10000))\<CR>0v$", 'VISUAL  1 line ')
    call s:Check("\<C-V>", 'V-BLOCK  1 line ')
  finally
    execute 'bwipeout! ' . s:tty
    call delete(s:init)
  endtry
endif
if !empty(v:errors)
  call writefile(v:errors, s:root . '/tests/terminal-status-errors.log')
  cquit 1
endif
qa!
