vim9script

set nomore
const TMP = tempname()
mkdir(TMP .. '/autoload', 'p')
execute 'set runtimepath^=' .. fnameescape(TMP)
const ROOT = g:vimrc_root

def Panel(): number
  var panels = filter(popup_list(), (_, id) => getwinvar(id, 'vimrc_go', false))
  assert_equal(1, len(panels))
  return panels[0]
enddef

def Lines(): string
  return join(getbufline(winbufnr(Panel()), 1, '$'))
enddef

enew!
file quick-open.rs
setlocal filetype=rust
setline(1, ['first', '中文 two', 'third', 'four', 'last'])
cursor(4, 2)
setreg('"', 'keep')
@/ = 'untouched'
redraw
var view = winsaveview()
var original = getline(1, '$')
var source = win_getid()
var original_buffer = bufnr()
VimrcWorkbench
feedkeys('f', 'xt')
assert_equal(source, win_getid())
assert_match('跳到行列', Lines())
feedkeys("\<Esc>", 'xt')
VimrcWorkbench
feedkeys('>', 'xt')
assert_equal(source, win_getid())
assert_true(getwinvar(popup_list()[0], 'vimrc_actions', false))
feedkeys("\<Esc>", 'xt')
VimrcWorkbench
var report = win_getid()
win_gotoid(source)
hide enew
win_gotoid(report)
feedkeys('f', 'xt')
assert_equal(report, win_getid())
assert_equal([], popup_list())
close
execute "buffer " .. original_buffer
cursor(4, 2)
redraw
view = winsaveview()
assert_equal('<Cmd>VimrcGo<CR>', maparg(g:mapleader .. 'fj', 'n'))
VimrcGoLine
assert_match('4/5', popup_getoptions(Panel()).title)
assert_match('>\s*4  four', Lines())
feedkeys("2:4\<F1>\<Esc>", 'xt')
assert_match(':2:4', popup_getoptions(Panel()).title)
feedkeys("\<Esc>", 'xt')
assert_equal(view, winsaveview())
VimrcGoLine
feedkeys("\<BS>", 'xt')
assert_match('快速导航', popup_getoptions(Panel()).title)
feedkeys("\<Esc>", 'xt')
VimrcGoLine
feedkeys("\<CR>", 'xt')
assert_equal([], popup_list())
assert_equal([4, 2], getcurpos()[1 : 2])
redraw
view = winsaveview()
feedkeys(g:mapleader .. 'fj:2:2', 'xt')
assert_match('>\s*2  中文 two', Lines())
var marks = prop_list(2, {bufnr: winbufnr(Panel()), types: ['VimrcGoTarget']})
assert_equal(1, len(marks))
assert_equal(3, marks[0].length, 'preview highlights the full UTF-8 character')
var target_props = mapnew(prop_list(2, {bufnr: winbufnr(Panel())}), (_, prop) => prop.type)
assert_true(index(target_props, 'JVidePickerCursorLine') >= 0)
assert_true(index(target_props, 'JVidePickerTitle') >= 0)
assert_match('2/5', popup_getoptions(Panel()).title)
feedkeys("\<C-G>\<End>\<C-G>", 'xt')
assert_match(':2:2', popup_getoptions(Panel()).title)
assert_equal(marks, prop_list(2, {bufnr: winbufnr(Panel()), types: ['VimrcGoTarget']}))
assert_equal(view, winsaveview(), 'preview never changes the source')
feedkeys("\<Esc>", 'xt')
assert_equal([], popup_list())
assert_equal(view, winsaveview())
VimrcGo :2:2
assert_equal([2, 1], getcurpos()[1 : 2])
feedkeys("\<C-O>", 'xt')
assert_equal([4, 2], getcurpos()[1 : 2])
VimrcAction simple_quick_open
feedkeys(":-2:4\<CR>", 'xt')
assert_equal([2, 4], getcurpos()[1 : 2])
VimrcGo :+3
assert_equal([5, 1], getcurpos()[1 : 2])
for bad in [':0', ':6', ':2:0', ':1:2:3', ':-9', ':99999999999', ':2|let g:injected=1']
  execute 'VimrcGo ' .. bad
  assert_equal([5, 1], getcurpos()[1 : 2], bad)
endfor
assert_false(exists('g:injected'))
VimrcGo
feedkeys(":0\<CR>", 'xt')
assert_match('1–5', Lines())
feedkeys("\<C-U>31\<BS>\<CR>", 'xt')
assert_equal([3, 1], getcurpos()[1 : 2])
assert_equal('untouched', @/)
assert_equal('keep', getreg('"'))
assert_equal(original, getline(1, '$'))
setline(1, repeat('远', 80) .. "e\u0301nd")
VimrcGo
feedkeys(':1:242', 'xt')
assert_match("…远*e\u0301nd", Lines())
marks = prop_list(1, {bufnr: winbufnr(Panel()), types: ['VimrcGoTarget']})
assert_equal(1, len(marks))
assert_equal(3, marks[0].length, 'combining mark stays with its base')
feedkeys("\<Esc>", 'xt')

# The : preview owns pointer and keyboard navigation until Enter. Keep a
# byte column even on short intervening lines and do not move the source.
var origin = winsaveview()
var history = getjumplist()
VimrcGo
feedkeys(":-2:4\<Down>", 'xt')
assert_match('>\s*2  中文 two', Lines())
assert_match(':2:4', popup_getoptions(Panel()).title)
feedkeys("\<PageDown>\<End>", 'xt')
assert_match('>\s*5  last', Lines())
feedkeys("\<PageUp>\<Home>", 'xt')
assert_match(':1:4', popup_getoptions(Panel()).title)
feedkeys("\<C-U>\<BS>", 'xt')
assert_match('快速导航', popup_getoptions(Panel()).title)
assert_match('跳到行列', Lines())
feedkeys("\<End>", 'xt')
var current = line('.', Panel())
var title = popup_getoptions(Panel()).title
assert_match(printf('%d/%d', current, current), title)
feedkeys("\<F1>\<Home>", 'xt')
assert_match('按键', popup_getoptions(Panel()).title)
assert_equal(1, len(popup_list()))
feedkeys("\<Esc>", 'xt')
assert_equal(current, line('.', Panel()))
assert_equal(title, popup_getoptions(Panel()).title)
feedkeys("\<End>\<Home>\<Esc>", 'xt')
assert_equal(origin, winsaveview())
assert_equal(history, getjumplist())
assert_equal('keep', getreg('"'))
assert_equal('untouched', @/)

VimrcGo
feedkeys(':2', 'xt')
setline(1, 'changed')
feedkeys("\<CR>", 'xt')
assert_equal([], popup_list())
assert_equal(3, line('.'))
VimrcGo
feedkeys('>', 'xt')
assert_true(getwinvar(popup_list()[0], 'vimrc_actions', false))
feedkeys("\<Esc>", 'xt')

# Providers receive plain arguments, even if a grep pattern contains Ex syntax.
for [provider, functions] in items({
    simplefinder: ['Files', 'IGrep', 'Buffers', 'RecentFiles', 'Symbols', 'Changes', 'Related', 'Windows'],
    simplegit: ['GrepChanged', 'PickLog', 'PickDiff'], simpletreesitter: ['PickSymbol'], simplewhichkey: ['Search'], simplecc: ['WorkspaceSymbolLive']})
  var fixture = ['vim9script']
  for name in functions
    extend(fixture, ['export def ' .. name .. '(query: string)',
      "  g:called = ['" .. name .. "', query]", 'enddef'])
  endfor
  if provider ==# 'simplefinder'
    extend(fixture, ['export def QuickfixList(location: bool, query: string)',
      "  g:called = ['QuickfixList', location, query]", 'enddef'])
  elseif provider ==# 'simplecc'
    extend(fixture, ['export def WorkbenchSupports(name: string): bool',
      "  return name ==# 'workspace_symbol' && get(g:, 'supports_symbols', false)", 'enddef'])
  endif
  var path = TMP .. '/autoload/' .. provider .. '.vim'
  writefile(fixture, path)
  execute 'source ' .. fnameescape(path)
endfor
g:simpletreesitter_auto_enable_filetypes = ['rust']
command! SimpleFinderFiles g:called = ['Files', '']
command! SimpleFinderIGrep g:called = ['IGrep', '']
command! SimpleFinderBuffers g:called = ['Buffers', '']
command! SimpleFinderRecent g:called = ['RecentFiles', '']
command! SimpleFinderWindows g:called = ['Windows', '']
command! SimpleFinderRelated g:called = ['Related', '']
command! SimpleFinderChanges g:called = ['Changes', '']
command! SimpleFinderSymbols g:called = ['Symbols', '']
command! SimpleCCWorkspaceSymbolLive g:called = ['WorkspaceSymbolLive', '']
command! TsHlPickSymbol g:called = ['PickSymbol', '']
command! SimpleWhichKeySearch g:called = ['Search', '']
g:simplefinder_initial_query = 1
g:simplecc_workspace_symbol_live_query = 1

# The older hook must not claim any new prefixes even when their providers
# are installed. The new hook uses the same data-only calls as :VimrcGo.
def CheckExtended(prefix: string, provider: string, action: string)
  var text = "中文\\foo '\"|let g:injected=1  "
  var args: list<any> = [provider]
  if prefix ==# '&'
    add(args, false)
  endif
  g:called = []
  assert_false(g:VimrcWorkbenchQuery(prefix .. text))
  assert_equal([], g:called)
  assert_true(g:VimrcWorkbenchQueryV2(prefix .. '  ' .. text), provider)
  assert_equal(args + [text], g:called)
  assert_false(exists('g:injected'))
  assert_true(g:VimrcWorkbenchQueryV2(prefix))
  assert_equal(args + [''], g:called)
  g:vimrc_workbench_disabled_actions = [action]
  g:called = []
  assert_false(g:VimrcWorkbenchQueryV2(prefix .. text))
  assert_equal([], g:called)
  unlet g:vimrc_workbench_disabled_actions
enddef

# The report offers the same views as a native picker. The row under Enter
# is a catalog ID, and needs a second, explicit choice before it can run.
g:called = []
VimrcWorkbench
assert_match('[~] Windows', getline(2))
cursor(1, 1)
feedkeys("\<CR>", 'xt')
assert_true(get(b:, 'vimrc_workbench_report', false))
assert_true(search('^  simple_files ', 'W') > 0)
feedkeys("\<CR>", 'xt')
assert_equal(source, win_getid())
assert_equal([], g:called)
assert_true(getwinvar(popup_list()[0], 'vimrc_actions', false))
feedkeys("\<CR>", 'xt')
assert_equal(['Files', ''], g:called)
VimrcWorkbench
feedkeys('~', 'xt')
assert_equal(source, win_getid())
assert_equal(['Windows', ''], g:called)
g:called = []
VimrcWorkbench
var stale_report = win_getid()
win_execute(source, 'call cursor(1, 1)')
feedkeys('~', 'xt')
assert_equal(stale_report, win_getid())
assert_equal([], g:called)
close
VimrcWorkbench
g:vimrc_workbench_disabled_actions = ['simple_finder_windows']
feedkeys('~', 'xt')
assert_equal([], g:called)
assert_equal(source, win_getid())
VimrcWorkbench
assert_notmatch('[~] Windows', getline(2))
close
unlet g:vimrc_workbench_disabled_actions

VimrcGo
feedkeys('中', 'xt')
assert_equal(['Files', '中'], g:called)
VimrcGo
feedkeys("\<CR>", 'xt')
assert_equal(['Files', ''], g:called)
VimrcGo ~测试|let g:injected=1
assert_equal(['Windows', '测试|let g:injected=1'], g:called)
VimrcGo ~/配置文件
assert_equal(['Files', '~/配置文件'], g:called)
VimrcGo ~user/src/test.c
assert_equal(['Files', '~user/src/test.c'], g:called)
VimrcGo /tmp/汉 字:3:4
assert_equal(['Files', '/tmp/汉 字:3:4'], g:called)
VimrcGo ! 项目|let g:injected=1
assert_equal(['IGrep', '项目|let g:injected=1'], g:called)
assert_false(exists('g:injected'))
# Changed-file queries are data and only available in a Git worktree.
command! SimpleGitPickDiff g:called = ['PickDiff', '']
command! SimpleGitPickLog g:called = ['PickLog', '']
command! SimpleGitGrepChanged g:called = ['GrepChanged', '']
var before_git = bufnr()
mkdir(TMP .. '/.git', 'p')
writefile(['fn main() {}'], TMP .. '/hello.rs')
execute 'hide edit ' .. fnameescape(TMP .. '/hello.rs')
setlocal filetype=rust
VimrcGo *测试|let g:injected=1
assert_equal(['Related', '测试|let g:injected=1'], g:called)
assert_true(g:VimrcWorkbenchQuery('*单测'))
assert_equal(['Related', '单测'], g:called)
g:simplefinder_pick_validate = 1
CheckExtended(']', 'PickDiff', 'simple_git_pick_diff')
CheckExtended('$', 'PickLog', 'simple_git_pick_log')
CheckExtended('+', 'GrepChanged', 'simple_git_grep_changed')
VimrcGo ]release|let g:injected=1
assert_equal(['PickDiff', 'release|let g:injected=1'], g:called)
assert_false(exists('g:injected'))
VimrcGo $修复|let g:injected=1
assert_equal(['PickLog', '修复|let g:injected=1'], g:called)
g:simpleremote_status = 'connecting project'
assert_equal([], g:VimrcWorkbenchCapabilities(['simple_finder_related', 'simple_finder_windows', 'simple_git_pick_log', 'simple_git_pick_diff']))
assert_false(g:VimrcWorkbenchQuery('*测试'))
assert_false(g:VimrcWorkbenchQuery('~main'))
assert_false(g:VimrcWorkbenchQueryV2(']main'))
assert_false(g:VimrcWorkbenchQueryV2('$commit'))
assert_false(g:VimrcWorkbenchQueryV2('+TODO'))
unlet g:simpleremote_status
VimrcGo ,刚编辑|let g:injected=1
assert_equal(['Changes', '刚编辑|let g:injected=1'], g:called)
VimrcGo +TODO|let g:injected=1
assert_equal(['GrepChanged', 'TODO|let g:injected=1'], g:called)
assert_false(exists('g:injected'))
execute 'buffer ' .. before_git
command! SimpleFinderQuickfix g:called = ['QuickfixList', false, '']
assert_false(g:VimrcWorkbenchQueryV2('&hello'))
VimrcGo
assert_notmatch('快速修复列表', Lines())
feedkeys("\<Esc>", 'xt')
setqflist([{bufnr: bufnr(), lnum: 1, text: 'hello'}])
CheckExtended('&', 'QuickfixList', 'simple_finder_quickfix')
CheckExtended("'", 'RecentFiles', 'simple_recent')
CheckExtended('?', 'Search', 'simple_key_search')
g:simplefinder_initial_query = 0
assert_false(g:VimrcWorkbenchQueryV2("'recent"))
g:simplefinder_initial_query = 1
g:simplewhichkey_enable = 0
assert_false(g:VimrcWorkbenchQueryV2('?paste'))
g:simplewhichkey_enable = 1
assert_equal([], g:called)
VimrcGo ./[literal
assert_equal(['Files', './[literal'], g:called)
assert_false(g:VimrcWorkbenchQueryV2('[test'))
VimrcGo ./?literal
assert_equal(['Files', './?literal'], g:called)
VimrcGo &关键字 | let g:injected=1
assert_equal(['QuickfixList', false, '关键字 | let g:injected=1'], g:called)
assert_false(exists('g:injected'))
VimrcGo
feedkeys('&', 'xt')
assert_equal(['QuickfixList', false, ''], g:called)
VimrcGo ~/开发
assert_equal(['Files', '~/开发'], g:called)
VimrcGo %buf
assert_equal(['Buffers', 'buf'], g:called)
VimrcGo 'recent file
assert_equal(['RecentFiles', 'recent file'], g:called)
VimrcGo ? paste
assert_equal(['Search', 'paste'], g:called)
VimrcGo @函数
assert_equal(['PickSymbol', '函数'], g:called)
VimrcGo #类
assert_equal(['Symbols', '类'], g:called)
assert_true(g:VimrcWorkbenchQuery('# 类'))
assert_equal(['Symbols', '类'], g:called)
g:supports_symbols = true
VimrcGo #类
assert_equal(['WorkspaceSymbolLive', '类'], g:called)

# Native queries are literal data. A picker must never fall back to files
# when Vim or its current provider has opted out since the last snapshot.
var literal = "中文\\foo '\"|let g:injected=1  "
for [prefix, provider] in items({'@': 'PickSymbol', '#': 'WorkspaceSymbolLive',
    '!': 'IGrep', '~': 'Windows', '%': 'Buffers', ',': 'Changes'})
  assert_true(g:VimrcWorkbenchQuery(prefix .. '  ' .. literal), provider)
  assert_equal([provider, literal], g:called)
  assert_true(g:VimrcWorkbenchQuery(prefix))
  assert_equal([provider, ''], g:called)
  assert_true(g:VimrcWorkbenchQueryV2(prefix .. literal))
  assert_equal([provider, literal], g:called)
endfor
assert_false(exists('g:injected'))
assert_true(g:VimrcWorkbenchQuery('! !foo'))
assert_equal(['IGrep', '!foo'], g:called)
g:vimrc_workbench_disabled_actions = ['simple_peek_text']
assert_true(g:VimrcWorkbenchQuery('!!foo'))
assert_equal(['IGrep', '!foo'], g:called)
unlet g:vimrc_workbench_disabled_actions
assert_true(g:VimrcWorkbenchQuery('!' .. repeat('😀', 255)))
assert_equal(['IGrep', repeat('😀', 255)], g:called)
assert_true(g:VimrcWorkbenchQueryV2('?' .. repeat('😀', 255)))
assert_equal(['Search', repeat('😀', 255)], g:called)
g:called = []
for bad in ['', 'file', './@name', './?literal', ':2', '>act', '~/path', '~name/path',
    "?\nwrite", "'\t", '&' .. repeat('中', 256),
    "!\nwrite", "!\t", "!\r", "!\x7f", "!\u0085", '@' .. repeat('中', 256)]
  assert_false(g:VimrcWorkbenchQuery(bad), string(bad))
  assert_false(g:VimrcWorkbenchQueryV2(bad), string(bad))
endfor
for id in ['simple_quick_open', 'simple_grep']
  g:vimrc_workbench_disabled_actions = [id]
  assert_false(g:VimrcWorkbenchQuery('!foo'))
  assert_false(g:VimrcWorkbenchQueryV2('!foo'))
endfor
unlet g:vimrc_workbench_disabled_actions
g:vimrc_workbench_enable = 0
assert_false(g:VimrcWorkbenchQuery('!foo'))
assert_false(g:VimrcWorkbenchQueryV2('?paste'))
unlet g:vimrc_workbench_enable
assert_equal([], g:called)
assert_true(g:VimrcWorkbenchQuery('#类'))
VimrcGo
g:vimrc_workbench_disabled_actions = ['simple_grep']
feedkeys('!', 'xt')
assert_equal(['WorkspaceSymbolLive', '类'], g:called)
assert_equal([], popup_list())
VimrcGo
assert_notmatch('项目全文搜索', Lines())
nnoremap <leader>fj <Nop>
execute 'source ' .. fnameescape(ROOT .. '/.vimrc')
assert_equal([], popup_list(), 'reload closes old filters')
assert_equal('<Nop>', maparg(g:mapleader .. 'fj', 'n'))
delete(TMP, 'rf')

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
