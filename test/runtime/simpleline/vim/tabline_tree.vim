set nocompatible nomore hidden
let s:root = fnamemodify(expand('<sfile>'), ':p:h:h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simpleline_auto_enable = 0
let g:simpleline_git_enabled = 0
let g:simpleline_nerdfont = 0
let g:simpletabline_superscript_index = 0
let g:simpletabline_padding = 1
let g:simpletabline_key_sep = ' '
let g:simpletabline_item_sep = ' '
runtime plugin/simpleline.vim
call simpleline#Enable()

for s:mode in ['dark', 'light']
  let g:spacemacs_theme_mode = s:mode
  colorscheme spacemacs
  for s:kind in ['gui', 'cterm']
    for s:group in ['CursorLine', 'TabLine', 'SimpleTablineInactive', 'SimpleTreeActiveFile']
      call assert_equal('', synIDattr(synIDtrans(hlID(s:group)), 'underline', s:kind), s:group)
    endfor
    let s:row = synIDattr(hlID('CursorLine'), 'bg', s:kind)
    call assert_notequal('', s:row)
    for s:group in ['CursorLineNr', 'CursorLineSign', 'CursorLineFold']
      call assert_equal(s:row, synIDattr(hlID(s:group), 'bg', s:kind), s:group)
    endfor
    call assert_notequal('', synIDattr(hlID('SimpleTreeActiveFile'), 'fg', s:kind))
    call assert_notequal(synIDattr(hlID('TabLine'), 'bg', s:kind),
          \ synIDattr(hlID('SimpleTablineActive'), 'bg', s:kind))
    call assert_equal(synIDattr(hlID('TabLineSel'), 'fg', s:kind),
          \ synIDattr(hlID('SimpleTablineActive'), 'fg', s:kind))
  endfor
endfor
let g:simpletabline_cyan_gui = '#bbccee'
let g:simpletabline_cyan_cterm = '32'
colorscheme spacemacs
call assert_equal('#bbccee', synIDattr(hlID('SimpleTablineActive'), 'fg#', 'gui'))
call assert_equal('32', synIDattr(hlID('SimpleTablineActive'), 'fg', 'cterm'))

edit alpha.txt
let s:a = bufnr()
vsplit beta.txt
let s:editor = win_getid()
let s:b = bufnr()
edit gamma.txt
let s:c = bufnr()
set columns=100
let s:wide = simpleline#Tabline()
call assert_match('SimpleTablineIndexActive#3 %#SimpleTablineActive#gamma.txt ', s:wide)
call assert_match('%#SimpleTablineFill#%=$', s:wide)
let g:simpletabline_padding = 0
call assert_notequal(s:wide, simpleline#Tabline())
let g:simpletabline_padding = 1

" SimpleTree opens its split without WinEnter or BufEnter.
noautocmd topleft vnew
setlocal buftype=nofile nobuflisted filetype=simpletree
let s:tree = win_getid()
let s:sidebar = bufnr()
call assert_equal(s:wide, simpleline#Tabline())
set columns=23
let s:narrow = simpleline#Tabline()
call assert_match('SimpleTablineIndexActive#1 %#SimpleTablineActive#gamma.txt ', s:narrow)
call assert_notmatch('alpha.txt\|beta.txt', s:narrow)
call simpleline#BufferJump(1)
call assert_equal([s:editor, s:c], [win_getid(), bufnr()])
set columns=100
call win_gotoid(s:tree)
call assert_equal(1, simpleline#TablineClick({'button':'l','minwid':s:b}))
call assert_equal([s:editor, s:b], [win_getid(), bufnr()])
call win_gotoid(s:tree)
call assert_match('SimpleTablineActive#beta.txt ', simpleline#Tabline())
call feedkeys('a', 't')
call simpleline#BufferPick()
call assert_equal([s:editor, s:a], [win_getid(), bufnr()])
call assert_equal(s:sidebar, winbufnr(s:tree))

" Custom hint sets can be shorter than the set of labels that fit.
" Paging must never switch files until the final key, even from the tree.
let g:simpletabline_pick_chars = 'xz'
badd delta.txt
badd epsilon.txt
call win_gotoid(s:tree)
let s:origin = [win_getid(), bufnr(), getcurpos(), &showtabline]
call feedkeys("\<Tab>\<Right>\<Left>\<Esc>", 't')
call simpleline#BufferPick()
call assert_equal(s:origin, [win_getid(), bufnr(), getcurpos(), &showtabline])
call feedkeys("\<Tab>x", 't')
call simpleline#BufferPick()
call assert_equal([s:editor, s:c], [win_getid(), bufnr()])
execute 'buffer ' .. s:a
call feedkeys("\<S-Tab>z", 't')
call simpleline#BufferPick()
call assert_equal('epsilon.txt', expand('%:t'), 'page back from the start wraps to the last buffer')
call feedkeys("\<Right>x", 't')
call simpleline#BufferPick()
call assert_equal(s:a, bufnr(), 'next page from the end wraps to the first buffer')
call assert_equal(s:sidebar, winbufnr(s:tree))
call assert_notmatch('SimpleTablinePickHint', simpleline#Tabline())

if !empty(v:errors)
  call writefile(v:errors, s:root .. '/tests/tabline-tree-errors.log')
  cquit 1
endif
qa!
