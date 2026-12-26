vim9script

set nocompatible nomore hidden
const ROOT = expand('<sfile>:p:h:h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
g:simpleline_auto_enable = 0
g:simpleline_git_enabled = 0
g:simpleline_nerdfont = 0
g:simpletabline_terminal_ui = 1
g:simpletabline_superscript_index = 0
g:simpletabline_padding = 1
g:simpletabline_key_sep = ' '
g:simpletabline_item_sep = ' '
g:simpletabline_path_mode = 'unique'
g:mapleader = ' '
command! VimrcGo echo 'navigate'
command! VimrcActions echo 'actions'
nnoremap <leader>fj <Cmd>VimrcGo<CR>
nnoremap <leader>vA <Cmd>VimrcActions<CR>
runtime plugin/simpleline.vim
simpleline#Enable()

def Labels(): string
  return simpleline#Tabline()
    ->substitute('%#[^#]*#', '', 'g')
    ->substitute('%\d*\[[^\]]*\]', '', 'g')
    ->substitute('%=', '', 'g')
    ->substitute('%%', '%', 'g')
enddef

set columns=89
edit src/cart.py
var first = bufnr()
var original = win_getid()
setline(1, ['中文', '进度 100%'])
cursor(2, 4)
vsplit tests/cart.py
var second = win_getid()
var testbuf = bufnr()
assert_match('src/cart.py + .*tests/cart.py .*导航 Space fj .*动作 Space vA', Labels())
assert_equal(!!has('statusline_click'), simpleline#Tabline() =~# 'simpleline#TablineAction')
nnoremap <buffer> <leader>fj <Nop>
assert_notmatch('导航', Labels())
assert_match('动作 Space vA', Labels())
nnoremap <buffer> <expr> <leader>fj <Cmd>VimrcGo<CR>
assert_notmatch('导航', Labels())
nunmap <buffer> <leader>fj
command! JVideTerminals echo 'hosts'
nnoremap <leader>vT <Cmd>JVideTerminals<CR>
g:can_pick_terminal = true
def g:VimrcCanPickTerminal(): bool
  return g:can_pick_terminal
enddef
set columns=130
assert_match('动作 Space vA .*终端 Space vT', Labels())
if has('statusline_click')
  assert_match('%3\[simpleline#TablineAction\]', simpleline#Tabline())
endif
nnoremap <buffer> <leader>vT <Nop>
assert_notmatch('终端', Labels())
assert_equal(0, simpleline#TablineAction({button: 'l', minwid: 3}))
nunmap <buffer> <leader>vT
g:can_pick_terminal = false
assert_notmatch('终端', Labels())
assert_equal(0, simpleline#TablineAction({button: 'l', minwid: 3}))
set columns=89
if exists('*getcellwidths')
  var cells = getcellwidths()
  try
    &columns = strwidth(Labels()) + 2
    assert_match('动作', Labels())
    setcellwidths([[0x4e00, 0x9fff, 1]])
    &columns = strwidth(Labels()) + 2
    assert_match('动作', Labels())
    setcellwidths(cells)
    assert_notmatch('动作 Space vA', Labels())
    if has('statusline_click')
      assert_match('动作', Labels())
    endif
    assert_true(strwidth(Labels()) <= &columns)
  finally
    setcellwidths(cells)
    set columns=89
  endtry
endif

# Going to an already open file preserves both views, including edits.
simpleline#BufferJump(1)
assert_equal([original, first, 2, 4, true], [win_getid(), bufnr(), line('.'), col('.'), &modified])
assert_equal(testbuf, winbufnr(second))
assert_equal(1, simpleline#TablineClick({button: 'l', minwid: testbuf}))
assert_equal([second, testbuf, first], [win_getid(), bufnr(), winbufnr(original)])
assert_equal(0, simpleline#TablineClick({button: 'm', minwid: first}))
feedkeys('a', 't')
simpleline#BufferPick()
assert_equal(original, win_getid())
assert_equal([2, 4], getcurpos()[1 : 2])
vsplit
var duplicate = win_getid()
simpleline#BufferJump(1)
assert_equal(duplicate, win_getid())
close
assert_true(win_gotoid(original))

# A left sidebar reserves its own columns only while there is room.
command! SimpleRemoteTree echo 'toggle'
command! SimpleTreeReveal echo 'reveal'
command! SimpleTreeRefresh echo 'refresh'
nnoremap <Plug>(simpleremote-tree-toggle) <Cmd>SimpleRemoteTree<CR>
nmap <leader>e <Plug>(simpleremote-tree-toggle)
set columns=130
assert_match('目录 Space e', Labels())
nnoremap <buffer> <leader>e <Nop>
assert_notmatch('目录 Space e', Labels())
nunmap <buffer> <leader>e
noautocmd topleft vnew
vertical resize 32
setlocal buftype=nofile nobuflisted filetype=simpletree
var sidebar = win_getid()
if has('statusline_click')
  assert_match('目录 收起 .*定位 .*刷新', Labels())
  assert_equal(33, strwidth(matchstr(Labels(), '^.\{-}\ze 1 src/cart.py')))
  assert_equal(0, simpleline#TreeAction({button: 'm', minwid: 3}))
  assert_equal(0, simpleline#TablineAction({button: 'l', minwid: 1, mods: 's'}))
  assert_equal(0, simpleline#TablineAction({button: 'l', minwid: 2, nclicks: 2}))
  assert_equal(sidebar, win_getid())
  assert_equal(0, simpleline#TreeAction({button: 'l', minwid: 2, mods: 's'}))
  assert_equal(0, simpleline#TreeAction({button: 'l', minwid: 5}))
  vertical resize 25
  assert_equal(26, strwidth(matchstr(Labels(), '^.\{-}\ze 1 src/cart.py')))
endif
assert_true(win_gotoid(original))
assert_match('src/cart.py', Labels())
assert_true(win_gotoid(sidebar))
close
assert_true(win_gotoid(original))
assert_notmatch('定位\|刷新', Labels())

for i in range(1, 16)
  execute 'badd 文件' .. i .. '.txt'
endfor
set columns=32
var text = Labels()
assert_match('src/cart.py +', text)
assert_notmatch('Space', text)
var hidden = str2nr(matchstr(text, '\d\+\ze›'))
assert_true(hidden > 9, text)
var omitted = getbufinfo({buflisted: 1})[-hidden].bufnr
if has('statusline_click')
  assert_match('%' .. omitted .. '\[simpleline#TablineOverflow\]', simpleline#Tabline())
endif
assert_equal(0, simpleline#TablineOverflow({button: 'm', minwid: omitted}))
assert_true(!!buflisted(omitted))
assert_equal(1, simpleline#TablineOverflow({button: 'l', minwid: omitted}))
assert_equal(omitted, bufnr())
assert_match('‹\d', Labels())
assert_true(!!getbufvar(first, '&modified'))
g:can_pick_terminal = true
for width in range(18, 125)
  &columns = width
  # The tabline is a single row across the whole terminal. strdisplaywidth()
  # would include filler for a wide glyph wrapping inside the current split.
  var labels = Labels()
  assert_true(strwidth(labels) <= width, string(width) .. ' ' .. labels)
endfor
g:simpletabline_ellipsis = '...'
assert_match('\.\.\.', Labels())
g:simpletabline_clickable = 0
assert_notmatch('simpleline#Tabline', simpleline#Tabline())
g:simpletabline_terminal_ui = 0
g:simpletabline_clickable = 1
set columns=400
assert_true(win_gotoid(original))
assert_notmatch('导航\|动作', Labels())
simpleline#BufferJump(2)
assert_equal([original, testbuf], [win_getid(), bufnr()])
if !empty(v:errors)
  writefile(v:errors, ROOT .. '/tests/terminal-tabs-errors.log')
  cquit 1
endif
qa!
