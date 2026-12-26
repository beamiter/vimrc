vim9script

set nomore hidden
const BASE = tempname()
const ROOT = BASE .. '/项目 [one]'
const SOURCE = ROOT .. '/main.py'
const FIRST = ROOT .. '/lib/甲 file.py'
const SECOND = ROOT .. '/lib/second.py'
mkdir(BASE .. '/autoload/simplecc', 'p')
mkdir(ROOT .. '/.git', 'p')
mkdir(ROOT .. '/lib', 'p')
writefile(['# source', 'test()'], SOURCE)
writefile(['# on disk', '😀拼test()', 'tail'], FIRST)
writefile(['def test():', '    return 7'], SECOND)
execute 'edit ' .. fnameescape(FIRST)
const TARGET = bufnr()
setline(1, '# unsaved')
execute 'edit ' .. fnameescape(SOURCE)
setlocal filetype=python
setline(1, '# unsaved source')
cursor(2, 1)
const BUF = bufnr()
const WIN = win_getid()
const LOC1 = {uri: FIRST, line: 1, character: 3, end_line: 1, end_character: 7}
const LOC2 = {uri: SECOND, line: 0, character: 4, end_line: 0, end_character: 8}
setqflist([{bufnr: BUF, lnum: 2, text: 'search history'}])
setloclist(0, [{bufnr: TARGET, lnum: 1, text: 'compiler'}])
const QF = getqflist({changedtick: 0, id: 0})
const LOC = getloclist(0, {changedtick: 0, id: 0})
@/ = 'preserved'
setreg('"', 'intact')
redraw
const VIEW = winsaveview()
const HISTORY = getjumplist()

def Popup(name: string = 'vimrc_peek'): number
  var ids = filter(popup_list(), (_, id) => getwinvar(id, name, false))
  assert_equal(1, len(ids), name)
  return get(ids, 0, 0)
enddef

def Lines(): list<string>
  return getbufline(winbufnr(Popup()), 1, '$')
enddef

def Details(): string
  return join(Lines(), "\n")
enddef

def Locations(): list<string>
  var rows = filter(Lines(), (_, text) => text =~# '^[› ] .*:\d\+:\d\+\s*$')
  return mapnew(rows, (_, row) => trim(strcharpart(row, 2)))
enddef

def Reply(event: dict<any>, n: number = -1)
  var request = remove(g:requests, n)
  call(request.cb, [extend({id: request.id, type: request.kind}, event)])
enddef

def Intact()
  assert_equal(WIN, win_getid())
  assert_equal(BUF, bufnr())
  assert_true(&modified)
  assert_equal(QF, getqflist({changedtick: 0, id: 0}))
  assert_equal(LOC, getloclist(0, {changedtick: 0, id: 0}))
  assert_equal('preserved', @/)
  assert_equal('intact', getreg('"'))
  assert_equal(['# source', 'test()'], readfile(SOURCE))
enddef

assert_match('SimpleCC', execute('VimrcPeek'))
assert_equal('<Cmd>VimrcPeek definition<CR>', maparg(g:mapleader .. 'lv', 'n'))
assert_equal('<Cmd>VimrcPeek references<CR>', maparg(g:mapleader .. 'lV', 'n'))
assert_match('可预览', execute('VimrcPeek unknown'))
assert_equal(['typeDefinition'], getcompletion('VimrcPeek t', 'cmdline'))
assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), 'simple_peek_definition'))
var provider =<< trim END
  vim9script
  export def WorkbenchSupports(feature: string): bool
    return true
  enddef
  export def PathToUri(path: string): string
    return 'file://' .. path
  enddef
  export def UriToPath(uri: string): string
    return strpart(uri, 7)
  enddef
END
var core =<< trim END
  vim9script
  export def IsRunning(): bool
    return true
  enddef
  export def Request(req: dict<any>, Cb: func, timeout: number): number
    add(g:requests, {kind: split(req.type, '/')[-1], cb: Cb, id: req.id})
    return req.id
  enddef
END
writefile(provider, BASE .. '/autoload/simplecc.vim')
writefile(core, BASE .. '/autoload/simplecc/core.vim')
execute 'source ' .. fnameescape(BASE .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(BASE .. '/autoload/simplecc/core.vim')
g:requests = []
for action in ['definition', 'references', 'implementation', 'type_definition']
  assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_peek_' .. action) >= 0)
endfor
assert_equal([], g:requests)
JVidePeek other
assert_match('\^T 光标引用', Lines()[-1])
feedkeys("\<Esc>", 'xt')
VimrcAction simple_peek_definition
assert_match('正在查询', Lines()[1])
assert_equal('definition', g:requests[0].kind)
feedkeys("\<CR>\<C-F>", 'xt')
assert_equal('references', g:requests[-1].kind)
Reply({locations: [LOC1, LOC2, LOC1, {uri: 'remote://foo', line: 1, character: 1}]})
assert_equal(['lib/甲 file.py:2:4', 'lib/second.py:1:5'], Locations())
assert_match('引用.*test.*跳过 1.*1/2', Lines()[0])
assert_match('unsaved', Details())
assert_match('▶.*😀拼test()', Details())
var preview = winbufnr(Popup())
var hit = match(Lines(), '^▶') + 1
var pos = prop_list(hit, {bufnr: preview, types: ['JVidePickerIncSearch']})[0]
assert_equal('test', strpart(Lines()[hit - 1], pos.col - 1, pos.length))
assert_equal([Popup()], popup_list())
Reply({locations: []})
assert_equal(2, len(Locations()), 'older request cannot replace the active list')
feedkeys("\<Down>", 'xt')
assert_match('return 7', Details())
assert_false(bufexists(SECOND))
feedkeys("SEC LIBx\<BS>", 'xt')
assert_equal(['lib/second.py:1:5'], Locations())
feedkeys("x\<CR>", 'xt')
assert_match('没有匹配', Lines()[1])
feedkeys("\<C-U>甲", 'xt')
assert_equal(1, len(Locations()))
feedkeys("\<C-F>", 'xt')
assert_equal('implementation', g:requests[-1].kind)
Reply({type: 'error', message: '-32601'})
assert_match('不支持', Lines()[1])
feedkeys("\<C-F>", 'xt')
assert_equal('typeDefinition', g:requests[-1].kind)
Reply({locations: []})
assert_match('没有可预览', Lines()[1])
feedkeys("\<C-R>", 'xt')
Reply({locations: [LOC2]})
assert_match('def test', Details())
redraw!
assert_equal(['lib/second.py:1:5'], Locations())
assert_equal(2, len(filter(Lines(), (_, row) => row =~# '│')))
assert_equal(len(Lines()), popup_getpos(Popup()).core_height)
feedkeys("\<Esc>", 'xt')
assert_equal([], popup_list())
assert_equal(VIEW, winsaveview())
assert_equal(HISTORY, getjumplist())
Intact()

# A pending definition must not take control back from a literal search.
# Switching back to LSP always looks up the original source cursor.
VimrcPeek definition
feedkeys("\<C-T>main.py", 'xt')
Reply({locations: [LOC2]})
var started = reltime()
while Details() !~# '▶.*test()' && reltimefloat(reltime(started)) < 3
  sleep 10m
endwhile
assert_match('项目文本.*test.*main.py.*1/1', Lines()[0])
assert_match('▶.*test()', Details())
feedkeys("\<C-T>", 'xt')
assert_equal('definition', g:requests[-1].kind)
Reply({locations: [LOC1]})
assert_match('定义', Lines()[0])
assert_match('▶.*😀拼test()', Details())
feedkeys("\<Esc>", 'xt')
Intact()

# Stale replies from an abandoned request must not jump or claim a later panel.
VimrcPeek
feedkeys("\<Esc>", 'xt')
VimrcActions peek references
feedkeys("\<CR>", 'xt')
Reply({locations: [LOC1]}, 0)
assert_match('正在查询', Lines()[1])
Reply({locations: [LOC2, LOC1]})
feedkeys("\<End>\<CR>", 'xt')
assert_equal(TARGET, bufnr())
assert_equal([2, 8], [line('.'), col('.')])
execute "normal! \<C-O>"
Intact()
VimrcPeek
Reply({locations: [LOC2]})
feedkeys("\<C-V>", 'xt')
assert_equal(2, winnr('$'))
assert_equal(SECOND, expand('%:p'))
assert_equal([1, 5], [line('.'), col('.')])
close
Intact()

# Move before a redraw. The selected location must remain on screen, even
# when the full path would push its line and column off the right edge.
const DEEP = ROOT .. '/hidden-prefix/' .. repeat('库代码/', 16) .. 'tail.py'
mkdir(fnamemodify(DEEP, ':h'), 'p')
writefile(mapnew(range(1, 21), (_, n) => 'call_' .. n .. '()'), DEEP)
VimrcPeek references
Reply({locations: mapnew(range(21), (_, n) => ({uri: DEEP, line: n, character: 0}))})
feedkeys("\<End>", 'xt')
redraw!
var list = popup_getpos(Popup())
assert_match('21/21', Lines()[0])
assert_equal(len(Locations()) + 1, line('.', Popup()))
assert_equal(1, list.firstline)
assert_match('^….*tail.py:21:1$', Locations()[-1])
assert_true(strdisplaywidth(Lines()[line('.', Popup()) - 1]) <= list.core_width)
assert_match('▶.*call_21', Details())
feedkeys("hidden-prefix 11:1", 'xt')
assert_equal(1, len(Locations()))
assert_match('▶.*call_11', Details())
feedkeys("\<C-U>\<Home>\<Esc>", 'xt')
assert_false(bufexists(DEEP))
Intact()

# Key repeat over large unread files coalesces disk reads. Only the active
# location can repaint the excerpt, even when the file or popup disappears.
const BIG = ROOT .. '/big.py'
const BIGLOC = {uri: BIG, line: 2, character: 4}
writefile(['# top', '# other', 'def from_large_file():'] + repeat([repeat('a', 100)], 6000), BIG)
feedkeys(g:mapleader .. 'lV', 'xt')
assert_equal('references', g:requests[-1].kind)
Reply({locations: [BIGLOC, LOC1]})
assert_match('正在读取', Details())
feedkeys("\<Down>", 'xt')
sleep 80m
assert_match('unsaved', Details())
feedkeys("\<Up>", 'xt')
sleep 80m
assert_match('from_large_file', Details())
assert_false(bufexists(BIG))
feedkeys("\<Down>\<Up>\<Esc>", 'xt')
sleep 80m
assert_equal([], popup_list())
assert_false(bufexists(BIG))
Intact()

VimrcPeek
Reply({locations: [LOC1]})
setbufline(TARGET, 1, '# changed')
feedkeys("\<CR>", 'xt')
Intact()
VimrcPeek
cursor(1, 1)
Reply({locations: [LOC2]})
assert_equal([], popup_list())
Intact()
VimrcPeek
Reply({type: 'definition', locations: 'invalid'})
assert_match('格式无效', Lines()[1])
feedkeys("\<Esc>", 'xt')

# A local timeout leaves the core callback in place, consuming any late reply.
g:vimrc_peek_timeout = 25
VimrcPeek
# Yield to the Vim timer until it actually posts the timeout. Under load a
# single :sleep can return before the pending timer callback is dispatched.
for _ in range(100)
  if Lines()[1] =~# '超时'
    break
  endif
  sleep 10m
endfor
assert_match('超时', Lines()[1])
Reply({locations: [LOC2]})
assert_match('超时', Lines()[1])
feedkeys("\<Esc>", 'xt')
unlet g:vimrc_peek_timeout
VimrcPeek
var other = popup_create('unrelated', {})
doautocmd User SimpleRemoteWorkspaceChanged
Reply({locations: [LOC1]})
assert_equal([other], popup_list())
VimrcPeek
nnoremap <leader>lv <Cmd>echo 'mine'<CR>
nnoremap <leader>lV <Cmd>echo 'mine'<CR>
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
Reply({locations: [LOC1]})
assert_match('mine', maparg(g:mapleader .. 'lv', 'n'))
assert_match('mine', maparg(g:mapleader .. 'lV', 'n'))
assert_equal([other], popup_list())
popup_close(other)
assert_equal([], g:requests)
Intact()
delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
