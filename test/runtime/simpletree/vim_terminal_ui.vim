vim9script

set nocompatible nomore hidden mouse=a
const RUNTIME = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
g:simpletree_daemon_path = g:jvide_daemon_path
g:simpletree_persist_width = 0
g:simpletree_state_file = tempname() .. '/state.json'
g:simpletree_terminal_ui = 1
g:simpletree_use_nerdfont = 0
g:simpletree_root_locked = 0
g:simpletree_fit_names = 1
g:simpletree_width = 32
runtime plugin/simpletree.vim

const ROOT = tempname() .. '/项目'
const SRC = ROOT .. '/src'
const CART = SRC .. '/cart.py'
const PEER = SRC .. '/checkout.py'
const LONG = SRC .. '/部署_100%_transformer_attention_test.py'
mkdir(SRC, 'p')
mkdir(ROOT .. '/tests', 'p')
for file in [CART, PEER, LONG, ROOT .. '/tests/cart.py']
  writefile(repeat(['test line'], 20), file)
endfor

# The standalone runtime has no config. Stub the project and view hooks.
g:project = ROOT
g:local = true
g:restored_views = []
def g:VimrcRestoreBufferView()
  g:restored_views->add([win_getid(), expand('%:p')])
  cursor(9, 2)
enddef

def g:VimrcLocalProjectSource(): bool
  return g:local
enddef
def g:VimrcProjectRoot(file: string, local_only: bool): string
  assert_true(local_only)
  assert_equal(expand('%:p'), file)
  return g:project
enddef

def AwaitFile(file: string)
  for i in range(200)
    if simpletree#ExternalSelectedPath() ==# file
      return
    endif
    sleep 20m
  endfor
  assert_equal(file, simpletree#ExternalSelectedPath())
enddef

def Find(text: string): number
  var row = search('\V' .. text, 'nw')
  assert_true(row > 0, 'missing ' .. text .. ' in ' .. string(getline(1, '$')))
  return row
enddef

execute 'edit ' .. fnameescape(PEER)
var peer = win_getid()
cursor(12, 3)
execute 'vsplit ' .. fnameescape(CART)
var source = win_getid()
setline(1, 'unsaved')
cursor(4, 5)
SimpleTree
var tree = win_getid()
AwaitFile(CART)
assert_equal(ROOT, simpletree#GetRoot())
assert_match('│.*cart.py', getline('.'))
assert_match('当前 src/cart.py', simpletree#StatusLine())
assert_equal('', maparg('<LeftMouse>', 'n'))
assert_equal('simpletree#DoubleClick()', maparg('<2-LeftMouse>', 'n'))
var tests = Find('tests/')
var checkout = Find('checkout.py')
cursor(checkout, 1)
assert_match('选中 src/checkout.py', simpletree#StatusLine())

# The standalone tree delegates the actual snapshot and popup to JVide.
# Select a visible file in the other editor without opening it or changing
# the target editor. A later Enter cannot open a different/stale row.
def g:VimrcShowTextPreview(path: string, lnum: number, column: number, Accept: func,
    label: string = '', browse: dict<any> = {}): number
  if index(get(g:, 'tree_unavailable', []), path) >= 0
    assert_true(get(browse, 'quiet', false))
    return 0
  endif
  if !get(browse, 'previous', 0) && exists('g:tree_popup')
    popup_close(g:tree_popup)
  endif
  g:tree_preview = [path, lnum, column, label]
  g:AcceptTreePreview = Accept
  g:tree_browse = browse
  g:tree_popup = popup_create('test', {hidden: true})
  setwinvar(g:tree_popup, 'vimrc_text_preview', 1)
  return g:tree_popup
enddef
def g:VimrcSavedBufferView(win: number, buf: number): dict<number>
  g:tree_lookup = [win, buf]
  return {lnum: 7, col: 2}
enddef

assert_match('P 预览', simpletree#StatusLine())
var before_preview = winsaveview()
var editors = winlayout()
feedkeys('P', 'xt')
assert_equal([PEER, 12, 3, '目录树'], g:tree_preview)
assert_equal(before_preview, winsaveview())
assert_equal(editors, winlayout())
assert_equal(tree, win_getid())
assert_equal(source, t:simpletree_target_winid)
assert_match('选中 src/checkout.py', simpletree#StatusLine())
assert_equal([2, 3], [g:tree_browse.at, g:tree_browse.count])
var first_popup = g:tree_popup
g:tree_browse.Move(first_popup, -1)
assert_equal([CART, 4, 5, '目录树'], g:tree_preview)
assert_equal([1, 3, first_popup], [g:tree_browse.at, g:tree_browse.count, g:tree_browse.previous])
assert_true(empty(popup_getpos(first_popup)))
assert_equal(CART, simpletree#ExternalSelectedPath())
assert_equal([4, 5], getcurpos(source)[1 : 2])
assert_equal([12, 3], getcurpos(peer)[1 : 2])
assert_equal(editors, winlayout())
g:tree_browse.Move(g:tree_popup, -1)
assert_equal([LONG, 1, 1, '目录树'], g:tree_preview)
assert_false(bufloaded(LONG))
var last_popup = g:tree_popup
g:tree_unavailable = [CART, PEER]
g:tree_browse.Move(last_popup, 1)
assert_equal([last_popup, LONG], [g:tree_popup, simpletree#ExternalSelectedPath()])
g:tree_unavailable = [CART]
g:tree_browse.Move(last_popup, 1)
assert_equal([PEER, 12, 3, '目录树'], g:tree_preview)
g:tree_unavailable = []
if has('unix') && executable('ln')
  # The same tree label can now point at a different file, even before
  # an async refresh has reflected the filesystem change in the index.
  assert_equal(0, rename(PEER, PEER .. '.bak'))
  system('ln -s ' .. shellescape(CART) .. ' ' .. shellescape(PEER))
  assert_equal(0, v:shell_error)
  g:AcceptTreePreview()
  assert_equal(tree, win_getid())
  g:tree_browse.Move(g:tree_popup, 1)
  assert_equal(PEER, simpletree#ExternalSelectedPath())
  delete(PEER)
  assert_equal(0, rename(PEER .. '.bak', PEER))
endif
def AwaitExtraRows(present: bool)
  # Refresh may briefly retain the previous subtree at the same selected
  # path. Wait for the new sibling list as well as the selected file.
  for i in range(200)
    if simpletree#ExternalSelectedPath() ==# PEER && (search('cast3', 'nw') > 0) == present
      return
    endif
    sleep 20m
  endfor
  assert_equal(present, search('cast3', 'nw') > 0)
  assert_equal(PEER, simpletree#ExternalSelectedPath())
enddef
var added = mapnew(range(4), (_, i) => SRC .. '/cast' .. i .. '.txt')
for file in added
  writefile(['new row'], file)
endfor
simpletree#Refresh()
AwaitExtraRows(true)
g:tree_browse.Move(g:tree_popup, -1)
assert_equal([added[-1], 1, 1, '目录树'], g:tree_preview)
assert_equal(7, g:tree_browse.count)
g:tree_browse.Move(g:tree_popup, 1)
assert_equal(PEER, simpletree#ExternalSelectedPath())
for file in added
  delete(file)
endfor
# Even missing files count toward the four-candidate I/O budget.
var before_missing = g:tree_popup
g:tree_browse.Move(before_missing, -1)
assert_equal([before_missing, PEER], [g:tree_popup, simpletree#ExternalSelectedPath()])
simpletree#Refresh()
AwaitExtraRows(false)
cursor(Find('部署'), 1)
g:tree_browse.Move(g:tree_popup, -1)
assert_equal(LONG, simpletree#ExternalSelectedPath(), 'stale browse callback')
g:AcceptTreePreview()
assert_equal(tree, win_getid())
feedkeys('P', 'xt')
assert_equal([LONG, 1, 1, '目录树'], g:tree_preview)
assert_false(bufloaded(LONG))
cursor(Find('cart.py'), 1)
feedkeys('P', 'xt')
assert_equal([CART, 4, 5, '目录树'], g:tree_preview)
assert_equal('unsaved', getbufline(winbufnr(source), 1)[0])
g:AcceptTreePreview()
assert_equal([source, 4, 5], [win_getid(), line('.'), col('.')])
win_gotoid(tree)
g:simpletree_keep_focus = 0
# A tab is an independent view, even if the file is open and modified.
# The tree on the first tab must not steal focus from the new one.
cursor(Find('cart.py'), 1)
feedkeys('P', 'xt')
g:AcceptTreePreview('tabedit', () => cursor(7, 3))
assert_equal([2, 2, 1], [tabpagenr('$'), tabpagenr(), winnr('$')])
assert_equal([CART, 7, 3, 'unsaved', true], [expand('%:p'), line('.'), col('.'), getline(1), &modified])
assert_equal(win_getid(), t:simpletree_target_winid)
tabclose
assert_equal(editors, winlayout())
assert_equal(tree, win_getid())
assert_equal(source, t:simpletree_target_winid)
assert_equal(CART, simpletree#ExternalSelectedPath())
assert_equal([4, 5], getcurpos(source)[1 : 2])
assert_equal([12, 3], getcurpos(peer)[1 : 2])
cursor(Find('cart.py'), 1)
feedkeys('P', 'xt')
var minheight = &winminheight
var height = &winheight
&winheight = &lines / 2
&winminheight = &winheight
g:AcceptTreePreview('split', () => cursor(6, 3))
assert_equal(tree, win_getid())
assert_equal(editors, winlayout())
assert_equal([4, 5], getcurpos(source)[1 : 2])
&winminheight = minheight
&winheight = height
feedkeys('P', 'xt')
g:AcceptTreePreview('', () => cursor(6, 3))
assert_equal(tree, win_getid())
assert_equal([6, 3], getcurpos(source)[1 : 2])
win_execute(source, 'call cursor(4, 5)')
g:simpletree_keep_focus = 1
cursor(checkout, 1)
g:simpletree_popup_preview = 0
assert_notmatch('P 预览', simpletree#StatusLine())
g:simpletree_popup_preview = 1

# Observe the rendered tree before the prompt returns.
g:previews = []
def SavePreview()
  add(g:previews, [simpletree#ExternalSelectedPath(), simpletree#StatusLine(), getmatches()])
enddef
cnoremap <buffer> <F4> <ScriptCmd>SavePreview()<CR>
var initial_view = winsaveview()
var initial_groups = getmatches()
feedkeys("/部署\<F4>\<Esc>\<Ignore>", 'xt')
assert_equal(LONG, g:previews[-1][0])
assert_match('查找 1/1', g:previews[-1][1])
assert_true(len(g:previews[-1][2]) > len(initial_groups))
assert_equal(initial_view, winsaveview())
assert_equal(initial_groups, getmatches())
assert_false(exists('#SimpleTreePrompt#CmdlineChanged'))
assert_equal('', maparg('<C-G>', 'c'))
assert_equal('', maparg('<C-T>', 'c'))
feedkeys("/.PY\<F4>\<C-G>\<F4>\<C-T>\<F4>\<CR>", 'xt')
assert_equal([LONG, CART, LONG], mapnew(g:previews[1 :], (_, item) => item[0]))
assert_equal(LONG, simpletree#ExternalSelectedPath())
feedkeys("]f", 'xt')
assert_equal(CART, simpletree#ExternalSelectedPath())
feedkeys("[f", 'xt')
assert_equal(LONG, simpletree#ExternalSelectedPath())
cursor(checkout, 1)
feedkeys("/.py\<C-U>none\<F4>\<Esc>\<Ignore>", 'xt')
assert_match('无匹配', g:previews[-1][1])
assert_equal(initial_view, winsaveview())

# Existing command-line bindings belong to the user. A clipped label can
# still match the hidden middle of its actual filename.
cnoremap <buffer> <C-T> <Nop>
vertical resize 12
feedkeys("/transformer\<F4>\<C-T>\<C-C>", 'xt')
assert_equal(LONG, g:previews[-1][0])
assert_true(strdisplaywidth(g:previews[-1][1]) <= 12)
assert_equal('<Nop>', maparg('<C-T>', 'c'))
cunmap <buffer> <C-T>
vertical resize 32
assert_equal(PEER, simpletree#ExternalSelectedPath())

# F previews visible names. Launch the full filter only on confirmation.
g:filter_events = []
augroup TreePromptTest
  autocmd!
  autocmd User SimpleTreeFilterChanged call add(g:filter_events, g:simpletree_event.query)
augroup END
feedkeys("Fcart\<F4>\<Esc>\<Ignore>", 'xt')
assert_equal(CART, g:previews[-1][0])
assert_match('过滤 1/1', g:previews[-1][1])
assert_equal(PEER, simpletree#ExternalSelectedPath())
assert_equal([], g:filter_events)
feedkeys("Fcheckout\<CR>", 'xt')
AwaitFile(PEER)
assert_equal(['checkout'], g:filter_events)
assert_notequal('', simpletree#FilterSource())
assert_equal(0, search('cart.py', 'nw'))
feedkeys('P', 'xt')
assert_equal({}, g:tree_browse, 'filtered files do not participate in browsing')
var active_filter = winsaveview()
feedkeys("F\<C-U>cart\<F4>\<Esc>\<Ignore>", 'xt')
assert_match('当前无匹配', g:previews[-1][1])
assert_equal(['checkout'], g:filter_events)
assert_equal(active_filter, winsaveview())
assert_equal('checkout', simpletree#TestGetState().filter)
feedkeys("F\<C-U>\<CR>", 'xt')
assert_equal(['checkout', ''], g:filter_events)
assert_equal('', simpletree#FilterSource())
assert_equal(PEER, simpletree#ExternalSelectedPath())
augroup TreePromptTest
  autocmd!
augroup END
g:simpletree_live_find = 0
feedkeys("/\<C-U>cart\<F4>\<CR>", 'xt')
assert_equal(CART, simpletree#ExternalSelectedPath())
assert_equal(PEER, g:previews[-1][0], 'disabled preview only moves after confirmation')
g:simpletree_live_find = 1
cursor(checkout, 1)
cunmap <buffer> <F4>

if exists('*test_setmouse')
  # Real JVide hands off to this handler after Vim's native release.
  nnoremap <silent> <LeftRelease> <LeftRelease><Cmd>call simpletree#OnDisclosure()<CR>
  var start = win_screenpos(0)
  var arrow = start[1] + match(getline(tests), '▸')
  if exists('##KeyInputPre')
    win_gotoid(source)
    test_setmouse(start[0] + tests - 1, arrow)
    feedkeys("\<LeftMouse>\<LeftRelease>", 'xt')
    assert_equal(tree, win_getid())
    assert_match('▾ tests/', getline(tests), 'first click from editor toggles directory')
    feedkeys("\<2-LeftMouse>", 'xt')
    assert_match('▾ tests/', getline(tests), 'double click toggles only once')
    feedkeys("\<LeftMouse>\<CursorHold>\<LeftRelease>", 'xt')
    assert_match('▸ tests/', getline(tests), 'holding an arrow should still toggle on release')
    feedkeys("\<LeftMouse>\<LeftRelease>", 'xt')
    assert_match('▾ tests/', getline(tests))
    test_setmouse(start[0] + tests - 1, arrow + 2)
    feedkeys("\<LeftMouse>", 'xt')
    test_setmouse(start[0] + tests - 1, arrow)
    feedkeys("\<LeftRelease>", 'xt')
    assert_match('▾ tests/', getline(tests), 'release alone does not toggle')
    # The native drag between these cells may start a Visual selection.
    if mode(1) ==# 'v'
      feedkeys("\<Esc>", 'xt')
    endif
  endif
  cursor(checkout, 1)
  test_setmouse(start[0] + checkout - 1, start[1] + winwidth(0) - 2)
  feedkeys("\<2-LeftMouse>", 'xt')
  assert_equal(tree, win_getid(), 'no action on blank area after name')
  cursor(1, 1)
  test_setmouse(start[0] + checkout - 1, start[1] + 8)
  feedkeys("\<2-LeftMouse>", 'xt')
else
  simpletree#OnEnter()
endif
assert_equal(peer, win_getid(), 'open the clicked file in its visible split')
assert_equal([12, 3], getcurpos()[1 : 2])
assert_equal('unsaved', getbufline(winbufnr(source), 1)[0])
assert_equal([4, 5], getcurpos(source)[1 : 2])
assert_equal(3, winnr('$'))
win_gotoid(tree)
AwaitFile(PEER)
assert_match('当前 src/checkout.py', simpletree#StatusLine())

# With follow off, switching splits leaves selection alone. An explicit
# reveal from either the status line or the sidebar uses the latest editor.
g:simpletree_auto_follow = 0
win_gotoid(source)
assert_equal(PEER, simpletree#ExternalSelectedPath())
SimpleTreeReveal
assert_equal(source, win_getid())
win_gotoid(tree)
AwaitFile(CART)
assert_match('当前 src/cart.py', simpletree#StatusLine())
win_gotoid(peer)
win_gotoid(tree)
assert_equal(CART, simpletree#ExternalSelectedPath())
SimpleTreeReveal
AwaitFile(PEER)
assert_match('当前 src/checkout.py', simpletree#StatusLine())
g:simpletree_auto_follow = 1

# Reusing a visible editor keeps its live view. Only an actual file
# switch in an existing editor asks JVide to restore a previous view.
assert_equal([], g:restored_views)
cursor(Find('部署'), 1)
simpletree#OnEnter()
assert_equal([[peer, LONG]], g:restored_views)
assert_equal([peer, 9, 2], [win_getid(), line('.'), col('.')])
win_gotoid(tree)
AwaitFile(LONG)
cursor(Find('checkout.py'), 1)
feedkeys('P', 'xt')
assert_equal([PEER, 7, 3, '目录树'], g:tree_preview)
assert_equal([peer, bufnr(PEER)], g:tree_lookup)
assert_equal([9, 2], getcurpos(peer)[1 : 2])
cursor(Find('部署'), 1)
simpletree#OnOpenSplit()
assert_equal(4, winnr('$'))
assert_equal([[peer, LONG]], g:restored_views)
close
win_gotoid(tree)
cursor(Find('部署'), 1)
assert_equal(LONG, simpletree#ExternalSelectedPath())
for width in [24, 20, 16, 12]
  execute 'vertical resize ' .. width
  var bar = simpletree#StatusLine()
  assert_true(strdisplaywidth(bar) <= width, bar)
  assert_match('.*\.py.* K', bar)
endfor
nnoremap <buffer> K <Nop>
assert_notmatch(' K', simpletree#StatusLine())
SimpleTreeClose
assert_false(exists('#SimpleTreeMouse#KeyInputPre'))

# A supplied root, cross-tab tree, remote projection or unrelated project
# must never be re-rooted by the terminal's default discovery.
win_gotoid(source)
execute 'SimpleTree ' .. fnameescape(SRC)
assert_equal(SRC, simpletree#GetRoot())
execute 'tabnew ' .. fnameescape(ROOT .. '/tests/cart.py')
SimpleTree
assert_equal(SRC, simpletree#GetRoot())
SimpleTreeClose
tabclose
SimpleTreeClose
win_gotoid(source)
g:simpletree_restore_last_root = 1
SimpleTree
assert_equal(SRC, simpletree#GetRoot())
SimpleTreeClose
g:simpletree_restore_last_root = 0
g:local = false
SimpleTree
assert_equal(SRC, simpletree#GetRoot())
SimpleTreeClose
g:local = true
g:project = ROOT .. '/tests'
SimpleTree
assert_equal(SRC, simpletree#GetRoot())
SimpleTreeClose
g:project = ROOT
g:simpletree_mappings = {'<2-LeftMouse>': 'mark_toggle'}
SimpleTree
assert_match('OnMarkToggle', maparg('<2-LeftMouse>', 'n'))
assert_false(exists('#SimpleTreeMouse#KeyInputPre'))
SimpleTreeClose
g:simpletree_mappings = {}
g:simpletree_terminal_ui = 0
SimpleTree
assert_equal(SRC, simpletree#GetRoot())
assert_match('OnEnter', maparg('<2-LeftMouse>', 'n'))
assert_false(exists('#SimpleTreeMouse#KeyInputPre'))
SimpleTreeClose

# After the last editor is hidden, both q and the folder toggle must
# return the same dirty buffer without inheriting the sidebar's options.
g:simpletree_terminal_ui = 1
win_gotoid(source)
only
var dirty = bufnr()
append('$', repeat(['青瓷杯清单第六百五十四行'], 160))
for action in ['q', 'toggle']
  setlocal number wrap signcolumn=yes
  var editor = win_getid()
  SimpleTree
  win_gotoid(editor)
  cursor(action ==# 'q' ? 110 : 65, 10)
  normal! zz
  var view = winsaveview()
  assert_true(view.topline > 1)
  if action ==# 'q'
    hide
  else
    # Closing an inactive editor while focused in the sidebar must read
    # the other window's cursor, not the tree cursor.
    win_gotoid(win_getid(1))
    only
  endif
  assert_equal([1, 'simpletree'], [winnr('$'), &filetype])
  if action ==# 'q'
    feedkeys('q', 'xt')
  else
    SimpleTree
  endif
  assert_equal([1, dirty, true, 'unsaved'], [winnr('$'), bufnr(), &modified, getline(1)])
  assert_equal(view, winsaveview(), 'restore the last editor view after ' .. action)
  assert_equal([false, true, true, 'yes'], [&winfixwidth, &number, &wrap, &signcolumn])
  assert_notmatch('simpletree#StatusLine', &statusline)
  assert_false(exists('#SimpleTreeMouse#KeyInputPre'))
  assert_false(exists('#SimpleTreeReturn#WinClosed'))
endfor

# The sidebar copied the editor's original 'wrap' when it opened. A later
# local change in the editor determines how to display wide lines.
var wide_editor = win_getid()
SimpleTree
win_gotoid(wide_editor)
setlocal nowrap
setline(65, repeat('青瓷杯', 200))
cursor(65, 541)
normal! zz
redraw!
var wide = winsaveview()
assert_true(wide.leftcol > 0)
hide
SimpleTreeClose
assert_false(&wrap)
assert_equal(wide, winsaveview())

# A stale view or an opt-out must leave a user-supplied position alone.
for reason in ['changed', 'disabled']
  g:jvide_terminal_views = reason !=# 'disabled'
  var editor = win_getid()
  SimpleTree
  win_gotoid(editor)
  cursor(142, 7)
  autocmd BufWinEnter <buffer> ++once call cursor(32, 4)
  hide
  if reason ==# 'changed'
    setbufline(dirty, 141, 'changed while hidden')
  endif
  SimpleTreeClose
  assert_equal([dirty, 32, 4], [bufnr(), line('.'), col('.')], reason)
endfor

if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/terminal-ui-errors.log')
  cquit 1
endif
qa!
