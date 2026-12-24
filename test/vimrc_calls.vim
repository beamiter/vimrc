vim9script

set nomore hidden
const BASE = tempname()
const ROOT = BASE .. '/调用图'
const SOURCE = ROOT .. '/main.py'
const FIRST = ROOT .. '/other.py'
mkdir(BASE .. '/autoload/simplecc', 'p')
mkdir(ROOT .. '/.git', 'p')
writefile(['def cost():', '    return tax()', 'def tax():', '    return 2'], SOURCE)
writefile(['def total():', '    return cost()', 'def diff():', '    return cost() - cost()'], FIRST)
execute 'edit ' .. fnameescape(FIRST)
const OTHER = bufnr()
setline(2, '    return "😀中" + cost()')
execute 'edit ' .. fnameescape(SOURCE)
setlocal filetype=python readonly
cursor(1, 5)
const BUF = bufnr()
const WIN = win_getid()
setqflist([{bufnr: BUF, lnum: 2, text: 'history'}])
setloclist(0, [{bufnr: BUF, lnum: 1, text: 'compiler'}])
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})
const JUMPS = getjumplist()
assert_false(g:JVideCanCalls())
assert_match('SimpleCC', execute('JVideCalls'))
assert_match('incoming', execute('JVideCalls unknown'))
assert_equal(['outgoing'], getcompletion('JVideCalls o', 'cmdline'))

g:vimrc_workbench_enable = 0
g:fallback = []
command! SimpleCCIncomingCalls call add(g:fallback, 'in')
command! SimpleCCOutgoingCalls call add(g:fallback, 'out')
feedkeys(g:mapleader .. 'lk' .. g:mapleader .. 'lK', 'xt')
assert_equal(['in', 'out'], g:fallback)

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
    add(g:requests, {req: req, cb: Cb})
    return req.id
  enddef
END
writefile(provider, BASE .. '/autoload/simplecc.vim')
writefile(core, BASE .. '/autoload/simplecc/core.vim')
execute 'source ' .. fnameescape(BASE .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(BASE .. '/autoload/simplecc/core.vim')
command! SimpleCCIncomingCalls assert_report('unexpected fallback')
command! SimpleCCOutgoingCalls assert_report('unexpected fallback')
g:requests = []

def Item(path: string, line: number, name: string): dict<any>
  var span = {start: {line: line, character: 4}, end: {line: line, character: 4 + len(name)}}
  var raw = {uri: 'file://' .. path, name: name, kind: 12, selectionRange: span, range: span, data: [42, line]}
  return {uri: raw.uri, name: name, kind: 'Function', line: line, character: 4, raw: raw}
enddef

def Site(line: number, col: number): dict<any>
  return {line: line, character: col, end_line: line, end_character: col + 4}
enddef

const COST = Item(SOURCE, 0, 'cost')
const TAX = Item(SOURCE, 2, 'tax')
const TOTAL = Item(FIRST, 0, 'total')
const DIFF = Item(FIRST, 2, 'diff')
const INCOMING = [{item: TOTAL, from_ranges: [Site(1, 19)]},
  {item: DIFF, from_ranges: [Site(3, 11), Site(3, 20)]}]
const OUTGOING = [{item: TAX, from_ranges: [Site(1, 11)]}]

def Reply(result: list<any>, which: number = -1)
  var request = remove(g:requests, which)
  var kind = split(request.req.type, '/')[-1]
  var event = kind ==# 'prepareCallHierarchy'
    ? {type: 'callHierarchyPrepare', items: result} : {type: kind, calls: result}
  call(request.cb, [event])
enddef

def Lines(): list<string>
  var ids = filter(popup_list(), (_, id) => getwinvar(id, 'jvide_calls', 0))
  assert_equal(1, len(ids), execute('messages'))
  return len(ids) ? getbufline(winbufnr(ids[0]), 1, '$') : []
enddef

def Body(): string
  return join(Lines(), "\n")
enddef

def Open()
  assert_true(g:JVideCalls())
  assert_equal('textDocument/prepareCallHierarchy', g:requests[-1].req.type)
  Reply([COST])
  assert_equal(COST.raw, g:requests[-1].req.item)
  Reply(INCOMING)
enddef

assert_true(g:JVideCanCalls())
feedkeys(g:mapleader .. 'lK', 'xt')
Reply([COST])
assert_equal('callHierarchy/outgoingCalls', g:requests[-1].req.type)
Reply(OUTGOING)
assert_match('被调用者.*cost', Lines()[0])
feedkeys("\<Esc>", 'xt')
unlet g:vimrc_workbench_enable
VimrcAction simple_incoming_calls
assert_match('正在查询', Body())
Reply([COST, TAX])
assert_match('选择起点', Lines()[0])
feedkeys("co\<C-T>", 'xt')
assert_match('被调用者.*1/1', Lines()[0])
assert_match('筛选 co', Lines()[1])
feedkeys("\<C-T>\<CR>", 'xt')
assert_equal('callHierarchy/incomingCalls', g:requests[-1].req.type)
Reply(INCOMING)
assert_match('调用者.*cost.*1/2', Lines()[0])
assert_match('😀中', Body())
feedkeys("di\<C-J>", 'xt')
assert_match('调用点 2/2', Lines()[1])
assert_match('other.py:4:21', Body())
feedkeys("\<C-F>", 'xt')
assert_match('声明', Lines()[1])
assert_match('▶.*def diff', Body())
feedkeys("\<C-F>\<Tab>", 'xt')
assert_equal(DIFF.raw, g:requests[-1].req.item)
Reply([{item: COST}])
assert_match('cost / diff', Lines()[0])
feedkeys("\<Right>", 'xt')
assert_match('已有此符号', Body())
assert_equal([], g:requests)
feedkeys("\<C-O>", 'xt')
assert_match('筛选 di.*调用点 2/2', Lines()[1])
feedkeys("\<Right>\<Left>", 'xt')
Reply([])
assert_match('筛选 di.*调用点 2/2', Lines()[1])
feedkeys("\<C-R>", 'xt')
Reply(INCOMING)
assert_match('筛选 di.*调用点 2/2', Lines()[1])
feedkeys("\<C-J>\<C-K>\<C-T>", 'xt')
assert_equal('callHierarchy/outgoingCalls', g:requests[-1].req.type)
Reply(OUTGOING)
assert_match('main.py:2:12', Body())
assert_equal([WIN, BUF, 1, 5], [win_getid(), bufnr(), line('.'), col('.')])
assert_equal(JUMPS, getjumplist())
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))
feedkeys("\<CR>", 'xt')
assert_equal([2, 12], [line('.'), col('.')])
feedkeys("\<C-O>", 'xt')
assert_equal([1, 5], [line('.'), col('.')])

Open()
feedkeys("\<Down>\<C-J>\<C-Q>", 'xt')
assert_equal(3, getqflist({idx: 0}).idx)
assert_equal([[2, 24], [4, 12], [4, 21]], mapnew(getqflist(), (_, q) => [q.lnum, q.col]))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))
Open()
feedkeys("diff\<C-F>\<C-L>", 'xt')
assert_equal([[3, 5]], mapnew(getloclist(0), (_, q) => [q.lnum, q.col]))
Open()
feedkeys("\<C-V>", 'xt')
assert_equal([2, OTHER, 2, 24], [winnr('$'), bufnr(), line('.'), col('.')])
close
assert_equal(WIN, win_getid())

# A stale callback cannot reopen the popup or replace another level.
JVideCalls
popup_clear()
Reply([COST])
assert_equal([], g:requests, 'popup_clear() must cancel the follow-up request')
assert_equal([], popup_list())
JVideCalls
feedkeys("\<Esc>", 'xt')
VimrcAction simple_outgoing_calls
Reply([COST])
Reply([TAX], 0)
Reply(OUTGOING)
assert_match('被调用者.*cost', Lines()[0])
feedkeys("\<C-R>", 'xt')
cursor(2, 1)
Reply([])
assert_equal([], popup_list())
cursor(1, 5)
g:vimrc_peek_timeout = 10
JVideCalls
sleep 35m
assert_match('超时', Body())
unlet g:vimrc_peek_timeout
feedkeys("\<C-R>", 'xt')
Reply([])
Reply([COST])
assert_match('没有可查询', Body())
feedkeys("\<Esc>", 'xt')
Open()
VimrcPeek
assert_equal(1, len(popup_list()))
assert_true(getwinvar(popup_list()[0], 'vimrc_peek', 0))
JVideCalls
assert_match('正在查询', Body())
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
Reply([])
Reply([])
assert_equal([], g:requests)
assert_equal([], popup_list())
assert_equal(['def total():', '    return cost()'], readfile(FIRST)[: 1])
delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
